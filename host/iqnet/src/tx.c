/* SPDX-License-Identifier: BSD-2-Clause */
/*
 * iqnet tx. Samples come from a generator in this thread, or from a file that a second thread
 * reads ahead into the queue. The board sets the pace. At the end the burst is closed, played
 * to its end, and the counters of the board are reported.
 */
#include <errno.h>
#include <inttypes.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "iqnet.h"

#include "blockq.h"
#include "commands.h"
#include "device.h"
#include "format.h"
#include "gen.h"
#include "num.h"
#include "platform.h"
#include "radio.h"
#include "status.h"

#define CHUNK_BYTES (1u << 20) /* per channel and write */
#define POLL_MS 100
#define DRAIN_STALL_S 1.0 /* the end of the burst is given up after so long without progress */
#define PRIME_S 0.5       /* the longest head start of the reader */
#define STALL_S 2.0       /* writes that wait so long while the board plays nothing: it is gone */
#define FRAME_MAX 16      /* bytes of one sample of both channels in a file */
#define HELD_POLL_MS 5    /* how often a reader with samples in hand looks at the sender */

typedef struct
{
    const tx_opts_t *o;
    uint32_t channels_n;
    size_t chunk;
    blockq_t q;
    FILE *in; /* read with plat_read(), so that the sender can stop the reader */
    plat_thread_t thread;
    uint8_t *scratch;
    int error;              /* errno of a failed read or seek */
    uint64_t partial_bytes; /* the end of the file that is no whole sample */
} reader_t;

typedef struct
{
    uint64_t samples; /* per channel, taken by the library */
    int failed;
    int interrupted;
} tx_result_t;

/*
 * Fills dst from the input until it is full or the input ends. A block that holds whole samples
 * goes early when the sender is about to run dry: a live source is not held up for a full block.
 * @return bytes in dst, or -1 after an error or when the sender has stopped
 */
static int64_t reader_fill(reader_t *r, uint8_t *dst, size_t got, size_t size, int *end)
{
    const size_t frame = r->o->format->sample_bytes * r->channels_n;

    while (got < size)
    {
        const int64_t n =
            plat_read(r->in, dst + got, size - got, frame <= got ? HELD_POLL_MS : POLL_MS);

        if (0 != blockq_failed(&r->q))
        {
            return -1;
        }
        if (0 == n)
        {
            *end = 1;
            break;
        }
        if (0 < n)
        {
            got += (size_t)n;
        }
        else if (PLAT_READ_TIMEOUT != n)
        {
            r->error = errno;
            return -1;
        }
        if ((frame <= got) && (1 >= blockq_level(&r->q)))
        {
            break;
        }
    }
    return (int64_t)got;
}

/* one pass through the file; @return samples read, or -1 */
static int64_t reader_pass(reader_t *r)
{
    const size_t frame = r->o->format->sample_bytes * r->channels_n;
    uint8_t tail[FRAME_MAX]; /* the beginning of a sample, for the next block */
    size_t tail_n = 0;
    int64_t total = 0;
    int end = 0;

    while (0 == end)
    {
        block_t *b = blockq_get_free(&r->q, -1);
        uint8_t *dst = NULL;
        int64_t got = 0;
        size_t samples = 0;

        if (NULL == b)
        {
            return -1; /* the sender has stopped */
        }
        dst = 1 == r->channels_n ? b->planes[0] : r->scratch;
        memcpy(dst, tail, tail_n);
        got = reader_fill(r, dst, tail_n, r->chunk * frame, &end);
        if (0 > got)
        {
            return -1;
        }
        samples = (size_t)got / frame;
        tail_n = (size_t)got % frame;
        memcpy(tail, dst + samples * frame, tail_n);
        if (0 < samples)
        {
            format_from_file(r->o->format, dst, r->channels_n, samples, b->planes);
            b->samples = samples;
            blockq_put_full(&r->q);
            total += (int64_t)samples;
        }
    }
    r->partial_bytes += tail_n;
    return total;
}

