/* SPDX-License-Identifier: BSD-2-Clause */
#include <string.h>

#include "iqnet.h"

#include "num.h"
#include "opts.h"
#include "opts_common.h"
#include "sigmf.h"

#define NAME "iqnet tx"

arg_t opts_tx_args[] = {
    OPTS_ARG_FREQ,
    OPTS_ARG_RATE,
    {{"gain", required_argument, NULL, 0},
     "DB[,DB]  0 to 89 dB, 89 = full power; keep = as set before (default 0, the lowest)",
     0,
     "g:",
     NULL},
    OPTS_ARG_BANDWIDTH,
    {{"factor", required_argument, NULL, 0},
     "N  interpolation in the FPGA: 1, 2, 4, 8",
     0,
     NULL,
     NULL},
    OPTS_ARG_CHANNELS,
    OPTS_ARG_WIRE,
    OPTS_ARG_FORMAT,
    {{"wave", required_argument, NULL, 0},
     "WAVE  generator instead of a file: tone, or pattern (that of iqnet_tx and iqcmp.py)",
     0,
     "W:",
     NULL},
    {{"tone", required_argument, NULL, 0},
     "HZ[,HZ]  tone offset from the centre, two for A and B (default rate/64, -rate/64)",
     0,
     "t:",
     NULL},
    {{"amplitude", required_argument, NULL, 0},
     "A  tone amplitude, 0 to 1 of full scale (0.5)",
     0,
     "A:",
     NULL},
    {{"loop", no_argument, NULL, 0}, "play the file again and again", 0, "l", NULL},
    {{"repeat", required_argument, NULL, 0}, "N  play the file N times", 0, NULL, NULL},
    {{"duration", required_argument, NULL, 0},
     "TIME  stop after this long: 10, 2.5s, 500ms",
     0,
     "d:",
     NULL},
    {{"samples", required_argument, NULL, 0},
     "N  stop after N samples per channel: 1M, 64Mi",
     0,
     "n:",
     NULL},
    OPTS_ARG_PAYLOAD,
    OPTS_ARG_JUMBO,
    {{"start-level", required_argument, NULL, 0},
     "BYTES  in the FIFO of the board before it plays (default: half of it)",
     0,
     NULL,
     NULL},
    {{"ignore-loss", no_argument, NULL, 0},
     "exit status 0 even after an underflow or loss",
     0,
     NULL,
     NULL},
    OPTS_ARG_BUFFER,
    OPTS_ARG_QUIET,
    {{0}, NULL, 0, NULL, NULL},
};

const char *const opts_tx_posargs[] = {"[FILE]", NULL};

static const cpl_choice_t wave_choices[] = {
    {"tone", "a sine at --tone from the centre"},
    {"pattern", "counting pattern, each sample unique; iqcmp.py check"},
    {NULL, NULL},
};

const cpl_hint_t opts_tx_hints[] = {
    {"factor", CPL_VALUE_CHOICE, opts_factor_choices, NULL, 0},
    {"channels", CPL_VALUE_CHOICE, opts_channel_choices, NULL, 0},
    {"wire", CPL_VALUE_CHOICE, opts_wire_choices, NULL, 0},
    {"format", CPL_VALUE_CHOICE, opts_format_choices, NULL, 0},
    {"wave", CPL_VALUE_CHOICE, wave_choices, NULL, 0},
    {"[FILE]", CPL_VALUE_FILE, NULL, NULL, 0},
    {NULL, CPL_VALUE_NONE, NULL, NULL, 0},
};

static int source_parse(const char *wave, const char *path, tx_opts_t *o)
{
    if (NULL == wave)
    {
        if (NULL == path)
        {
            return opts_error(NAME, "give a FILE, - for stdin, or --wave tone|pattern");
        }
        o->source = TX_SOURCE_FILE;
        return 0;
    }
    if (NULL != path)
    {
        return opts_error(NAME, "either a FILE or --wave, not both");
    }
    if (0 == strcmp(wave, "tone"))
    {
        o->source = TX_SOURCE_TONE;
    }
    else if (0 == strcmp(wave, "pattern"))
    {
        o->source = TX_SOURCE_PATTERN;
    }
    else
    {
        return opts_error(NAME, "invalid --wave '%s': tone or pattern", wave);
    }
    return 0;
}

