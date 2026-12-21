/* SPDX-License-Identifier: BSD-2-Clause */
#include <math.h>
#include <stdlib.h>

#include "iqnet.h"

#include "gen.h"

#define TONE_BITS 16

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

/* as phase_step() of iqnet_tx.c */
static uint32_t phase_step(double cycles)
{
    return (uint32_t)(int64_t)llround((cycles - floor(cycles)) * 4294967296.0);
}

int gen_init(gen_t *g, gen_wave_t wave, uint32_t wire, uint32_t channels_n, const double cycles[2],
             double amplitude)
{
    const gen_t empty = {0};

    *g = empty;
    g->wave = wave;
    g->channels_n = channels_n;
    g->full_scale = IQNET_WIRE_CS8 == wire ? 127 : IQNET_WIRE_CS12 == wire ? 2047 : 32767;
    g->shift = IQNET_WIRE_CS8 == wire ? 8 : IQNET_WIRE_CS12 == wire ? 4 : 0;
    g->phase_step[0] = phase_step(cycles[0]);
    g->phase_step[1] = phase_step(cycles[1]);
    if (GEN_TONE != wave)
    {
        return 0;
    }
    g->tone = malloc(sizeof(int16_t) * 2u * (1u << TONE_BITS));
    if (NULL == g->tone)
    {
        return -1;
    }
    for (uint32_t i = 0; i < (1u << TONE_BITS); ++i)
    {
        const double scale = g->full_scale * amplitude;
        const double a = 2 * M_PI * (double)i / (1u << TONE_BITS);

        g->tone[2 * i] = (int16_t)lrint(scale * cos(a));
        g->tone[2 * i + 1] = (int16_t)lrint(scale * sin(a));
    }
    return 0;
}

void gen_free(gen_t *g)
{
    free(g->tone);
    g->tone = NULL;
}

void gen_pattern_sample(uint64_t n, uint32_t channel, int full_scale, int16_t iq[2])
{
    const uint32_t flip = 0 != channel ? 0xfffu : 0u;
    const uint32_t k = (uint32_t)n;
    uint32_t i = 0;
    uint32_t q = 0;

    if (127 == full_scale)
    {
        iq[0] = (int16_t)(int8_t)(uint8_t)(k ^ flip);
        iq[1] = (int16_t)(int8_t)(uint8_t)((171u * k + (k >> 8) + 0x5au) ^ flip);
        return;
    }
    i = (k ^ flip) & 0xfffu;
    q = ((2731u * k + (k >> 12) + 0x5a5u) ^ flip) & 0xfffu;
    iq[0] = (int16_t)((int)(i ^ 0x800u) - 0x800);
    iq[1] = (int16_t)((int)(q ^ 0x800u) - 0x800);
    if (32767 == full_scale)
    {
        /* the DAC takes the upper 12 bits */
        iq[0] = (int16_t)(iq[0] * 16);
        iq[1] = (int16_t)(iq[1] * 16);
    }
}

void gen_fill(gen_t *g, int16_t *const *planes, size_t samples)
{
    const int scale = 1 << g->shift;

    for (uint32_t ch = 0; ch < g->channels_n; ++ch)
    {
        int16_t *out = planes[ch];

        if (GEN_PATTERN == g->wave)
        {
            for (size_t k = 0; k < samples; ++k)
            {
                int16_t iq[2];

                gen_pattern_sample(g->n + k, ch, g->full_scale, iq);
                out[2 * k] = (int16_t)(iq[0] * scale);
                out[2 * k + 1] = (int16_t)(iq[1] * scale);
            }
            continue;
        }
        for (size_t k = 0; k < samples; ++k)
        {
            const uint32_t index = g->phase[ch] >> (32 - TONE_BITS);

            out[2 * k] = (int16_t)(g->tone[2 * index] * scale);
            out[2 * k + 1] = (int16_t)(g->tone[2 * index + 1] * scale);
            g->phase[ch] += g->phase_step[ch];
        }
    }
    g->n += samples;
}
