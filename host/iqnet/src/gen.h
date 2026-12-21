/* SPDX-License-Identifier: BSD-2-Clause */
/*
 * Generators of iqnet tx, sample for sample those of iqnet_tx -w tone|pattern: the values are
 * made at the resolution of the wire format (16, 12 or 8 bit) and handed to the library as CS16
 * shifted to the top, which it shifts back without rounding. So "iqcmp.py check" works on what
 * the board plays.
 */
#ifndef IQNET_GEN_H
#define IQNET_GEN_H

#include <stddef.h>
#include <stdint.h>

typedef enum
{
    GEN_TONE,
    GEN_PATTERN,
} gen_wave_t;

typedef struct
{
    gen_wave_t wave;
    uint32_t channels_n;
    int full_scale; /* 32767, 2047 or 127: that of the wire format */
    int shift;      /* to CS16 of the library: 0, 4 or 8 */
    uint32_t phase[2];
    uint32_t phase_step[2];
    uint64_t n;    /* samples made so far */
    int16_t *tone; /* one period, I and Q */
} gen_t;

/**
 * @param wire IQNET_WIRE_CS16, _CS12 or _CS8, the format the stream really uses
 * @param cycles tone frequency per channel in cycles per sample, -0.5 to 0.5
 * @param amplitude tone, 0 to 1 of full scale
 * @return 0, or -1 without memory
 */
int gen_init(gen_t *g, gen_wave_t wave, uint32_t wire, uint32_t channels_n, const double cycles[2],
             double amplitude);
void gen_free(gen_t *g);

/** The next samples, CS16 (int16 I, Q), one plane per channel. */
void gen_fill(gen_t *g, int16_t *const *planes, size_t samples);

/**
 * One sample of the pattern at the resolution of the wire format (iqnet_tx.c pattern_sample).
 * @param channel position among the channels that are sent; the second one is the complement
 */
void gen_pattern_sample(uint64_t n, uint32_t channel, int full_scale, int16_t iq[2]);

#endif /* IQNET_GEN_H */
