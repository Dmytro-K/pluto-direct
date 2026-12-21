/* SPDX-License-Identifier: BSD-2-Clause */
/* The status line of rx and tx: once a second on stderr, in place on a terminal. */
#ifndef IQNET_STATUS_H
#define IQNET_STATUS_H

#include <stdint.h>

#include "iqnet.h"

typedef struct
{
    int enabled;
    int tty;
    int shown; /* a line is on the terminal without its newline */
    double start;
    double last;
    uint64_t last_samples;
} status_t;

status_t status_begin(int enabled);

/** @return 1 if the line is on and a second has passed since the last one */
int status_due(const status_t *s, double now);

/**
 * @param samples per channel so far
 * @param text the rest of the line
 */
void status_print(status_t *s, double now, uint64_t samples, const char *text);

/** Ends the line on a terminal, so that other messages begin on their own. */
void status_end(status_t *s);

/** Prints a message of the library (iqnet_set_log) so that it does not run into the status line.
 */
void IQNET_CALL status_log(int level, const char *text, void *user);

#endif /* IQNET_STATUS_H */
