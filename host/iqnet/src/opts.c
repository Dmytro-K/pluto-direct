/* SPDX-License-Identifier: BSD-2-Clause */
#include <ctype.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "iqnet.h"

#include "num.h"
#include "opts.h"
#include "opts_common.h"

#define POSARGS_MAX 4

/* ------------------------------------------------------------------ parsing helpers */

static int arg_is_end(const arg_t *a)
{
    return (NULL == a->c) && (NULL == a->opt.name);
}

int opts_parse(const char *name, int argc, char **argv, arg_t *args,
               const char *const *posargs_names, const char **posargs, int posargs_min,
               int posargs_max)
{
    const char *found[POSARGS_MAX + 1] = {0};
    char *command = argv[0];
    int r = 0;

    /* getopt and the usage say "iqnet rx", not "rx" */
    argv[0] = (char *)name;
    optind = 0; /* glibc and mingw-w64 begin anew with 0 */
    opterr = 1;
    r = args_parse(argc, argv, args, (const char **)posargs_names, found, 0);
    argv[0] = command;
    if (ARGS_HELP == r)
    {
        return OPTS_HELP;
    }
    if (-2 == r)
    {
        fprintf(stderr, "%s: out of memory\n", name);
        return OPTS_ERROR;
    }
    if (0 > r)
    {
        return OPTS_ERROR;
    }
    if (argc - optind > r)
    {
        return opts_error(name, "unexpected argument '%s'", argv[optind + r]);
    }
    if (r < posargs_min)
    {
        return opts_error(name, "%s is missing", posargs_names[r]);
    }
    for (int i = 0; (i < posargs_max) && (i < POSARGS_MAX); ++i)
    {
        posargs[i] = found[i];
    }
    return r;
}

const char *opts_value(const arg_t *args, const char *name)
{
    for (const arg_t *a = args; !arg_is_end(a); ++a)
    {
        if ((NULL != a->opt.name) && (0 == strcmp(a->opt.name, name)))
        {
            const char *last = NULL;

            for (const arg_list_t *l = a->arg; NULL != l; l = l->next)
            {
                last = l->head;
            }
            return last;
        }
    }
    return NULL;
}

uint32_t opts_count(const arg_t *args, const char *name)
{
    for (const arg_t *a = args; !arg_is_end(a); ++a)
    {
        if ((NULL != a->opt.name) && (0 == strcmp(a->opt.name, name)))
        {
            return a->count;
        }
    }
    return 0;
}

int opts_error(const char *name, const char *format, ...)
{
    va_list ap;

    fprintf(stderr, "%s: ", name);
    va_start(ap, format);
    vfprintf(stderr, format, ap);
    va_end(ap);
    fprintf(stderr, "\nTry '%s --help'.\n", name);
    return OPTS_ERROR;
}

void opts_cleanup(arg_t *args)
{
    args_cleanup(args);
    for (arg_t *a = args; !arg_is_end(a); ++a)
    {
        a->arg = NULL;
        a->count = 0;
    }
}

/* ------------------------------------------------------------------ global options */

arg_t opts_global_args[] = {
    {{"host", required_argument, NULL, 0},
     "ADDR  the board (default: $IQNET_HOST, else the one board 'iqnet scan' finds)",
     0,
     "H:",
     NULL},
    {{"ctrl-port", required_argument, NULL, 0},
     "PORT  TCP port of iqnetd (default 30433)",
     0,
     NULL,
     NULL},
    {{"uri", required_argument, NULL, 0},
     "URI  libiio context of the radio (default ip:ADDR)",
     0,
     NULL,
     NULL},
    {{"no-radio", no_argument, NULL, 0},
     "only stream: no libiio, the radio stays as it is",
     0,
     NULL,
     NULL},
    {{"verbose", no_argument, NULL, 0}, "messages of the library; twice: debug", 0, "v", NULL},
    {{"version", no_argument, NULL, 0}, "print the version", 0, NULL, NULL},
    {{0}, NULL, 0, NULL, NULL},
};

const cpl_hint_t opts_global_hints[] = {
    {"host", CPL_VALUE_HOST, NULL, NULL, 0},
    {"verbose", CPL_VALUE_NONE, NULL, NULL, 1},
    {NULL, CPL_VALUE_NONE, NULL, NULL, 0},
};

