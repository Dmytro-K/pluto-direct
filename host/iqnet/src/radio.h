/* SPDX-License-Identifier: BSD-2-Clause */
/* The AD9361 settings of one direction: write them from the options, read them back. */
#ifndef IQNET_RADIO_H
#define IQNET_RADIO_H

#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

#include "iqnet.h"

#include "opts.h"

typedef struct
{
    int known; /* 0 without radio control */
    double freq;
    double rate;
    double bandwidth;
    uint32_t factor;
    double gains[2];
    int agc[2]; /* RX only; -1 = unknown */
} radio_state_t;

/**
 * Write what the options give, in the order the AD9361 needs: factor, rate, bandwidth,
 * frequency, gain control, gain. Gains and gain control go to the channels in o->channels.
 * @return EXIT_SUCCESS, or EXIT_FAILURE after a message
 */
int radio_apply(iqnet_device *device, int direction, const radio_opts_t *o);

/** Read the settings of a direction; channels_n channels of gain. */
radio_state_t radio_read(iqnet_device *device, int direction, uint32_t channels_n);

/** One line per setting, for info and -v. */
void radio_print(const radio_state_t *state, int direction, uint32_t channels_n, FILE *out);

/**
 * The settings in a few words for the first line of rx and tx: "2.5 MSPS at 433.92 MHz, gain
 * 30 dB, channel A", or "no radio control, channel A".
 */
void radio_describe(const radio_state_t *state, uint32_t channels, char *buffer, size_t size);

/** "RX" or "TX" */
const char *radio_direction_name(int direction);

#endif /* IQNET_RADIO_H */
