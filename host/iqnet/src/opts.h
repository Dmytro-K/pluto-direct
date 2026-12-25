/* SPDX-License-Identifier: BSD-2-Clause */
/*
 * The command line: one getopt-plus table per command, the completion hints next to it, and the
 * parsed options as structs. The tables are the only description of the options; help and shell
 * completion are made from them.
 */
#ifndef IQNET_OPTS_H
#define IQNET_OPTS_H

#include <stdint.h>

#include "complete.h"
#include "format.h"
#include "getopt-plus/getopt-plus.h"

#define EXIT_USAGE 2
#define EXIT_IMPAIRED 3 /* the transfer is complete, but samples were lost */

/* ------------------------------------------------------------------ parsing helpers */

#define OPTS_HELP ARGS_HELP /* --help was given and printed */
#define OPTS_ERROR (-1)     /* the command line is wrong; it has been said */

/**
 * Parse the options of a command with getopt-plus.
 * @param name what messages start with, e.g. "iqnet rx"
 * @param argv argv[0] is the command; the array may be permuted
 * @param posargs gets posargs_max entries; the rest stay NULL
 * @return number of positionals, OPTS_HELP or OPTS_ERROR
 */
int opts_parse(const char *name, int argc, char **argv, arg_t *args,
               const char *const *posargs_names, const char **posargs, int posargs_min,
               int posargs_max);

/** The value of the last --name, NULL if it was not given. */
const char *opts_value(const arg_t *args, const char *name);

/** How often --name was given. */
uint32_t opts_count(const arg_t *args, const char *name);

/** Prints "<name>: <message>" and a hint to --help on stderr. @return OPTS_ERROR */
int opts_error(const char *name, const char *format, ...)
#if defined(__GNUC__)
    __attribute__((format(printf, 2, 3)))
#endif
    ;

/** Frees what getopt-plus has collected. */
void opts_cleanup(arg_t *args);

/* ------------------------------------------------------------------ the options */

typedef struct
{
    const char *host;
    const char *uri;
    uint32_t ctrl_port; /* 0 = default */
    int no_radio;
    uint32_t verbose;
} global_opts_t;

/** Settings of the AD9361 for one direction, as set, rx and tx take them. */
typedef struct
{
    int freq_set;
    double freq;
    int gains_n; /* 0, 1: every channel, 2: A and B */
    double gains[2];
    int gain_keep; /* TX: "keep" was given */
    int agc;       /* IQNET_AGC_*, -1 = not given */
    int bandwidth_set;
    double bandwidth; /* 0 = follows the rate */
    int rate_set;
    double rate;
    uint32_t factor;   /* 0 = not given */
    uint32_t channels; /* IQNET_CHANNEL_*, 0 = not given */
} radio_opts_t;

typedef struct
{
    radio_opts_t radio;
    uint32_t wire; /* IQNET_WIRE_* */
    const file_format_t *format;
    const char *path; /* "-" = stdout */
    double duration;  /* seconds, negative = no limit */
    uint64_t samples; /* 0 = no limit */
    uint32_t payload; /* 0 = default */
    uint32_t port;    /* local UDP port; 0 = any free one */
    int port_set;
    int sigmf;
    int fill_gaps;
    int ignore_loss;
    int quiet;
    int cs16_full;
    uint64_t buffer_bytes;
} rx_opts_t;

typedef enum
{
    TX_SOURCE_FILE = 0,
    TX_SOURCE_TONE,
    TX_SOURCE_PATTERN,
} tx_source_t;

typedef struct
{
    radio_opts_t radio;
    uint32_t wire;
    const file_format_t *format;
    tx_source_t source;
    const char *path; /* "-" = stdin */
    int tones_n;      /* 0 = default, 1/64 and -1/64 of the rate */
    double tones[2];  /* Hz from the centre */
    double amplitude;
    int loop;
    uint64_t repeat;
    double duration;
    uint64_t samples;
    uint32_t payload;
    uint32_t start_level;
    int ignore_loss;
    int quiet;
    uint64_t buffer_bytes;
} tx_opts_t;

typedef struct
{
    int direction; /* IQNET_RX or IQNET_TX */
    radio_opts_t radio;
} set_opts_t;

/* ------------------------------------------------------------------ tables, per command */

extern arg_t opts_global_args[];
extern const cpl_hint_t opts_global_hints[];

extern arg_t opts_rx_args[];
extern const cpl_hint_t opts_rx_hints[];
extern const char *const opts_rx_posargs[];
int opts_rx_parse(int argc, char **argv, rx_opts_t *o);

extern arg_t opts_tx_args[];
extern const cpl_hint_t opts_tx_hints[];
extern const char *const opts_tx_posargs[];
int opts_tx_parse(int argc, char **argv, tx_opts_t *o);

extern arg_t opts_set_args[];
extern const cpl_hint_t opts_set_hints[];
extern const char *const opts_set_posargs[];
int opts_set_parse(int argc, char **argv, set_opts_t *o);

extern arg_t opts_info_args[];
extern arg_t opts_scan_args[];
extern arg_t opts_completion_args[];
extern arg_t opts_help_args[];
extern const char *const opts_completion_posargs[];
extern const char *const opts_help_posargs[];
extern const cpl_hint_t opts_no_hints[];

/** The common radio options of a command table. @return 0 or OPTS_ERROR */
int opts_radio_parse(const char *name, const arg_t *args, int direction, radio_opts_t *radio);

/** Wire format: auto, cs16, cs12, cs8, ad8-b32, ad6-b32. @return 0 or OPTS_ERROR */
int opts_wire_parse(const char *name, const arg_t *args, uint32_t *wire);

/** --format, or what the extension of path says, or the default. @return 0 or OPTS_ERROR */
int opts_format_parse(const char *name, const arg_t *args, const char *path,
                      const file_format_t **format);

/** --duration and --samples. @return 0 or OPTS_ERROR */
int opts_limits_parse(const char *name, const arg_t *args, double *duration, uint64_t *samples);

/* ------------------------------------------------------------------ the program */

/** The whole command line for help and completion; program = the name it was called by. */
const cpl_program_t *opts_program(const char *program);

#endif /* IQNET_OPTS_H */