const cpl_hint_t opts_no_hints[] = {
    {NULL, CPL_VALUE_NONE, NULL, NULL, 0},
};

/* ------------------------------------------------------------------ shared values */

static int text_equal_nocase(const char *a, const char *b)
{
    for (; ('\0' != *a) && ('\0' != *b); ++a, ++b)
    {
        if (tolower((unsigned char)*a) != tolower((unsigned char)*b))
        {
            return 0;
        }
    }
    return *a == *b;
}

static int channels_parse(const char *text, uint32_t *channels)
{
    if (text_equal_nocase(text, "A"))
    {
        *channels = IQNET_CHANNEL_A;
    }
    else if (text_equal_nocase(text, "B"))
    {
        *channels = IQNET_CHANNEL_B;
    }
    else if (text_equal_nocase(text, "AB"))
    {
        *channels = IQNET_CHANNEL_AB;
    }
    else
    {
        return -1;
    }
    return 0;
}

static int agc_parse(const char *text, int *mode)
{
    static const char *const names[] = {"off", "slow", "fast", "hybrid"};

    for (int i = 0; i < 4; ++i)
    {
        if (0 == strcmp(text, names[i]))
        {
            *mode = i; /* IQNET_AGC_OFF .. IQNET_AGC_HYBRID */
            return 0;
        }
    }
    return -1;
}

int opts_radio_parse(const char *name, const arg_t *args, int direction, radio_opts_t *radio)
{
    const double gain_max = IQNET_RX == direction ? 71.0 : 89.0;
    radio_opts_t o = {0};
    const char *v = NULL;

    o.agc = -1;
    if (NULL != (v = opts_value(args, "freq")))
    {
        if ((0 != num_parse_si(v, "Hz", &o.freq)) || (0.0 >= o.freq))
        {
            return opts_error(name, "invalid --freq '%s': give Hz, e.g. 433.92M or 2.4G", v);
        }
        o.freq_set = 1;
    }
    if (NULL != (v = opts_value(args, "rate")))
    {
        if ((0 != num_parse_si(v, "sps", &o.rate)) || (0.0 >= o.rate))
        {
            return opts_error(name, "invalid --rate '%s': give samples per second, e.g. 2.5M", v);
        }
        o.rate_set = 1;
    }
    if (NULL != (v = opts_value(args, "bandwidth")))
    {
        o.bandwidth_set = 1;
        if ((0 != strcmp(v, "auto")) &&
            ((0 != num_parse_si(v, "Hz", &o.bandwidth)) || (0.0 >= o.bandwidth)))
        {
            return opts_error(name, "invalid --bandwidth '%s': give Hz, e.g. 5M, or auto", v);
        }
    }
    if (NULL != (v = opts_value(args, "factor")))
    {
        if ((0 != num_parse_uint(v, 1, 8, &o.factor)) || (0 != (o.factor & (o.factor - 1))))
        {
            return opts_error(name, "invalid --factor '%s': 1, 2, 4 or 8", v);
        }
    }
    if (NULL != (v = opts_value(args, "channels")))
    {
        if (0 != channels_parse(v, &o.channels))
        {
            return opts_error(name, "invalid --channels '%s': A, B or AB", v);
        }
    }
    if (NULL != (v = opts_value(args, "agc")))
    {
        if (0 != agc_parse(v, &o.agc))
        {
            return opts_error(name, "invalid --agc '%s': off, slow, fast or hybrid", v);
        }
    }
    if (NULL != (v = opts_value(args, "gain")))
    {
        if ((IQNET_TX == direction) && (0 == strcmp(v, "keep")))
        {
            o.gain_keep = 1;
        }
        else
        {
            o.gains_n = num_parse_pair(v, "dB", o.gains);
            if ((0 >= o.gains_n) || (0.0 > o.gains[0]) || (gain_max < o.gains[0]) ||
                ((2 == o.gains_n) && ((0.0 > o.gains[1]) || (gain_max < o.gains[1]))))
            {
                return opts_error(name,
                                  "invalid --gain '%s': dB from 0 to %g, or two of them "
                                  "for A and B (e.g. 30,40)%s",
                                  v, gain_max, IQNET_TX == direction ? ", or keep" : "");
            }
        }
        if ((0 < o.gains_n) && (IQNET_AGC_OFF < o.agc))
        {
            return opts_error(name, "--gain sets the gain by hand: it cannot go with --agc %s",
                              opts_value(args, "agc"));
        }
        if ((2 == o.gains_n) && (0 != o.channels) && (IQNET_CHANNEL_AB != o.channels))
        {
            return opts_error(name, "two gains need both channels, --channels AB");
        }
    }
    *radio = o;
    return 0;
}

