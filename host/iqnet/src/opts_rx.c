/* SPDX-License-Identifier: BSD-2-Clause */
#include <string.h>

#include "iqnet.h"

#include "num.h"
#include "opts.h"
#include "opts_common.h"

#define NAME "iqnet rx"

arg_t opts_rx_args[] = {
    OPTS_ARG_FREQ,
    OPTS_ARG_RATE,
    {{"gain", required_argument, NULL, 0},
     "DB[,DB]  gain 0 to 71 dB, two for A and B; sets --agc off",
     0,
     "g:",
     NULL},
    {{"agc", required_argument, NULL, 0},
     "MODE  gain control: off, slow, fast, hybrid",
     0,
     "a:",
     NULL},
    OPTS_ARG_BANDWIDTH,
    {{"factor", required_argument, NULL, 0},
     "N  decimation in the FPGA: 1, 2, 4, 8",
     0,
     NULL,
     NULL},
    OPTS_ARG_CHANNELS,
    OPTS_ARG_WIRE,
    OPTS_ARG_FORMAT,
    {{"duration", required_argument, NULL, 0},
     "TIME  stop after this long: 10, 2.5s, 500ms, 2min",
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
    {{"port", required_argument, NULL, 0},
     "PORT  local UDP port of the data (default 30432, 0 = any)",
     0,
     "u:",
     NULL},
    {{"sigmf", no_argument, NULL, 0},
     "write SigMF metadata next to FILE (FILE.sigmf-meta)",
     0,
     NULL,
     NULL},
    {{"fill-gaps", no_argument, NULL, 0},
     "write zeros for lost samples, so the time stays right",
     0,
     NULL,
     NULL},
    {{"ignore-loss", no_argument, NULL, 0},
     "exit status 0 even if samples were lost",
     0,
     NULL,
     NULL},
    {{"cs16-full", no_argument, NULL, 0},
     "cs16 with full scale 32767 (default 2047, 12 bit)",
     0,
     NULL,
     NULL},
    OPTS_ARG_BUFFER,
    OPTS_ARG_QUIET,
    {{0}, NULL, 0, NULL, NULL},
};

const char *const opts_rx_posargs[] = {"FILE", NULL};

const cpl_hint_t opts_rx_hints[] = {
    {"agc", CPL_VALUE_CHOICE, opts_agc_choices, NULL, 0},
    {"factor", CPL_VALUE_CHOICE, opts_factor_choices, NULL, 0},
    {"channels", CPL_VALUE_CHOICE, opts_channel_choices, NULL, 0},
    {"wire", CPL_VALUE_CHOICE, opts_wire_choices, NULL, 0},
    {"format", CPL_VALUE_CHOICE, opts_format_choices, NULL, 0},
    {"FILE", CPL_VALUE_FILE, NULL, NULL, 0},
    {NULL, CPL_VALUE_NONE, NULL, NULL, 0},
};

int opts_rx_parse(int argc, char **argv, rx_opts_t *o)
{
    const char *posargs[1] = {NULL};
    const char *v = NULL;
    rx_opts_t r = {0};
    int n = opts_parse(NAME, argc, argv, opts_rx_args, opts_rx_posargs, posargs, 1, 1);

    if (0 > n)
    {
        return n;
    }
    r.path = posargs[0];
    if ((0 != opts_radio_parse(NAME, opts_rx_args, IQNET_RX, &r.radio)) ||
        (0 != opts_wire_parse(NAME, opts_rx_args, &r.wire)) ||
        (0 != opts_format_parse(NAME, opts_rx_args, r.path, &r.format)) ||
        (0 != opts_limits_parse(NAME, opts_rx_args, &r.duration, &r.samples)) ||
        (0 != opts_payload_parse(NAME, opts_rx_args, &r.payload)) ||
        (0 != opts_buffer_parse(NAME, opts_rx_args, &r.buffer_bytes)))
    {
        return OPTS_ERROR;
    }
    r.port = 30432;
    if (NULL != (v = opts_value(opts_rx_args, "port")))
    {
        if (0 != num_parse_uint(v, 0, 65535, &r.port))
        {
            return opts_error(NAME, "invalid --port '%s': 0 to 65535", v);
        }
        r.port_set = 1;
    }
    r.sigmf = 0 != opts_count(opts_rx_args, "sigmf");
    r.fill_gaps = 0 != opts_count(opts_rx_args, "fill-gaps");
    r.ignore_loss = 0 != opts_count(opts_rx_args, "ignore-loss");
    r.cs16_full = 0 != opts_count(opts_rx_args, "cs16-full");
    r.quiet = 0 != opts_count(opts_rx_args, "quiet");
    if (0 == r.radio.channels)
    {
        r.radio.channels = IQNET_CHANNEL_A;
    }
    if ((2 == r.radio.gains_n) && (IQNET_CHANNEL_AB != r.radio.channels))
    {
        return opts_error(NAME, "two gains need both channels, --channels AB");
    }
    if ((0 != r.sigmf) && (0 == strcmp(r.path, "-")))
    {
        return opts_error(NAME, "--sigmf needs a FILE, not stdout");
    }
    if ((0 != r.sigmf) && (NULL == r.format->sigmf))
    {
        return opts_error(NAME, "SigMF has no data type for %s", r.format->name);
    }
    *o = r;
    return n;
}
