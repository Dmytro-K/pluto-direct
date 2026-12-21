/* SPDX-License-Identifier: BSD-2-Clause */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "device.h"

static char host_used[128];

static const char *error_hint(int rc)
{
    switch (rc)
    {
        case IQNET_ERR_CONNECT:
            return "Check the address (--host or IQNET_HOST) and that the board runs "
                   "pluto-direct; 'iqnet scan' lists the boards it finds.";
        case IQNET_ERR_BUSY:
            return "Another program streams from the board, or the local UDP port is in use "
                   "(--port 0 takes a free one).";
        case IQNET_ERR_NO_LIBIIO:
            return "Install libiio 0.x, or give --no-radio to stream without radio control.";
        case IQNET_ERR_NOT_SUPPORTED:
            return "The board, its firmware or --no-radio do not allow it.";
        default:
            return NULL;
    }
}

int device_fail(const char *what, int rc)
{
    const char *text = iqnet_last_error();
    const char *hint = error_hint(rc);

    fprintf(stderr, "iqnet: %s: %s\n", what, ('\0' != *text) ? text : iqnet_strerror(rc));
    if (NULL != hint)
    {
        fprintf(stderr, "%s\n", hint);
    }
    return EXIT_FAILURE;
}

const char *device_host(void)
{
    return host_used;
}

/* the serial number in a label of libiio ("... serial=104473..."); its length, 0 if none */
static size_t label_serial(const char *label, const char **serial)
{
    const char *s = strstr(label, "serial=");

    if (NULL == s)
    {
        return 0;
    }
    *serial = s + strlen("serial=");
    return strcspn(*serial, ", )");
}

static int entries_same(const iqnet_device_info *a, const iqnet_device_info *b)
{
    const char *serial_a = NULL;
    const char *serial_b = NULL;
    size_t len = 0;

    if (('\0' != a->host[0]) && (0 == strcmp(a->host, b->host)))
    {
        return 1;
    }
    len = label_serial(a->label, &serial_a);
    return (0 < len) && (len == label_serial(b->label, &serial_b)) &&
           (0 == strncmp(serial_a, serial_b, len));
}

/* how good an address of a board is: 0 IPv4 or a name, 1 IPv6, 2 USB (RNDIS); lower is better */
static int host_rank(const char *host)
{
    if (0 == strncmp(host, "192.168.2.", strlen("192.168.2.")))
    {
        return 2;
    }
    return (NULL != strchr(host, ':')) ? 1 : 0;
}

size_t device_boards_group(const iqnet_device_info *infos, size_t n, size_t *board_of,
                           size_t *chosen)
{
    size_t boards_n = 0;
    int changed = 1;

    /* each entry starts as its own board; equal entries take the lower one until nothing moves,
       so that A = C and C = B also join A and B */
    for (size_t i = 0; i < n; ++i)
    {
        board_of[i] = i;
    }
    while (0 != changed)
    {
        changed = 0;
        for (size_t i = 0; i < n; ++i)
        {
            for (size_t j = 0; j < i; ++j)
            {
                if ((board_of[i] != board_of[j]) && (0 != entries_same(&infos[i], &infos[j])))
                {
                    const size_t low = board_of[i] < board_of[j] ? board_of[i] : board_of[j];
                    const size_t high = board_of[i] < board_of[j] ? board_of[j] : board_of[i];

                    for (size_t k = 0; k < n; ++k)
                    {
                        if (high == board_of[k])
                        {
                            board_of[k] = low;
                        }
                    }
                    changed = 1;
                }
            }
        }
    }
    /* number the boards in the order of their first entry, and choose the best address */
    for (size_t i = 0; i < n; ++i)
    {
        if (board_of[i] == i)
        {
            const size_t first = i;

            chosen[boards_n] = i;
            for (size_t k = i; k < n; ++k)
            {
                if (board_of[k] == first)
                {
                    if (host_rank(infos[k].host) < host_rank(infos[chosen[boards_n]].host))
                    {
                        chosen[boards_n] = k;
                    }
                    board_of[k] = boards_n;
                }
            }
            ++boards_n;
        }
    }
    return boards_n;
}