int opts_wire_parse(const char *name, const arg_t *args, uint32_t *wire)
{
    static const char *const names[] = {"cs16", "cs12", "cs8", "auto", "ad8-b32", "ad6-b32"};
    const char *v = opts_value(args, "wire");

    *wire = IQNET_WIRE_AUTO;
    if (NULL == v)
    {
        return 0;
    }
    for (uint32_t i = 0; i < sizeof(names) / sizeof(names[0]); ++i)
    {
        if (0 == strcmp(v, names[i]))
        {
            *wire = i; /* in the order of IQNET_WIRE_* */
            return 0;
        }
    }
    return opts_error(name, "invalid --wire '%s': auto, cs16, cs12, cs8, ad8-b32 or ad6-b32", v);
}

int opts_format_parse(const char *name, const arg_t *args, const char *path,
                      const file_format_t **format)
{
    const char *v = opts_value(args, "format");

    if (NULL != v)
    {
        *format = format_find(v);
        if (NULL == *format)
        {
            char names[128] = "";

            for (const file_format_t *f = format_list(); NULL != f->name; ++f)
            {
                strncat(names, " ", sizeof(names) - strlen(names) - 1);
                strncat(names, f->name, sizeof(names) - strlen(names) - 1);
            }
            return opts_error(name, "invalid --format '%s', one of:%s", v, names);
        }
        return 0;
    }
    *format = NULL == path ? NULL : format_guess(path);
    if (NULL == *format)
    {
        *format = format_find("cs16");
    }
    return 0;
}

int opts_limits_parse(const char *name, const arg_t *args, double *duration, uint64_t *samples)
{
    const char *v = opts_value(args, "duration");

    *duration = -1.0;
    *samples = 0;
    if ((NULL != v) && (0 != num_parse_duration(v, duration)))
    {
        return opts_error(name, "invalid --duration '%s': seconds, or e.g. 500ms, 2min, 1h", v);
    }
    v = opts_value(args, "samples");
    if ((NULL != v) && ((0 != num_parse_count(v, samples)) || (0 == *samples)))
    {
        return opts_error(name, "invalid --samples '%s': a count, e.g. 1000, 2.5M, 64Mi", v);
    }
    return 0;
}

const cpl_choice_t opts_agc_choices[] = {
    {"off", "gain set by hand"},
    {"slow", "slow attack"},
    {"fast", "fast attack"},
    {"hybrid", "hybrid"},
    {NULL, NULL},
};

const cpl_choice_t opts_factor_choices[] = {
    {"1", NULL}, {"2", NULL}, {"4", NULL}, {"8", NULL}, {NULL, NULL},
};

const cpl_choice_t opts_channel_choices[] = {
    {"A", "channel A"},
    {"B", "channel B"},
    {"AB", "both, samples of A and B alternate in the file"},
    {NULL, NULL},
};

const cpl_choice_t opts_wire_choices[] = {
    {"auto", "the best that fits 1 Gbit/s"},
    {"cs16", "4 bytes per sample, about 29 MSPS on one channel"},
    {"cs12", "3 bytes per sample, about 39 MSPS"},
    {"cs8", "2 bytes per sample, about 59 MSPS"},
    {"ad8-b32", "compressed, 2.06 bytes, about 57 MSPS, less noise than cs8"},
    {"ad6-b32", "compressed, 1.56 bytes, about 74 MSPS"},
    {NULL, NULL},
};

/* filled from format_list() by opts_program() */
cpl_choice_t opts_format_choices[8];

