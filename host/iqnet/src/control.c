/* SPDX-License-Identifier: BSD-2-Clause */
/* The commands without a stream: info, set, scan. */
#include <stdio.h>
#include <stdlib.h>

#include "iqnet.h"

#include "commands.h"
#include "device.h"
#include "num.h"
#include "radio.h"

static void range_print(iqnet_device *device, int direction, int what, const char *name,
                        const char *unit)
{
    double min = 0.0;
    double max = 0.0;
    char low[48];
    char high[48];

    if (IQNET_OK != iqnet_get_range(device, direction, what, &min, &max))
    {
        return;
    }
    num_format(low, sizeof(low), min, unit);
    num_format(high, sizeof(high), max, unit);
    printf("%s  %-11s %s to %s\n", radio_direction_name(direction), name, low, high);
}

static void ranges_print(iqnet_device *device, int direction)
{
    range_print(device, direction, IQNET_RANGE_FREQUENCY, "frequency", "Hz");
    range_print(device, direction, IQNET_RANGE_GAIN, "gain", "dB");
    range_print(device, direction, IQNET_RANGE_BANDWIDTH, "bandwidth", "Hz");
    range_print(device, direction, IQNET_RANGE_RATE, "rate", "SPS");
    range_print(device, direction, IQNET_RANGE_RATE_AUTO, "rate, auto", "SPS");
}

int cmd_info(const global_opts_t *global, int argc, char **argv)
{
    const char *posargs[1] = {NULL};
    iqnet_config config = {0};
    iqnet_caps caps = {0};
    iqnet_device *device = NULL;
    radio_state_t state = {0};
    int r = opts_parse("iqnet info", argc, argv, opts_info_args, NULL, posargs, 0, 0);

    if (0 > r)
    {
        return OPTS_HELP == r ? EXIT_SUCCESS : EXIT_USAGE;
    }
    config.flags = IQNET_OPEN_RADIO_OPTIONAL;
    if (EXIT_SUCCESS != device_open(global, config, &device))
    {
        return EXIT_FAILURE;
    }
    caps.struct_size = sizeof(caps);
    r = iqnet_get_caps(device, &caps);
    if (IQNET_OK != r)
    {
        iqnet_close(device);
        return device_fail("cannot read the capabilities of the board", r);
    }
    printf("board       %s\n", device_host());
    printf("streams     RX %s, TX %s, %u channel%s\n", caps.rx ? "yes" : "no",
           caps.tx ? "yes" : "no", caps.channels, 1 == caps.channels ? "" : "s");
    printf("FPGA        decimation up to %u, interpolation up to %u\n", caps.max_decim,
           caps.max_interp);
    printf("compression %s\n", caps.adlns ? "ad8-b32, ad6-b32" : "none");
    printf("radio       %s\n", caps.radio ? "controlled through libiio"
                                          : "no control: settings can be neither read nor set");
    printf("library     API version %u\n", iqnet_api_version());
    if (0 != caps.radio)
    {
        for (int direction = IQNET_RX; 0 <= direction; --direction)
        {
            state = radio_read(device, direction, caps.channels);
            radio_print(&state, direction, caps.channels, stdout);
        }
        for (int direction = IQNET_RX; 0 <= direction; --direction)
        {
            ranges_print(device, direction);
        }
    }
    iqnet_close(device);
    return EXIT_SUCCESS;
}

int cmd_set(const global_opts_t *global, int argc, char **argv)
{
    set_opts_t o = {0};
    iqnet_config config = {0};
    iqnet_caps caps = {0};
    iqnet_device *device = NULL;
    radio_state_t state = {0};
    int r = opts_set_parse(argc, argv, &o);

    if (0 > r)
    {
        return OPTS_HELP == r ? EXIT_SUCCESS : EXIT_USAGE;
    }
    if (0 != global->no_radio)
    {
        fprintf(stderr, "iqnet set: --no-radio leaves nothing to set\n");
        return EXIT_USAGE;
    }
    if (EXIT_SUCCESS != device_open(global, config, &device))
    {
        return EXIT_FAILURE;
    }
    caps.struct_size = sizeof(caps);
    iqnet_get_caps(device, &caps);
    if (0 == o.radio.channels)
    {
        o.radio.channels = 2 == caps.channels ? IQNET_CHANNEL_AB : IQNET_CHANNEL_A;
    }
    if ((2 > caps.channels) && (0 != (o.radio.channels & IQNET_CHANNEL_B)))
    {
        iqnet_close(device);
        fprintf(stderr, "iqnet set: the board has only channel A\n");
        return EXIT_USAGE;
    }
    if (EXIT_SUCCESS != radio_apply(device, o.direction, &o.radio))
    {
        iqnet_close(device);
        return EXIT_FAILURE;
    }
    state = radio_read(device, o.direction, caps.channels);
    radio_print(&state, o.direction, caps.channels, stdout);
    iqnet_close(device);
    return EXIT_SUCCESS;
}

int cmd_scan(const global_opts_t *global, int argc, char **argv)
{
    const char *posargs[1] = {NULL};
    iqnet_scan *scan = NULL;
    int r = opts_parse("iqnet scan", argc, argv, opts_scan_args, NULL, posargs, 0, 0);
    int n = 0;

    (void)global;
    if (0 > r)
    {
        return OPTS_HELP == r ? EXIT_SUCCESS : EXIT_USAGE;
    }
    n = iqnet_scan_create(&scan);
    if (0 > n)
    {
        return device_fail("cannot look for boards", n);
    }
    for (uint32_t i = 0; i < (uint32_t)n; ++i)
    {
        iqnet_device_info info = {0};

        info.struct_size = sizeof(info);
        if (IQNET_OK == iqnet_scan_get(scan, i, &info))
        {
            printf("%-16s %-24s %s\n", info.host, info.uri, info.label);
        }
    }
    iqnet_scan_free(scan);
    if (0 == n)
    {
        fprintf(stderr, "iqnet: no board found\n");
        return EXIT_FAILURE;
    }
    return EXIT_SUCCESS;
}