static void reader_main(void *arg)
{
    reader_t *r = arg;

    for (uint64_t pass = 0; (0 != r->o->loop) || (pass < r->o->repeat); ++pass)
    {
        int64_t n = 0;

        if ((0 < pass) && (0 != plat_fseek(r->in, 0, SEEK_SET)))
        {
            r->error = errno;
            break;
        }
        n = reader_pass(r);
        if (0 >= n)
        {
            break; /* an error, or an empty file that would loop for ever */
        }
    }
    blockq_close(&r->q);
}

/*
 * The board has a FIFO of a few milliseconds only. So the reader gets a head start, until the
 * queue is full or the file ends: then a pipe that is slow to begin does not cause an underflow.
 */
static void reader_prime(reader_t *r)
{
    const double until = plat_now() + PRIME_S;

    while (!plat_stop_requested() && (plat_now() < until) &&
           (blockq_level(&r->q) < r->q.blocks_n) && (0 == blockq_closed(&r->q)) &&
           (0 == blockq_failed(&r->q)))
    {
        plat_sleep_ms(2);
    }
}

static size_t chunk_samples(iqnet_device *device, size_t sample_bytes)
{
    const int block = iqnet_get_block(device, IQNET_TX);
    const size_t unit = 0 < block ? (size_t)block : 1024u;
    const size_t n = CHUNK_BYTES / sample_bytes / unit;

    return (0 < n ? n : 1u) * unit;
}

/*
 * Whether the board still plays. While writes wait for room, the board must play: if it reports
 * nothing played for STALL_S, it has stopped taking data (the library still pushes a datagram
 * now and then, so a write that takes something is no sign of life).
 */
typedef struct
{
    uint64_t consumed; /* of the board, when it last moved */
    double blocked;    /* seconds the writes have waited since then */
    double give_up;    /* -d by the clock: the board plays far too slowly; negative = none */
    status_t *status;  /* NULL: no status line */
} tx_guard_t;

/* @param waited seconds of the last write that did not take everything; @return 0 or -1 */
static int guard_check(iqnet_device *device, tx_guard_t *g, double waited)
{
    iqnet_tx_stats stats = {0};
    const double now = plat_now();

    stats.struct_size = sizeof(stats);
    iqnet_tx_get_stats(device, &stats);
    if ((stats.consumed != g->consumed) || (stats.consumed >= stats.sent))
    {
        g->consumed = stats.consumed;
        g->blocked = 0.0;
    }
    else
    {
        g->blocked += waited;
    }
    if ((STALL_S > g->blocked) && ((0.0 >= g->give_up) || (now < g->give_up)))
    {
        return 0;
    }
    if (NULL != g->status)
    {
        status_end(g->status);
    }
    if (STALL_S <= g->blocked)
    {
        fprintf(stderr, "iqnet tx: the board has stopped taking data: nothing played for %.0f s\n",
                STALL_S);
    }
    else
    {
        fprintf(stderr, "iqnet tx: the board plays too slowly: --duration is long over\n");
    }
    return -1;
}

/* @return 0, 1 after a stop request, -1 after an error */
static int samples_send(iqnet_device *device, tx_guard_t *g, void *const *planes,
                        uint32_t channels_n, size_t sample_bytes, size_t samples)
{
    size_t done = 0;

    while (done < samples)
    {
        const void *at[2] = {NULL, NULL};
        const double begin = plat_now();
        int r = 0;

        for (uint32_t ch = 0; ch < channels_n; ++ch)
        {
            at[ch] = (const uint8_t *)planes[ch] + done * sample_bytes;
        }
        r = iqnet_tx_write(device, at, (uint32_t)(samples - done), 0, POLL_MS);
        if (0 <= r)
        {
            done += (size_t)r;
        }
        else if (IQNET_ERR_TIMEOUT != r)
        {
            device_fail("sending failed", r);
            return -1;
        }
        if ((done < samples) && plat_stop_requested())
        {
            return 1;
        }
        if ((done < samples) && (0 != guard_check(device, g, plat_now() - begin)))
        {
            return -1;
        }
    }
    return 0;
}

