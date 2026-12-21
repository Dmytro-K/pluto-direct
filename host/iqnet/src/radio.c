/* SPDX-License-Identifier: BSD-2-Clause */
#include <math.h>
#include <stdlib.h>

#include "device.h"
#include "num.h"
#include "radio.h"

static const char *const agc_names[] = {"off", "slow", "fast", "hybrid"};

const char *radio_direction_name(int direction)
{
    return IQNET_RX == direction ? "RX" : "TX";
}

static int radio_fail(int direction, const char *what, double value, const char *unit, int rc)
{
    char text[160];
    char number[48];

    num_format(number, sizeof(number), value, unit);
    snprintf(text, sizeof(text), "cannot set the %s %s to %s", radio_direction_name(direction),
             what, number);
    return device_fail(text, rc);
}

static int rate_apply(iqnet_device *device, int direction, const radio_opts_t *o)
{
    double rate = 0.0;
    int rc = IQNET_OK;

    if (0 != o->factor)
    {
        rc = iqnet_set_factor(device, direction, o->factor);
        if (IQNET_OK != rc)
        {
            return radio_fail(direction, IQNET_RX == direction ? "decimation" : "interpolation",
                              (double)o->factor, "", rc);
        }
    }
    if (0 == o->rate_set)
    {
        return EXIT_SUCCESS;
    }
    rc = 0 != o->factor ? iqnet_set_rate(device, direction, o->rate)
                        : iqnet_set_rate_auto(device, direction, o->rate);
    if (IQNET_OK != rc)
    {
        return radio_fail(direction, "rate", o->rate, "SPS", rc);
    }
    if ((IQNET_OK == iqnet_get_rate(device, direction, &rate)) && (1.0 < fabs(rate - o->rate)))
    {
        char got[48];

        num_format(got, sizeof(got), rate, "SPS");
        fprintf(stderr, "iqnet: the %s rate is %s, the nearest the AD9361 can do\n",
                radio_direction_name(direction), got);
    }
    return EXIT_SUCCESS;
}

static int gains_apply(iqnet_device *device, int direction, const radio_opts_t *o)
{
    for (int ch = 0; ch < 2; ++ch)
    {
        const double gain = 2 == o->gains_n ? o->gains[ch] : o->gains[0];
        int rc = IQNET_OK;

        if (0 == (o->channels & (1u << ch)))
        {
            continue;
        }
        if (IQNET_RX == direction)
        {
            const int mode = 0 > o->agc ? (0 < o->gains_n ? IQNET_AGC_OFF : -1) : o->agc;

            if ((0 <= mode) && (IQNET_OK != (rc = iqnet_set_agc(device, ch, mode))))
            {
                char what[64];

                snprintf(what, sizeof(what), "cannot set the gain control of channel %c to %s",
                         'A' + ch, agc_names[mode]);
                return device_fail(what, rc);
            }
        }
        if ((0 < o->gains_n) && (IQNET_OK != (rc = iqnet_set_gain(device, direction, ch, gain))))
        {
            return radio_fail(direction, 0 == ch ? "gain of channel A" : "gain of channel B", gain,
                              "dB", rc);
        }
    }
    return EXIT_SUCCESS;
}

int radio_apply(iqnet_device *device, int direction, const radio_opts_t *o)
{
    int rc = IQNET_OK;

    if (EXIT_SUCCESS != rate_apply(device, direction, o))
    {
        return EXIT_FAILURE;
    }
    if ((0 != o->bandwidth_set) || (0 != o->rate_set))
    {
        rc = iqnet_set_bandwidth(device, direction, o->bandwidth_set ? o->bandwidth : 0.0);
        if (IQNET_OK != rc)
        {
            return radio_fail(direction, "bandwidth", o->bandwidth, "Hz", rc);
        }
    }
    if ((0 != o->freq_set) && (IQNET_OK != (rc = iqnet_set_frequency(device, direction, o->freq))))
    {
        return radio_fail(direction, "frequency", o->freq, "Hz", rc);
    }
    return gains_apply(device, direction, o);
}

void radio_describe(const radio_state_t *s, uint32_t channels, char *buffer, size_t size)
{
    const char *names = IQNET_CHANNEL_AB == channels  ? "channels A and B"
                        : IQNET_CHANNEL_B == channels ? "channel B"
                                                      : "channel A";
    const int ch = IQNET_CHANNEL_B == channels ? 1 : 0;
    const int agc = s->agc[ch];
    char rate[32];
    char freq[32];

    if (0 == s->known)
    {
        snprintf(buffer, size, "no radio control, %s", names);
        return;
    }
    num_format(rate, sizeof(rate), s->rate, "SPS");
    num_format(freq, sizeof(freq), s->freq, "Hz");
    if ((0 < agc) && (4 > agc))
    {
        /* the AGC sets it: the value is only that of this moment */
        snprintf(buffer, size, "%s at %s, gain %g dB by AGC %s, %s", rate, freq, s->gains[ch],
                 agc_names[agc], names);
        return;
    }
    snprintf(buffer, size, "%s at %s, gain %g dB, %s", rate, freq, s->gains[ch], names);
}

radio_state_t radio_read(iqnet_device *device, int direction, uint32_t channels_n)
{
    radio_state_t s = {0};

    s.agc[0] = -1;
    s.agc[1] = -1;
    if (IQNET_OK != iqnet_get_frequency(device, direction, &s.freq))
    {
        return s; /* no radio control */
    }
    s.known = 1;
    iqnet_get_rate(device, direction, &s.rate);
    iqnet_get_bandwidth(device, direction, &s.bandwidth);
    iqnet_get_factor(device, direction, &s.factor);
    for (uint32_t ch = 0; (ch < channels_n) && (ch < 2); ++ch)
    {
        iqnet_get_gain(device, direction, (int)ch, &s.gains[ch]);
        if ((IQNET_RX == direction) && (IQNET_OK != iqnet_get_agc(device, (int)ch, &s.agc[ch])))
        {
            s.agc[ch] = -1;
        }
    }
    return s;
}

void radio_print(const radio_state_t *s, int direction, uint32_t channels_n, FILE *out)
{
    char number[48];
    const char *dir = radio_direction_name(direction);

    if (0 == s->known)
    {
        fprintf(out, "%s  settings unknown: no radio control\n", dir);
        return;
    }
    num_format(number, sizeof(number), s->freq, "Hz");
    fprintf(out, "%s  frequency   %s\n", dir, number);
    num_format(number, sizeof(number), s->rate, "SPS");
    fprintf(out, "%s  rate        %s, %s %u in the FPGA\n", dir, number,
            IQNET_RX == direction ? "decimation" : "interpolation", s->factor);
    num_format(number, sizeof(number), s->bandwidth, "Hz");
    fprintf(out, "%s  bandwidth   %s\n", dir, number);
    for (uint32_t ch = 0; (ch < channels_n) && (ch < 2); ++ch)
    {
        fprintf(out, "%s  gain %c      %g dB", dir, (char)('A' + ch), s->gains[ch]);
        if ((IQNET_RX == direction) && (0 <= s->agc[ch]) && (4 > s->agc[ch]))
        {
            fprintf(out, ", gain control %s", agc_names[s->agc[ch]]);
        }
        fprintf(out, "\n");
    }
}
