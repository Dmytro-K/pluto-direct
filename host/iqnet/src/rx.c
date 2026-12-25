/* SPDX-License-Identifier: BSD-2-Clause */
/*
 * iqnet rx. This thread reads the stream in large pieces (min_samples) into blocks of the queue;
 * a second thread puts them into the order of the file and writes them. Lost data is counted,
 * and optionally replaced by zeros.
 */
#include <errno.h>
#include <inttypes.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "iqnet.h"

#include "blockq.h"
#include "commands.h"
#include "device.h"
#include "format.h"
#include "num.h"
#include "platform.h"
#include "radio.h"
#include "sigmf.h"
#include "status.h"

#define CHUNK_BYTES (2u << 20)      /* per channel and read; about 17 ms at 58 MSPS CS8 */
#define POLL_MS 100                 /* the longest a stop request or the status line waits */
#define NO_DATA_S 3.0               /* a warning when the data stop before -n or -d is reached */
#define DRAIN_NOTE_BYTES (4u << 20) /* after Ctrl+C, more than this still to write is said */

typedef struct
{
    const file_format_t *format;
    uint32_t channels_n;
    blockq_t q;
    FILE *out;
    uint8_t *scratch;
    int error;  /* errno of a failed write */
    int closed; /* the reader of the pipe has gone */
    uint64_t written;
} writer_t;

typedef struct
{
    uint64_t samples; /* per channel; 0 = no limit */
    double deadline;  /* by the clock when the rate is unknown; negative = none */
    double give_up;   /* -d by the clock: the board has stopped sending; negative = none */
} rx_limits_t;

typedef struct
{
    uint64_t samples; /* per channel, handed to the writer */
    uint64_t gaps;
    uint64_t lost;    /* samples per channel, as far as known */
    int lost_unknown; /* a gap of unknown size */
    int failed;
    int interrupted;
    int incomplete; /* -d has passed long ago, the samples have not come */
} rx_result_t;

static void writer_main(void *arg)
{
    writer_t *w = arg;
    const size_t frame = w->format->sample_bytes * w->channels_n;
    block_t *b = NULL;

    while (NULL != (b = blockq_get_full(&w->q, -1)))
    {
        const uint8_t *data =
            format_to_file(w->format, b->planes, w->channels_n, b->samples, w->scratch);
        const size_t bytes = b->samples * frame;

        if (bytes != fwrite(data, 1, bytes, w->out))
        {
            w->error = errno;
            w->closed = plat_write_closed(errno);
            blockq_put_free(&w->q);
            blockq_fail(&w->q);
            return;
        }
        w->written += b->samples;
        blockq_put_free(&w->q);
    }
    if (0 != fflush(w->out))
    {
        w->error = errno;
        w->closed = plat_write_closed(errno);
    }
}

static size_t chunk_samples(iqnet_device *device, size_t sample_bytes)
{
    const int block = iqnet_get_block(device, IQNET_RX);
    const size_t unit = 0 < block ? (size_t)block : 1024u;
    const size_t n = CHUNK_BYTES / sample_bytes / unit;

    return (0 < n ? n : 1u) * unit;
}

static int out_open(const rx_opts_t *o, FILE **out)
{
    if (NULL != *out)
    {
        return EXIT_SUCCESS;
    }
    if (0 == strcmp(o->path, "-"))
    {
        *out = stdout;
        return EXIT_SUCCESS;
    }
    *out = plat_fopen(o->path, "wb");
    if (NULL == *out)
    {
        fprintf(stderr, "iqnet rx: cannot create %s: %s\n", o->path, strerror(errno));
        return EXIT_FAILURE;
    }
    return EXIT_SUCCESS;
}

/*
 * Before the board is asked: can the output be written? A file is truncated only once RX runs,
 * so a run that fails leaves it as it was. A pipe or a device is opened now, as there is nothing
 * to truncate and its reader may wait for it.
 * @param created 1 if the check made a new file
 */
static int out_check(const rx_opts_t *o, FILE **out, int *created)
{
    const int kind = 0 == strcmp(o->path, "-") ? 0 : plat_is_file(o->path);
    FILE *f = NULL;

    *created = 0;
    if ((0 == strcmp(o->path, "-")) && plat_isatty(stdout))
    {
        fprintf(stderr, "iqnet rx: stdout is a terminal; give a FILE or a pipe\n");
        return EXIT_USAGE;
    }
    if (0 == kind)
    {
        return out_open(o, out);
    }
    f = plat_fopen(o->path, "ab");
    if (NULL == f)
    {
        fprintf(stderr, "iqnet rx: cannot create %s: %s\n", o->path, strerror(errno));
        return EXIT_FAILURE;
    }
    fclose(f);
    *created = 0 > kind;
    return EXIT_SUCCESS;
}