typedef struct
{
    gen_t *gen; /* NULL: the file */
    reader_t *reader;
    void **planes; /* of the generator */
    uint32_t channels_n;
    size_t sample_bytes;
    size_t chunk;
    uint64_t limit;
    double deadline;
} tx_source_ctx_t;

static void status_show(iqnet_device *device, status_t *status, double now, uint64_t samples,
                        uint32_t frame_bytes)
{
    iqnet_tx_stats stats = {0};
    char line[160];

    stats.struct_size = sizeof(stats);
    iqnet_tx_get_stats(device, &stats);
    snprintf(line, sizeof(line), "played %" PRIu64 "  underflows %" PRIu64 "  lost %" PRIu64,
             stats.consumed / frame_bytes, stats.underflows, stats.gaps + stats.drops);
    status_print(status, now, samples, line);
}

static tx_result_t tx_loop(iqnet_device *device, const tx_source_ctx_t *c, tx_guard_t *g,
                           status_t *status, uint32_t frame_bytes)
{
    tx_result_t res = {0};

    for (;;)
    {
        const double now = plat_now();
        void *const *planes = c->planes;
        block_t *b = NULL;
        size_t n = c->chunk;
        int r = 0;

        if (plat_stop_requested())
        {
            res.interrupted = 1;
            break;
        }
        if (((0 != c->limit) && (res.samples >= c->limit)) ||
            ((0.0 < c->deadline) && (now >= c->deadline)))
        {
            break;
        }
        if (status_due(status, now))
        {
            status_show(device, status, now, res.samples, frame_bytes);
        }
        if (NULL == c->gen)
        {
            if (0 == blockq_level(&c->reader->q))
            {
                plat_thread_wake_io(c->reader->thread); /* rather what it has than nothing */
            }
            b = blockq_get_full(&c->reader->q, POLL_MS);
            if (0.0 < g->give_up)
            {
                g->give_up += plat_now() - now; /* a slow source is not the board */
            }
            if (NULL == b)
            {
                if (0 != blockq_done(&c->reader->q))
                {
                    break; /* end of the file */
                }
                continue;
            }
            planes = b->planes;
            n = b->samples;
        }
        if ((0 != c->limit) && (c->limit - res.samples < n))
        {
            n = (size_t)(c->limit - res.samples);
        }
        if (NULL != c->gen)
        {
            gen_fill(c->gen, (int16_t *const *)c->planes, n);
        }
        r = samples_send(device, g, planes, c->channels_n, c->sample_bytes, n);
        if (NULL != b)
        {
            blockq_put_free(&c->reader->q);
        }
        if (0 != r)
        {
            res.failed = 0 > r;
            res.interrupted = 0 < r;
            break;
        }
        res.samples += n;
    }
    return res;
}

/*
 * Close the burst and wait until the board has played it.
 * @return 0, or -1 if the board has stopped taking data, also while it plays the end
 */
static int burst_finish(iqnet_device *device, tx_guard_t *g, int stop_now)
{
    iqnet_tx_stats stats = {0};
    uint64_t consumed = 0;
    double progress = plat_now();

    g->status = NULL;
    while ((0 == stop_now) && !plat_stop_requested())
    {
        const double begin = plat_now();
        const int r = iqnet_tx_write(device, NULL, 0, IQNET_TX_END_BURST, POLL_MS);

        if (IQNET_ERR_TIMEOUT != r)
        {
            break;
        }
        if (0 != guard_check(device, g, plat_now() - begin))
        {
            return -1;
        }
    }
    stats.struct_size = sizeof(stats);
    iqnet_tx_get_stats(device, &stats);
    while ((0 == stop_now) && !plat_stop_requested() && (stats.consumed < stats.sent) &&
           (0 != stats.running))
    {
        const double now = plat_now();

        if (stats.consumed != consumed)
        {
            consumed = stats.consumed;
            progress = now;
        }
        if (DRAIN_STALL_S < now - progress)
        {
            fprintf(stderr, "iqnet tx: the board has stopped taking data: the end of the burst "
                            "was not played\n");
            return -1;
        }
        plat_sleep_ms(10);
        iqnet_tx_get_stats(device, &stats);
    }
    return 0;
}