/* the entries of a scan, and which of them are different boards */
typedef struct
{
    iqnet_device_info *infos;
    size_t *board_of;
    size_t *chosen;
    size_t boards_n;
} scan_boards_t;

static void scan_boards_free(scan_boards_t *b)
{
    free(b->infos);
    free(b->board_of);
    free(b->chosen);
}

static int scan_boards_read(const iqnet_scan *scan, size_t n, scan_boards_t *b)
{
    int rc = IQNET_OK;

    b->infos = calloc(n, sizeof(*b->infos));
    b->board_of = calloc(n, sizeof(*b->board_of));
    b->chosen = calloc(n, sizeof(*b->chosen));
    if ((NULL == b->infos) || (NULL == b->board_of) || (NULL == b->chosen))
    {
        fprintf(stderr, "iqnet: out of memory\n");
        return -1;
    }
    for (size_t i = 0; i < n; ++i)
    {
        b->infos[i].struct_size = sizeof(b->infos[i]);
        rc = iqnet_scan_get(scan, (uint32_t)i, &b->infos[i]);
        if (IQNET_OK != rc)
        {
            device_fail("cannot read the boards found", rc);
            return -1;
        }
    }
    b->boards_n = device_boards_group(b->infos, n, b->board_of, b->chosen);
    return 0;
}

/* the only board in the network, or an error that says why there is none */
static int host_find(char *host, size_t size)
{
    iqnet_scan *scan = NULL;
    scan_boards_t boards = {0};
    int n = iqnet_scan_create(&scan);

    if (0 > n)
    {
        device_fail("no --host given, and looking for boards failed", n);
        return -1;
    }
    if (0 == n)
    {
        fprintf(stderr, "iqnet: no --host given, and no board was found in the network.\n"
                        "Give the address with --host or IQNET_HOST.\n");
        iqnet_scan_free(scan);
        return -1;
    }
    if (0 != scan_boards_read(scan, (size_t)n, &boards))
    {
        scan_boards_free(&boards);
        iqnet_scan_free(scan);
        return -1;
    }
    iqnet_scan_free(scan);
    if (1 != boards.boards_n)
    {
        fprintf(stderr,
                "iqnet: no --host given, and %zu boards were found: choose one with "
                "--host or IQNET_HOST\n",
                boards.boards_n);
        for (size_t b = 0; b < boards.boards_n; ++b)
        {
            const iqnet_device_info *info = &boards.infos[boards.chosen[b]];

            fprintf(stderr, "  %-16s %s\n", info->host, info->label);
        }
        scan_boards_free(&boards);
        return -1;
    }
    snprintf(host, size, "%s", boards.infos[boards.chosen[0]].host);
    scan_boards_free(&boards);
    fprintf(stderr, "iqnet: using the board at %s\n", host);
    return 0;
}

int device_open(const global_opts_t *global, iqnet_config config, iqnet_device **device)
{
    const char *host = global->host;
    char what[192];
    int rc = 0;

    if (NULL == host)
    {
        host = getenv("IQNET_HOST");
        if ((NULL != host) && ('\0' == *host))
        {
            host = NULL;
        }
    }
    if ((NULL == host) && (NULL == global->uri))
    {
        if (0 != host_find(host_used, sizeof(host_used)))
        {
            return EXIT_FAILURE;
        }
        host = host_used;
    }
    else
    {
        snprintf(host_used, sizeof(host_used), "%s", NULL != host ? host : global->uri);
    }

    config.struct_size = sizeof(config);
    config.host = host;
    config.uri = global->uri;
    config.ctrl_port = global->ctrl_port;
    if (0 != global->no_radio)
    {
        config.flags |= IQNET_OPEN_NO_RADIO;
    }
    rc = iqnet_open(&config, device);
    if (IQNET_OK != rc)
    {
        snprintf(what, sizeof(what), "cannot open the board at %s", host_used);
        return device_fail(what, rc);
    }
    return EXIT_SUCCESS;
}