/* FILE.sigmf-data without --format: what its metadata says */
static int sigmf_format_parse(tx_opts_t *o)
{
    sigmf_info_t info = {{0}, 0};
    char meta[1024];
    const uint32_t channels_n = IQNET_CHANNEL_AB == o->radio.channels ? 2u : 1u;

    if (0 != sigmf_read(o->path, &info, meta, sizeof(meta)))
    {
        return opts_error(NAME, "no SigMF metadata %s to tell the format of %s: give --format",
                          meta, o->path);
    }
    o->format = format_find_sigmf(info.datatype);
    if (NULL == o->format)
    {
        return opts_error(NAME, "%s: SigMF data type '%s' cannot be played: give --format", meta,
                          info.datatype);
    }
    if ((0 != info.channels_n) && (info.channels_n != channels_n))
    {
        return opts_error(NAME, "%s: %u channels, but --channels gives %u%s", meta,
                          info.channels_n, channels_n,
                          2 == info.channels_n ? ": give --channels AB" : "");
    }
    return 0;
}

int opts_tx_parse(int argc, char **argv, tx_opts_t *o)
{
    const char *posargs[1] = {NULL};
    const char *v = NULL;
    tx_opts_t t = {0};
    int n = opts_parse(NAME, argc, argv, opts_tx_args, opts_tx_posargs, posargs, 0, 1);

    if (0 > n)
    {
        return n;
    }
    t.path = posargs[0];
    if ((0 != source_parse(opts_value(opts_tx_args, "wave"), t.path, &t)) ||
        (0 != opts_radio_parse(NAME, opts_tx_args, IQNET_TX, &t.radio)) ||
        (0 != opts_wire_parse(NAME, opts_tx_args, &t.wire)) ||
        (0 != opts_format_parse(NAME, opts_tx_args, t.path, &t.format)) ||
        (0 != opts_limits_parse(NAME, opts_tx_args, &t.duration, &t.samples)) ||
        (0 != opts_payload_parse(NAME, opts_tx_args, &t.payload)) ||
        (0 != opts_buffer_parse(NAME, opts_tx_args, &t.buffer_bytes)))
    {
        return OPTS_ERROR;
    }
    if ((NULL != (v = opts_value(opts_tx_args, "tone"))) &&
        (0 >= (t.tones_n = num_parse_pair(v, "Hz", t.tones))))
    {
        return opts_error(NAME, "invalid --tone '%s': Hz from the centre, e.g. 100k or -250k,1M",
                          v);
    }
    t.amplitude = 0.5;
    if ((NULL != (v = opts_value(opts_tx_args, "amplitude"))) &&
        ((0 != num_parse_si(v, NULL, &t.amplitude)) || (0.0 > t.amplitude) || (1.0 < t.amplitude)))
    {
        return opts_error(NAME, "invalid --amplitude '%s': 0 to 1", v);
    }
    t.repeat = 1;
    if ((NULL != (v = opts_value(opts_tx_args, "repeat"))) &&
        ((0 != num_parse_count(v, &t.repeat)) || (0 == t.repeat)))
    {
        return opts_error(NAME, "invalid --repeat '%s': how often, 1 or more", v);
    }
    if ((NULL != (v = opts_value(opts_tx_args, "start-level"))) &&
        (0 != num_parse_uint(v, 1, 1u << 30, &t.start_level)))
    {
        return opts_error(NAME, "invalid --start-level '%s': bytes, 1 or more", v);
    }
    t.loop = 0 != opts_count(opts_tx_args, "loop");
    t.ignore_loss = 0 != opts_count(opts_tx_args, "ignore-loss");
    t.quiet = 0 != opts_count(opts_tx_args, "quiet");
    if (0 == t.radio.channels)
    {
        t.radio.channels = IQNET_CHANNEL_A;
    }
    if ((2 == t.radio.gains_n) && (IQNET_CHANNEL_AB != t.radio.channels))
    {
        return opts_error(NAME, "two gains need both channels, --channels AB");
    }
    if ((TX_SOURCE_FILE == t.source) && (NULL == opts_value(opts_tx_args, "format")) &&
        sigmf_is_data(t.path) && (0 != sigmf_format_parse(&t)))
    {
        return OPTS_ERROR;
    }
    if ((TX_SOURCE_FILE == t.source) && (0 == strcmp(t.path, "-")) &&
        ((0 != t.loop) || (1 < t.repeat)))
    {
        return opts_error(NAME, "--loop and --repeat need a file, stdin cannot be read again");
    }
    if ((TX_SOURCE_FILE != t.source) &&
        ((0 != t.loop) || (NULL != opts_value(opts_tx_args, "repeat")) ||
         (NULL != opts_value(opts_tx_args, "format"))))
    {
        return opts_error(NAME, "--loop, --repeat and --format are for a FILE, not --wave");
    }
    if ((TX_SOURCE_TONE != t.source) &&
        ((0 != t.tones_n) || (NULL != opts_value(opts_tx_args, "amplitude"))))
    {
        return opts_error(NAME, "--tone and --amplitude need --wave tone");
    }
    if ((2 == t.tones_n) && (IQNET_CHANNEL_AB != t.radio.channels))
    {
        return opts_error(NAME, "two tones need both channels, --channels AB");
    }
    *o = t;
    return n;
}