static int file_open(const tx_opts_t *o, FILE **in)
{
    if (TX_SOURCE_FILE != o->source)
    {
        *in = NULL;
        return EXIT_SUCCESS;
    }
    if (0 == strcmp(o->path, "-"))
    {
        if (plat_isatty(stdin))
        {
            fprintf(stderr, "iqnet tx: stdin is a terminal; give a FILE or a pipe\n");
            return EXIT_USAGE;
        }
        *in = stdin;
        return EXIT_SUCCESS;
    }
    *in = plat_fopen(o->path, "rb");
    if (NULL == *in)
    {
        fprintf(stderr, "iqnet tx: cannot open %s: %s\n", o->path, strerror(errno));
        return EXIT_FAILURE;
    }
    return EXIT_SUCCESS;
}

static int tone_cycles(const tx_opts_t *o, const radio_state_t *state, double cycles[2])
{
    cycles[0] = 1.0 / 64;
    cycles[1] = -1.0 / 64;
    if (0 == o->tones_n)
    {
        return 0;
    }
    if (0 == state->known)
    {
        fprintf(stderr,
                "iqnet tx: --tone in Hz needs the rate, which is unknown with --no-radio\n");
        return -1;
    }
    cycles[0] = o->tones[0] / state->rate;
    cycles[1] = 2 == o->tones_n ? o->tones[1] / state->rate : -cycles[0];
    if ((0.5 < fabs(cycles[0])) || (0.5 < fabs(cycles[1])))
    {
        fprintf(stderr, "iqnet tx: --tone must be within half the rate from the centre\n");
        return -1;
    }
    return 0;
}

static void summary_print(const tx_opts_t *o, const tx_result_t *res, const iqnet_tx_stats *s,
                          uint32_t frame_bytes, double seconds, uint64_t partial_bytes)
{
    const char *from = TX_SOURCE_TONE == o->source      ? "tone"
                       : TX_SOURCE_PATTERN == o->source ? "pattern"
                       : 0 == strcmp(o->path, "-")      ? "stdin"
                                                        : o->path;

    uint64_t played = s->consumed / frame_bytes;

    /* the end of the burst is filled up to a whole datagram */
    played = played < res->samples ? played : res->samples;
    fprintf(stderr,
            "iqnet tx: %" PRIu64 " samples per channel from %s in %.2f s, %" PRIu64 " played\n",
            res->samples, from, seconds, played);
    fprintf(stderr,
            "iqnet tx: board: %" PRIu64 " underflows, %" PRIu64 " datagrams missed, %" PRIu64
            " late, %" PRIu64 " without room, %" PRIu64 " bad\n",
            s->underflows, s->gaps, s->late, s->drops, s->bad);
    if (0 != partial_bytes)
    {
        fprintf(stderr, "iqnet tx: %" PRIu64 " bytes at the end of the file are no whole sample\n",
                partial_bytes);
    }
}