/* blocks of zeros in place of lost samples */
static void gap_fill(writer_t *w, uint64_t samples, size_t chunk, uint64_t limit, uint64_t *got)
{
    while ((0 < samples) && ((0 == limit) || (*got < limit)))
    {
        block_t *b = blockq_get_free(&w->q, -1);
        size_t n = (size_t)(samples < chunk ? samples : chunk);

        if (NULL == b)
        {
            return;
        }
        if ((0 != limit) && (limit - *got < n))
        {
            n = (size_t)(limit - *got);
        }
        for (uint32_t ch = 0; ch < w->channels_n; ++ch)
        {
            memset(b->planes[ch], 0, n * w->format->sample_bytes);
        }
        b->samples = n;
        blockq_put_full(&w->q);
        *got += n;
        samples -= n;
    }
}

static rx_result_t rx_loop(iqnet_device *device, const rx_opts_t *o, writer_t *w, size_t chunk,
                           rx_limits_t lim, status_t *status)
{
    const uint64_t limit = lim.samples;
    rx_result_t res = {0};
    iqnet_rx_stats stats = {0};
    double data_at = plat_now(); /* the last data, or waiting for the writer */
    int quiet_said = 0;
    char line[160];

    for (;;)
    {
        const double now = plat_now();
        block_t *b = NULL;
        size_t want = chunk;
        double waited = 0.0;
        int r = 0;

        if (plat_stop_requested())
        {
            res.interrupted = 1;
            break;
        }
        if (((0 != limit) && (res.samples >= limit)) ||
            ((0.0 < lim.deadline) && (now >= lim.deadline)))
        {
            break;
        }
        if ((0.0 < lim.give_up) && (now >= lim.give_up))
        {
            status_end(status);
            fprintf(stderr,
                    "iqnet rx: the board has stopped sending: %" PRIu64 " of %" PRIu64
                    " samples per channel came in %.1f s\n",
                    res.samples, limit, now - status->start);
            res.incomplete = 1;
            break;
        }
        /* nothing in the first second is the warning of the library */
        if (((0 != limit) || (0.0 < lim.deadline)) && (0 != res.samples) && (0 == quiet_said) &&
            (NO_DATA_S <= now - data_at))
        {
            status_end(status);
            fprintf(stderr, "iqnet rx: no data from the board for %.0f s\n", NO_DATA_S);
            quiet_said = 1;
        }
        if (status_due(status, now))
        {
            stats.struct_size = sizeof(stats);
            iqnet_rx_get_stats(device, &stats);
            snprintf(line, sizeof(line), "lost %" PRIu64 " in %" PRIu64 " gaps  buffer %zu%%",
                     res.lost, stats.gaps, 100u * blockq_level(&w->q) / w->q.blocks_n);
            status_print(status, now, res.samples, line);
        }
        b = blockq_get_free(&w->q, POLL_MS);
        waited = plat_now() - now;
        if (0.01 < waited)
        {
            /* a slow writer holds up the reading, not the board */
            data_at += waited;
            lim.give_up += 0.0 < lim.give_up ? waited : 0.0;
        }
        if (NULL == b)
        {
            if (0 != blockq_failed(&w->q))
            {
                break; /* the writer has stopped */
            }
            continue;
        }
        if ((0 != limit) && (limit - res.samples < want))
        {
            want = (size_t)(limit - res.samples);
        }
        r = iqnet_rx_read(device, b->planes, (uint32_t)want, (uint32_t)want, POLL_MS);
        if (0 < r)
        {
            b->samples = (size_t)r;
            blockq_put_full(&w->q);
            res.samples += (uint64_t)r;
            data_at = plat_now();
            quiet_said = 0;
        }
        else if (IQNET_ERR_OVERFLOW == r)
        {
            stats.struct_size = sizeof(stats);
            iqnet_rx_get_stats(device, &stats);
            ++res.gaps;
            res.lost += stats.last_gap;
            res.lost_unknown |= 0 == stats.last_gap;
            if (0 != o->fill_gaps)
            {
                gap_fill(w, stats.last_gap, chunk, limit, &res.samples);
            }
        }
        else if (IQNET_ERR_TIMEOUT != r)
        {
            status_end(status);
            device_fail("receiving failed", r);
            res.failed = 1;
            break;
        }
    }
    return res;
}

/* after Ctrl+C or at the end: the writer may still have much to do for a slow reader */
static void writer_wait(writer_t *w, const rx_result_t *res, size_t sample_bytes, status_t *status)
{
    char line[160];
    uint64_t left = blockq_samples(&w->q);

    if ((0 != res->interrupted) && (DRAIN_NOTE_BYTES < left * sample_bytes))
    {
        status_end(status);
        fprintf(stderr,
                "iqnet rx: writing %" PRIu64 " MiB still buffered (Ctrl+C again to drop it)\n",
                (left * sample_bytes) >> 20);
    }
    while ((0 == blockq_done(&w->q)) && (0 == blockq_failed(&w->q)))
    {
        const double now = plat_now();

        if (status_due(status, now))
        {
            left = blockq_samples(&w->q);
            snprintf(line, sizeof(line), "writing, %" PRIu64 " MiB left",
                     (left * sample_bytes) >> 20);
            status_print(status, now, left < res->samples ? res->samples - left : 0, line);
        }
        plat_sleep_ms(POLL_MS / 4);
    }
}

