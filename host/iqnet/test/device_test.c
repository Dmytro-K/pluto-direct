/* SPDX-License-Identifier: BSD-2-Clause */
/* Which entries of a scan are one board, without a scan: the fake libiio finds one entry only. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "iqnet.h"

#include "device.h"

static int failures;

#define CHECK(cond)                                                                               \
    do                                                                                            \
    {                                                                                             \
        if (!(cond))                                                                              \
        {                                                                                         \
            ++failures;                                                                           \
            fprintf(stderr, "FAIL %s:%d %s\n", __FILE__, __LINE__, #cond);                        \
        }                                                                                         \
    } while (0)

#define ENTRIES_MAX 8

typedef struct
{
    iqnet_device_info infos[ENTRIES_MAX];
    size_t board_of[ENTRIES_MAX];
    size_t chosen[ENTRIES_MAX];
    size_t n;
} entries_t;

static void entry_add(entries_t *e, const char *host, const char *label)
{
    iqnet_device_info *info = &e->infos[e->n++];

    info->struct_size = sizeof(*info);
    snprintf(info->uri, sizeof(info->uri), "ip:%s", host);
    snprintf(info->host, sizeof(info->host), "%s", host);
    snprintf(info->label, sizeof(info->label), "%s", label);
}

static size_t entries_group(entries_t *e)
{
    return device_boards_group(e->infos, e->n, e->board_of, e->chosen);
}

/* the host of the entry chosen for a board */
static const char *chosen_host(const entries_t *e, size_t board)
{
    return e->infos[e->chosen[board]].host;
}

static void one_board_twice_test(void)
{
    entries_t e = {0};

    /* the same board over USB (RNDIS) and over Ethernet, USB found first */
    entry_add(&e, "192.168.2.1", "192.168.2.1 (PlutoSDR (Z7020-AD9361)), serial=1044730a1997");
    entry_add(&e, "192.168.1.20", "192.168.1.20 (PlutoSDR (Z7020-AD9361)), serial=1044730a1997");
    CHECK(1 == entries_group(&e));
    CHECK(0 == strcmp(chosen_host(&e, 0), "192.168.1.20"));
    CHECK((0 == e.board_of[0]) && (0 == e.board_of[1]));
}

static void same_host_test(void)
{
    entries_t e = {0};

    /* found on two interfaces, no serial in the label */
    entry_add(&e, "192.168.1.20", "192.168.1.20 (PlutoSDR)");
    entry_add(&e, "192.168.1.20", "192.168.1.20 (PlutoSDR)");
    CHECK(1 == entries_group(&e));
    CHECK(0 == e.chosen[0]);
}

static void two_boards_test(void)
{
    entries_t e = {0};

    entry_add(&e, "192.168.1.20", "192.168.1.20 (PlutoSDR), serial=aaaa");
    entry_add(&e, "192.168.1.21", "192.168.1.21 (PlutoSDR), serial=aaab");
    entry_add(&e, "192.168.2.1", "192.168.2.1 (PlutoSDR), serial=aaab");
    entry_add(&e, "192.168.1.22", "192.168.1.22 (PlutoSDR)");
    entry_add(&e, "192.168.1.23", "192.168.1.23 (PlutoSDR)");
    CHECK(4 == entries_group(&e));
    CHECK(0 == strcmp(chosen_host(&e, 0), "192.168.1.20"));
    CHECK(0 == strcmp(chosen_host(&e, 1), "192.168.1.21"));
    CHECK(0 == strcmp(chosen_host(&e, 2), "192.168.1.22"));
    CHECK(0 == strcmp(chosen_host(&e, 3), "192.168.1.23"));
    CHECK(1 == e.board_of[2]);
}

static void only_usb_test(void)
{
    entries_t e = {0};

    entry_add(&e, "192.168.2.1", "192.168.2.1 (PlutoSDR), serial=aaaa");
    CHECK(1 == entries_group(&e));
    CHECK(0 == strcmp(chosen_host(&e, 0), "192.168.2.1"));
    CHECK(0 == device_boards_group(e.infos, 0, e.board_of, e.chosen));
}

/* A and C share the host, B and C the serial: all three are one board */
static void through_third_test(void)
{
    entries_t e = {0};

    entry_add(&e, "192.168.1.20", "192.168.1.20 (PlutoSDR)");
    entry_add(&e, "192.168.2.1", "192.168.2.1 (PlutoSDR), serial=aaaa");
    entry_add(&e, "192.168.1.20", "192.168.1.20 (PlutoSDR), serial=aaaa");
    CHECK(1 == entries_group(&e));
    CHECK(0 == strcmp(chosen_host(&e, 0), "192.168.1.20"));
    CHECK((0 == e.board_of[0]) && (0 == e.board_of[1]) && (0 == e.board_of[2]));
}

/* IPv4 over Ethernet wins over IPv6 link-local and over USB, whatever comes first */
static void ipv6_test(void)
{
    entries_t e = {0};

    entry_add(&e, "192.168.2.1", "192.168.2.1 (PlutoSDR), serial=aaaa");
    entry_add(&e, "fe80::1%eth0", "fe80::1%eth0 (PlutoSDR), serial=aaaa");
    entry_add(&e, "192.168.1.20", "192.168.1.20 (PlutoSDR), serial=aaaa");
    CHECK(1 == entries_group(&e));
    CHECK(0 == strcmp(chosen_host(&e, 0), "192.168.1.20"));
}

int main(void)
{
    one_board_twice_test();
    same_host_test();
    two_boards_test();
    only_usb_test();
    through_third_test();
    ipv6_test();
    if (0 != failures)
    {
        fprintf(stderr, "%d checks failed\n", failures);
        return EXIT_FAILURE;
    }
    printf("all checks passed\n");
    return EXIT_SUCCESS;
}
