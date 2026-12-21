/* SPDX-License-Identifier: BSD-2-Clause */
/* The commands: each takes its own arguments (argv[0] is its name) and returns the exit status. */
#ifndef IQNET_COMMANDS_H
#define IQNET_COMMANDS_H

#include "opts.h"

int cmd_info(const global_opts_t *global, int argc, char **argv);
int cmd_set(const global_opts_t *global, int argc, char **argv);
int cmd_scan(const global_opts_t *global, int argc, char **argv);
int cmd_rx(const global_opts_t *global, int argc, char **argv);
int cmd_tx(const global_opts_t *global, int argc, char **argv);

#endif /* IQNET_COMMANDS_H */
