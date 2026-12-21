/* SPDX-License-Identifier: BSD-2-Clause */
/* Options that several commands have, the same in each, and the choices of their values. */
#ifndef IQNET_OPTS_COMMON_H
#define IQNET_OPTS_COMMON_H

#include <stdint.h>

#include "opts.h"

#define OPTS_ARG_FREQ                                                                             \
    {{"freq", required_argument, NULL, 0}, "HZ  centre frequency: 433.92M, 2.4G", 0, "f:", NULL}
#define OPTS_ARG_RATE                                                                             \
    {{"rate", required_argument, NULL, 0},                                                        \
     "SPS  samples per second: 2.5M, 30.72M (shared by RX and TX)",                               \
     0,                                                                                           \
     "r:",                                                                                        \
     NULL}
#define OPTS_ARG_BANDWIDTH                                                                        \
    {{"bandwidth", required_argument, NULL, 0},                                                   \
     "HZ  analog bandwidth, or auto: follows the rate (default with --rate)",                     \
     0,                                                                                           \
     "b:",                                                                                        \
     NULL}
#define OPTS_ARG_CHANNELS                                                                         \
    {{"channels", required_argument, NULL, 0}, "CH  A, B or AB", 0, "c:", NULL}
#define OPTS_ARG_WIRE                                                                             \
    {{"wire", required_argument, NULL, 0},                                                        \
     "FMT  samples in the network: auto (default), cs16, cs12, cs8",                              \
     0,                                                                                           \
     "w:",                                                                                        \
     NULL}
#define OPTS_ARG_FORMAT                                                                           \
    {{"format", required_argument, NULL, 0},                                                      \
     "FMT  file: cs16, cs8, cu8, cf32, cs12 (default: from the extension, else cs16)",            \
     0,                                                                                           \
     "F:",                                                                                        \
     NULL}
#define OPTS_ARG_PAYLOAD                                                                          \
    {{"payload", required_argument, NULL, 0},                                                     \
     "BYTES  I/Q bytes per datagram, multiple of 24, at most 8952 (default 1440)",                \
     0,                                                                                           \
     "p:",                                                                                        \
     NULL}
#define OPTS_ARG_JUMBO                                                                            \
    {{"jumbo", no_argument, NULL, 0},                                                             \
     "jumbo frames, --payload 8952; needs MTU 9000 here and on every switch",                     \
     0,                                                                                           \
     NULL,                                                                                        \
     NULL}
#define OPTS_ARG_BUFFER                                                                           \
    {{"buffer", required_argument, NULL, 0},                                                      \
     "BYTES  memory between the network and the file (default 64Mi)",                             \
     0,                                                                                           \
     NULL,                                                                                        \
     NULL}
#define OPTS_ARG_QUIET                                                                            \
    {{"quiet", no_argument, NULL, 0}, "no status line and no summary", 0, "q", NULL}

extern const cpl_choice_t opts_agc_choices[];
extern const cpl_choice_t opts_factor_choices[];
extern const cpl_choice_t opts_channel_choices[];
extern const cpl_choice_t opts_wire_choices[];
extern cpl_choice_t opts_format_choices[];

/* 16 + 8952 + 8 + 20 bytes fit an MTU of 9000; the library rounds down to what the format needs */
#define OPTS_PAYLOAD_JUMBO 8952u

/** --payload and --jumbo. @return 0 or OPTS_ERROR */
int opts_payload_parse(const char *name, const arg_t *args, uint32_t *payload);

/** --buffer. @return 0 or OPTS_ERROR */
int opts_buffer_parse(const char *name, const arg_t *args, uint64_t *bytes);

#endif /* IQNET_OPTS_COMMON_H */