static void summary_print(const rx_opts_t *o, const writer_t *w, const rx_result_t *res,
                          const iqnet_rx_stats *stats, double seconds)
{
    char rate[32];

    /* what has been written, not what came: "| head -c 1M" takes less */
    num_format(rate, sizeof(rate), 0.0 < seconds ? (double)w->written / seconds : 0.0, "SPS");
    if (0 != w->closed)
    {
        fprintf(stderr,
                "iqnet rx: the reader of stdout went away after %" PRIu64
                " samples per channel in %.2f s (%s)\n",
                w->written, seconds, rate);
    }
    else
    {
        fprintf(stderr, "iqnet rx: %" PRIu64 " samples per channel in %.2f s (%s) to %s\n",
                w->written, seconds, rate, 0 == strcmp(o->path, "-") ? "stdout" : o->path);
    }
    if (0 != res->gaps)
    {
        fprintf(stderr,
                "iqnet rx: LOST %s%" PRIu64 " samples in %" PRIu64 " gaps (%" PRIu64
                " datagrams; %" PRIu64 " bytes dropped by the board)%s\n",
                0 != res->lost_unknown ? "at least " : "", res->lost, res->gaps,
                stats->lost_datagrams, stats->board_lost_bytes,
                0 != o->fill_gaps ? ", replaced by zeros" : "");
    }
}

static int rx_run(const global_opts_t *global, const rx_opts_t *o, iqnet_device *device,
                  writer_t *w)
{
    iqnet_caps caps = {0};
    iqnet_stream_config stream = {0};
    iqnet_rx_stats stats = {0};
    sigmf_meta_t meta = {0};
    radio_state_t state = {0};
    plat_thread_t thread;
    rx_result_t res = {0};
    status_t status = {0};
    rx_limits_t lim = {o->samples, -1.0, -1.0};
    size_t chunk = 0;
    size_t blocks_n = 0;
    double started = 0.0;
    int rc = 0;

    caps.struct_size = sizeof(caps);
    iqnet_get_caps(device, &caps);
    if (0 == caps.rx)
    {
        fprintf(stderr, "iqnet rx: the FPGA of the board sends no RX data\n");
        return EXIT_FAILURE;
    }
    if ((2 > caps.channels) && (0 != (o->radio.channels & IQNET_CHANNEL_B)))
    {
        fprintf(stderr, "iqnet rx: the board has only channel A\n");
        return EXIT_USAGE;
    }
    if ((0 == global->no_radio) && (EXIT_SUCCESS != radio_apply(device, IQNET_RX, &o->radio)))
    {
        return EXIT_FAILURE;
    }
    state = radio_read(device, IQNET_RX, caps.channels);
    if (0 != global->verbose)
    {
        radio_print(&state, IQNET_RX, caps.channels, stderr);
    }
    if (0.0 <= o->duration)
    {
        if (0 != state.known)
        {
            const uint64_t n = (uint64_t)llround(o->duration * state.rate);

            lim.samples = ((0 == lim.samples) || (n < lim.samples)) ? n : lim.samples;
            lim.samples = 0 == lim.samples ? 1 : lim.samples;
        }
        else
        {
            lim.deadline = plat_now() + o->duration; /* rate unknown: by the clock */
        }
    }

    stream.struct_size = sizeof(stream);
    stream.format = o->format->library;
    stream.wire = o->wire;
    stream.channels = o->radio.channels;
    stream.flags = 0 != o->cs16_full ? IQNET_STREAM_CS16_FULL : 0u;
    timespec_get(&meta.start, TIME_UTC);
    /* the board sends from here on; what comes before the clock starts would raise the rate */
    started = plat_now();
    rc = iqnet_rx_start(device, &stream);
    if (IQNET_OK != rc)
    {
        return device_fail("cannot start RX", rc);
    }
    if (EXIT_SUCCESS != out_open(o, &w->out))
    {
        iqnet_rx_stop(device);
        return EXIT_FAILURE;
    }
    stats.struct_size = sizeof(stats);
    iqnet_rx_get_stats(device, &stats);
    if (0 == o->quiet)
    {
        char settings[128];

        radio_describe(&state, o->radio.channels, settings, sizeof(settings));
        fprintf(stderr, "iqnet rx: %s, wire %s, file %s\n", settings, format_wire_name(stats.wire),
                o->format->name);
    }

    chunk = chunk_samples(device, o->format->sample_bytes);
    blocks_n = (size_t)(o->buffer_bytes / (chunk * o->format->sample_bytes * w->channels_n));
    blocks_n = 3 > blocks_n ? 3 : blocks_n;
    w->scratch = malloc(chunk * o->format->sample_bytes * w->channels_n);
    if ((NULL == w->scratch) ||
        (0 != blockq_init(&w->q, blocks_n, w->channels_n, chunk * o->format->sample_bytes)))
    {
        iqnet_rx_stop(device);
        fprintf(stderr, "iqnet rx: out of memory\n");
        return EXIT_FAILURE;
    }
    if (0 != plat_thread_start(&thread, writer_main, w))
    {
        iqnet_rx_stop(device);
        fprintf(stderr, "iqnet rx: cannot start a thread\n");
        return EXIT_FAILURE;
    }

    status = status_begin(0 == o->quiet);
    status.start = started;
    status.last = started;
    if ((0.0 <= o->duration) && (0.0 > lim.deadline))
    {
        lim.give_up = status.start + o->duration * 1.1 + 2.0;
    }
    res = rx_loop(device, o, w, chunk, lim, &status);
    stats.struct_size = sizeof(stats);
    iqnet_rx_get_stats(device, &stats); /* before the stop, which clears them */
    iqnet_rx_stop(device);
    blockq_close(&w->q);
    writer_wait(w, &res, o->format->sample_bytes * w->channels_n, &status);
    plat_thread_join(thread);
    status_end(&status);

    if ((0 != w->error) && (0 == w->closed))
    {
        fprintf(stderr, "iqnet rx: cannot write %s: %s\n",
                0 == strcmp(o->path, "-") ? "stdout" : o->path, strerror(w->error));
        res.failed = 1;
    }
    if (0 == o->quiet)
    {
        summary_print(o, w, &res, &stats, plat_now() - status.start);
    }
    if (0 != o->sigmf)
    {
        char description[160];

        snprintf(description, sizeof(description), "iqnet rx, wire %s, %u bytes per datagram",
                 format_wire_name(stats.wire),
                 format_wire_payload(stats.wire, w->channels_n, o->payload));
        meta.datatype = o->format->sigmf;
        meta.rate = state.known ? state.rate : 0.0;
        meta.freq = state.known ? state.freq : 0.0;
        meta.channels_n = w->channels_n;
        meta.samples = w->written;
        meta.lost = res.lost;
        meta.gaps = res.gaps;
        meta.description = description;
        if (0 != sigmf_write(o->path, &meta))
        {
            res.failed = 1;
        }
    }
    if ((0 != res.failed) || (0 != res.incomplete))
    {
        return EXIT_FAILURE;
    }
    return ((0 != res.gaps) && (0 == o->ignore_loss)) ? EXIT_IMPAIRED : EXIT_SUCCESS;
}