int opts_payload_parse(const char *name, const arg_t *args, uint32_t *payload)
{
    const char *v = opts_value(args, "payload");

    *payload = 0;
    if (0 != opts_count(args, "jumbo"))
    {
        if (NULL != v)
        {
            return opts_error(name, "--jumbo and --payload: give one of them");
        }
        *payload = OPTS_PAYLOAD_JUMBO;
        return 0;
    }
    if ((NULL != v) &&
        ((0 != num_parse_uint(v, 24, OPTS_PAYLOAD_JUMBO, payload)) || (0 != *payload % 24u)))
    {
        return opts_error(name, "invalid --payload '%s': a multiple of 24 from 24 to 8952", v);
    }
    return 0;
}

int opts_buffer_parse(const char *name, const arg_t *args, uint64_t *bytes)
{
    const char *v = opts_value(args, "buffer");

    *bytes = 64u << 20;
    if ((NULL != v) && ((0 != num_parse_count(v, bytes)) || ((1u << 20) > *bytes) ||
                        ((uint64_t)1 << 34) < *bytes))
    {
        return opts_error(name, "invalid --buffer '%s': bytes from 1Mi to 16Gi, e.g. 256Mi", v);
    }
    return 0;
}

/* ------------------------------------------------------------------ the program */

static const char *const no_posargs[] = {NULL};

const cpl_program_t *opts_program(const char *program)
{
    static cpl_command_t global = {NULL,
                                   "control the pluto-direct transceiver and stream I/Q",
                                   opts_global_args,
                                   opts_global_hints,
                                   no_posargs,
                                   0};
    static cpl_choice_t shells[8];
    static cpl_choice_t commands_choices[16];
    static cpl_hint_t completion_hints[] = {
        {"SHELL", CPL_VALUE_CHOICE, shells, NULL, 0},
        {NULL, CPL_VALUE_NONE, NULL, NULL, 0},
    };
    static cpl_hint_t help_hints[] = {
        {"COMMAND", CPL_VALUE_CHOICE, commands_choices, NULL, 0},
        {NULL, CPL_VALUE_NONE, NULL, NULL, 0},
    };
    static const cpl_command_t commands[] = {
        {"info", "show the board, its settings and their ranges", opts_info_args, opts_no_hints,
         no_posargs, 0},
        {"set", "change settings of the radio without streaming", opts_set_args, opts_set_hints,
         opts_set_posargs, 0},
        {"rx", "receive I/Q into a file or stdout", opts_rx_args, opts_rx_hints, opts_rx_posargs,
         0},
        {"tx", "transmit I/Q from a file, stdin or a generator", opts_tx_args, opts_tx_hints,
         opts_tx_posargs, 0},
        {"scan", "look for boards in the network", opts_scan_args, opts_no_hints, no_posargs, 0},
        {"completion", "print the completion script of a shell", opts_completion_args,
         completion_hints, opts_completion_posargs, 0},
        {"help", "help of a command", opts_help_args, help_hints, opts_help_posargs, 0},
        {"__complete", "candidates for the shell completion", opts_help_args, opts_no_hints,
         no_posargs, 1},
        {NULL, NULL, NULL, NULL, NULL, 0},
    };
    static cpl_program_t description = {NULL, &global, commands};

    if (NULL == shells[0].value)
    {
        const char *const *names = cpl_shells();
        size_t n = 0;

        for (size_t i = 0; (NULL != names[i]) && (i + 1 < sizeof(shells) / sizeof(shells[0])); ++i)
        {
            shells[i].value = names[i];
        }
        n = 0;
        for (const file_format_t *f = format_list();
             (NULL != f->name) &&
             (n + 1 < sizeof(opts_format_choices) / sizeof(opts_format_choices[0]));
             ++f)
        {
            opts_format_choices[n].value = f->name;
            opts_format_choices[n].help = f->help;
            ++n;
        }
        n = 0;
        for (const cpl_command_t *c = commands; NULL != c->name; ++c)
        {
            if ((0 == c->hidden) &&
                (n + 1 < sizeof(commands_choices) / sizeof(commands_choices[0])))
            {
                commands_choices[n].value = c->name;
                commands_choices[n].help = c->help;
                ++n;
            }
        }
    }
    description.program = program;
    return &description;
}
