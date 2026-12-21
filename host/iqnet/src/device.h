/* SPDX-License-Identifier: BSD-2-Clause */
/* Opening the board with the global options, and errors of the library in words. */
#ifndef IQNET_DEVICE_H
#define IQNET_DEVICE_H

#include <stddef.h>

#include "iqnet.h"

#include "opts.h"

/**
 * Open the board. Without --host, $IQNET_HOST or --uri the network is searched, and the board
 * is taken if it is the only one.
 * @param config rx_port, payload, flags and the like of the command; struct_size, host, uri
 *               and ctrl_port are filled in here
 * @return EXIT_SUCCESS, or EXIT_FAILURE after a message on stderr
 */
int device_open(const global_opts_t *global, iqnet_config config, iqnet_device **device);

/**
 * Print "iqnet: <what>: <reason>" and what may help, on stderr.
 * @param rc the IQNET_ERR_* of the failed call
 * @return EXIT_FAILURE
 */
int device_fail(const char *what, int rc);

/**
 * Which entries of a scan are different boards. One board is often found more than once, over
 * Ethernet and over USB (RNDIS, 192.168.2.1): entries are the same board if their hosts are
 * equal or if their labels carry the same "serial=", also through a third entry.
 * @param infos the entries of the scan
 * @param n number of entries
 * @param board_of gets the board of each entry (n values)
 * @param chosen gets the entry to use for each board (up to n values): its first IPv4 address
 *               or name outside 192.168.2.0/24, else its first IPv6 address, else its first
 *               entry
 * @return number of boards
 */
size_t device_boards_group(const iqnet_device_info *infos, size_t n, size_t *board_of,
                           size_t *chosen);

/** The address the device was opened with, for messages. */
const char *device_host(void);

#endif /* IQNET_DEVICE_H */