int cmd_rx(const global_opts_t *global, int argc, char **argv)
{
    rx_opts_t o = {0};
    iqnet_config config = {0};
    iqnet_device *device = NULL;
    writer_t w = {0};
    int created = 0;
    int r = opts_rx_parse(argc, argv, &o);

    if (0 > r)
    {
        return OPTS_HELP == r ? EXIT_SUCCESS : EXIT_USAGE;
    }
    if ((0 != global->no_radio) &&
        ((0 != o.radio.freq_set) || (0 != o.radio.rate_set) || (0 < o.radio.gains_n) ||
         (0 <= o.radio.agc) || (0 != o.radio.bandwidth_set) || (0 != o.radio.factor)))
    {
        fprintf(stderr, "iqnet rx: radio settings cannot go with --no-radio\n");
        return EXIT_USAGE;
    }
    r = out_check(&o, &w.out, &created);
    if (EXIT_SUCCESS != r)
    {
        return r;
    }
    config.rx_port = o.port;
    config.flags = 0 == o.port ? IQNET_OPEN_RX_ANY_PORT : 0u;
    config.payload = o.payload;
    r = device_open(global, config, &device);
    if (EXIT_SUCCESS == r)
    {
        w.format = o.format;
        w.channels_n = IQNET_CHANNEL_AB == o.radio.channels ? 2u : 1u;
        r = rx_run(global, &o, device, &w);
        iqnet_close(device);
    }
    blockq_free(&w.q);
    free(w.scratch);
    if ((NULL != w.out) && (stdout != w.out) && (0 != fclose(w.out)) && (EXIT_SUCCESS == r))
    {
        fprintf(stderr, "iqnet rx: cannot write %s: %s\n", o.path, strerror(errno));
        r = EXIT_FAILURE;
    }
    if ((NULL == w.out) && (0 != created))
    {
        plat_remove(o.path); /* made only by the check: RX did not start */
    }
    return r;
}