static int tx_run(const global_opts_t *global, const tx_opts_t *o, iqnet_device *device,
                  reader_t *reader)
{
    iqnet_caps caps = {0};
    iqnet_stream_config stream = {0};
    iqnet_tx_stats stats = {0};
    radio_opts_t radio = o->radio;
    radio_state_t state = {0};
    tx_source_ctx_t c = {0};
    tx_guard_t guard = {0, 0.0, -1.0, NULL};
    tx_result_t res = {0};
    status_t status = {0};
    gen_t gen = {0};
    void *planes[2] = {NULL, NULL};
    double cycles[2] = {0.0, 0.0};
    int reader_started = 0;
    int ran = 0;
    int rc = 0;

    caps.struct_size = sizeof(caps);
    iqnet_get_caps(device, &caps);
    if (0 == caps.tx)
    {
        fprintf(stderr, "iqnet tx: the FPGA of the board takes no TX data\n");
        return EXIT_FAILURE;
    }
    if ((2 > caps.channels) && (0 != (radio.channels & IQNET_CHANNEL_B)))
    {
        fprintf(stderr, "iqnet tx: the board has only channel A\n");
        return EXIT_USAGE;
    }
    if (0 == global->no_radio)
    {
        if ((0 == radio.gain_keep) && (0 == radio.gains_n))
        {
            radio.gains_n = 1; /* the lowest power unless asked for more */
            radio.gains[0] = 0.0;
        }
        if (EXIT_SUCCESS != radio_apply(device, IQNET_TX, &radio))
        {
            return EXIT_FAILURE;
        }
    }
    state = radio_read(device, IQNET_TX, caps.channels);
    if (0 != global->verbose)
    {
        radio_print(&state, IQNET_TX, caps.channels, stderr);
    }
    if ((TX_SOURCE_TONE == o->source) && (0 != tone_cycles(o, &state, cycles)))
    {
        return EXIT_USAGE;
    }
    c.channels_n = reader->channels_n;
    c.limit = o->samples;
    c.deadline = -1.0;
    if (0.0 <= o->duration)
    {
        if (0 != state.known)
        {
            const uint64_t n = (uint64_t)llround(o->duration * state.rate);

            c.limit = ((0 == c.limit) || (n < c.limit)) ? n : c.limit;
            c.limit = 0 == c.limit ? 1 : c.limit;
        }
        else
        {
            c.deadline = plat_now() + o->duration;
        }
    }

    stream.struct_size = sizeof(stream);
    stream.format = TX_SOURCE_FILE == o->source ? o->format->library : IQNET_FORMAT_CS16;
    stream.wire = o->wire;
    stream.channels = radio.channels;
    rc = iqnet_tx_start(device, &stream);
    if (IQNET_OK != rc)
    {
        return device_fail("cannot start TX", rc);
    }
    stats.struct_size = sizeof(stats);
    iqnet_tx_get_stats(device, &stats);
    c.sample_bytes = TX_SOURCE_FILE == o->source ? o->format->sample_bytes : 4u;
    c.chunk = chunk_samples(device, c.sample_bytes);
    if (0 == o->quiet)
    {
        char settings[128];

        radio_describe(&state, radio.channels, settings, sizeof(settings));
        fprintf(stderr, "iqnet tx: %s, wire %s\n", settings, format_wire_name(stats.wire));
    }

    if (TX_SOURCE_FILE != o->source)
    {
        rc = gen_init(&gen, TX_SOURCE_TONE == o->source ? GEN_TONE : GEN_PATTERN, stats.wire,
                      c.channels_n, cycles, o->amplitude);
        planes[0] = malloc(c.chunk * 4u);
        planes[1] = malloc(c.chunk * 4u);
        if ((0 != rc) || (NULL == planes[0]) || (NULL == planes[1]))
        {
            res.failed = 1;
        }
        c.gen = &gen;
        c.planes = planes;
    }
    else
    {
        size_t blocks_n = (size_t)(o->buffer_bytes / (c.chunk * c.sample_bytes * c.channels_n));

        reader->chunk = c.chunk;
        blocks_n = 3 > blocks_n ? 3 : blocks_n;
        reader->scratch = malloc(c.chunk * c.sample_bytes * c.channels_n);
        if ((NULL == reader->scratch) ||
            (0 != blockq_init(&reader->q, blocks_n, c.channels_n, c.chunk * c.sample_bytes)))
        {
            res.failed = 1;
        }
        else if (0 == plat_thread_start(&reader->thread, reader_main, reader))
        {
            reader_started = 1;
            reader_prime(reader);
        }
        else
        {
            res.failed = 1;
        }
        c.reader = reader;
    }
    if (0 != res.failed)
    {
        fprintf(stderr, "iqnet tx: out of memory\n");
    }
    else
    {
        ran = 1;
        status = status_begin(0 == o->quiet);
        guard.status = &status;
        if ((0.0 <= o->duration) && (0.0 > c.deadline))
        {
            guard.give_up = status.start + o->duration * 1.1 + 2.0;
        }
        res = tx_loop(device, &c, &guard, &status, format_wire_bytes(stats.wire) * c.channels_n);
        status_end(&status);
    }
    if (0 != burst_finish(device, &guard, res.failed || res.interrupted))
    {
        res.failed = 1;
    }
    stats.struct_size = sizeof(stats);
    iqnet_tx_get_stats(device, &stats);
    iqnet_tx_stop(device, (res.failed || res.interrupted) ? IQNET_TX_STOP_NOW : 0u);
    {
        /* the final counters, with what the board reports at the stop */
        iqnet_tx_stats last = {0};

        last.struct_size = sizeof(last);
        if ((IQNET_OK == iqnet_tx_get_stats(device, &last)) && (last.sent >= stats.sent))
        {
            stats = last;
        }
    }

    if (0 != reader_started)
    {
        blockq_fail(&reader->q);
        if (0 != plat_thread_join_io(reader->thread))
        {
            reader->q.blocks = NULL; /* still in use: it ends with the program */
        }
        if (0 != reader->error)
        {
            fprintf(stderr, "iqnet tx: cannot read %s: %s\n", o->path, strerror(reader->error));
            res.failed = 1;
        }
    }
    gen_free(&gen);
    free(planes[0]);
    free(planes[1]);
    if ((0 == o->quiet) && (0 != ran))
    {
        summary_print(o, &res, &stats, format_wire_bytes(stats.wire) * c.channels_n,
                      plat_now() - status.start, reader->partial_bytes);
    }
    if (0 != res.failed)
    {
        return EXIT_FAILURE;
    }
    if ((0 == o->ignore_loss) &&
        (0 != stats.underflows + stats.gaps + stats.late + stats.drops + stats.bad))
    {
        return EXIT_IMPAIRED;
    }
    return EXIT_SUCCESS;
}

