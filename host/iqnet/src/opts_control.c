/* SPDX-License-Identifier: BSD-2-Clause */
/* Options of the commands that do not stream: set, info, scan, completion, help. */
#include <string.h>

#include "iqnet.h"

#include "opts.h"
#include "opts_common.h"

#define NAME "iqnet set"

arg_t opts_set_args[] = {
    OPTS_ARG_FREQ,
    OPTS_ARG_RATE,
    {{"gain", required_argument, NULL, 0},
     "DB[,DB]  RX 0 to 71, TX 0 to 89 dB (89 = full power); two for A and B",
     0,
     "g:",
     NULL},
    {{"agc", required_argument, NULL, 0},
     "MODE  RX gain control: off, slow, fast, hybrid",
     0,
     "a:",
     NULL},
    {{"bandwidth", required_argument, NULL, 0},
     "HZ  analog bandwidth, or auto: follows the rate",
     0,
     "b:",
     NULL},
    {{"factor", required_argument, NULL, 0},
     "N  decimation (RX) or interpolation (TX) in the FPGA: 1, 2, 4, 8",
     0,
     NULL,
     NULL},
    {{"channels", required_argument, NULL, 0},
     "CH  channels of --gain and --agc: A, B or AB (default: all)",
     0,
     "c:",
     NULL},
    {{0}, NULL, 0, NULL, NULL},
};

const char *const opts_set_posargs[] = {"DIRECTION", NULL};

static const cpl_choice_t direction_choices[] = {
    {"rx", "receive side"},
    {"tx", "transmit side"},
    {NULL, NULL},
};

const cpl_hint_t opts_set_hints[] = {
    {"agc", CPL_VALUE_CHOICE, opts_agc_choices, NULL, 0},
    {"factor", CPL_VALUE_CHOICE, opts_factor_choices, NULL, 0},
    {"channels", CPL_VALUE_CHOICE, opts_channel_choices, NULL, 0},
    {"DIRECTION", CPL_VALUE_CHOICE, direction_choices, NULL, 0},
    {NULL, CPL_VALUE_NONE, NULL, NULL, 0},
};

int opts_set_parse(int argc, char **argv, set_opts_t *o)
{
    const char *posargs[1] = {NULL};
    set_opts_t s = {0};
    int n = opts_parse(NAME, argc, argv, opts_set_args, opts_set_posargs, posargs, 1, 1);

    if (0 > n)
    {
        return n;
    }
    if (0 == strcmp(posargs[0], "rx"))
    {
        s.direction = IQNET_RX;
    }
    else if (0 == strcmp(posargs[0], "tx"))
    {
        s.direction = IQNET_TX;
    }
    else
    {
        return opts_error(NAME, "invalid DIRECTION '%s': rx or tx", posargs[0]);
    }
    if (0 != opts_radio_parse(NAME, opts_set_args, s.direction, &s.radio))
    {
        return OPTS_ERROR;
    }
    if ((IQNET_TX == s.direction) && (0 <= s.radio.agc))
    {
        return opts_error(NAME, "--agc is for rx only");
    }
    if (0 != s.radio.gain_keep)
    {
        return opts_error(NAME, "--gain keep is for iqnet tx");
    }
    *o = s;
    return n;
}

arg_t opts_info_args[] = {
    {{0}, NULL, 0, NULL, NULL},
};

arg_t opts_scan_args[] = {
    {{0}, NULL, 0, NULL, NULL},
};

arg_t opts_completion_args[] = {
    {{0}, NULL, 0, NULL, NULL},
};

const char *const opts_completion_posargs[] = {"SHELL", NULL};

arg_t opts_help_args[] = {
    {{0}, NULL, 0, NULL, NULL},
};

const char *const opts_help_posargs[] = {"COMMAND", NULL};