int cmd_tx(const global_opts_t *global, int argc, char **argv)
{
    tx_opts_t o = {0};
    iqnet_config config = {0};
    iqnet_device *device = NULL;
    reader_t reader = {0};
    FILE *in = NULL;
    int r = opts_tx_parse(argc, argv, &o);

    if (0 > r)
    {
        return OPTS_HELP == r ? EXIT_SUCCESS : EXIT_USAGE;
    }
    if ((0 != global->no_radio) &&
        ((0 != o.radio.freq_set) || (0 != o.radio.rate_set) || (0 < o.radio.gains_n) ||
         (0 != o.radio.bandwidth_set) || (0 != o.radio.factor)))
    {
        fprintf(stderr, "iqnet tx: radio settings cannot go with --no-radio\n");
        return EXIT_USAGE;
    }
    r = file_open(&o, &in);
    if (EXIT_SUCCESS != r)
    {
        return r;
    }
    config.payload = o.payload;
    config.tx_start_level = o.start_level;
    config.flags = IQNET_OPEN_RX_ANY_PORT; /* RX is not used: do not take its port */
    r = device_open(global, config, &device);
    if (EXIT_SUCCESS == r)
    {
        reader.o = &o;
        reader.in = in;
        reader.channels_n = IQNET_CHANNEL_AB == o.radio.channels ? 2u : 1u;
        r = tx_run(global, &o, device, &reader);
        iqnet_close(device);
    }
    if (NULL != reader.q.blocks)
    {
        blockq_free(&reader.q);
        free(reader.scratch);
    }
    if ((NULL != in) && (stdin != in))
    {
        fclose(in);
    }
    return r;
}
