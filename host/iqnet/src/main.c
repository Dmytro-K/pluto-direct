/* SPDX-License-Identifier: BSD-2-Clause */
/*
 * iqnet: one tool to configure the pluto-direct transceiver and to receive and transmit I/Q.
 * Here: the global options, the commands and the completion protocol.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "iqnet.h"

#include "commands.h"
#include "complete.h"
#include "num.h"
#include "opts.h"
#include "platform.h"
#include "status.h"

#ifndef IQNET_TOOL_VERSION
#define IQNET_TOOL_VERSION "0"
#endif

typedef int (*command_fn)(const global_opts_t *global, int argc, char **argv);

typedef struct
{
    const char *name;
    command_fn run;
} command_t;

static const char *const global_posargs[] = {"COMMAND", "[ARGS]", NULL};

static int cmd_help(const global_opts_t *global, int argc, char **argv);
static int cmd_completion(const global_opts_t *global, int argc, char **argv);

static const command_t commands[] = {
    {"info", cmd_info}, {"set", cmd_set},   {"rx", cmd_rx},
    {"tx", cmd_tx},     {"scan", cmd_scan}, {"completion", cmd_completion},
    {"help", cmd_help}, {NULL, NULL},
};

/* the name the program was called by, without directory and ".exe", for the completion */
static char program[64] = "iqnet";

static void program_set(const char *argv0)
{
    const char *base = argv0;
    size_t len = 0;

    for (const char *p = argv0; '\0' != *p; ++p)
    {
        if (('/' == *p) || ('\\' == *p))
        {
            base = p + 1;
        }
    }
    len = strlen(base);
    if ((4 < len) &&
        ((0 == strcmp(base + len - 4, ".exe")) || (0 == strcmp(base + len - 4, ".EXE"))))
    {
        len -= 4;
    }
    if ((0 < len) && (len < sizeof(program)))
    {
        memcpy(program, base, len);
        program[len] = '\0';
    }
}

static const command_t *command_find(const char *name)
{
    for (const command_t *c = commands; NULL != c->name; ++c)
    {
        if (0 == strcmp(c->name, name))
        {
            return c;
        }
    }
    return NULL;
}

static void commands_print(FILE *out)
{
    const cpl_program_t *p = opts_program(program);

    fprintf(out, "Commands:\n");
    for (const cpl_command_t *c = p->commands; NULL != c->name; ++c)
    {
        if (0 == c->hidden)
        {
            fprintf(out, "  %-12s %s\n", c->name, c->help);
        }
    }
    fprintf(out, "Run '%s COMMAND --help' for the options of a command.\n", program);
}

/* the global option of a word, by its long name or a unique beginning of it */
static const arg_t *global_long_find(const char *word)
{
    const size_t len = strcspn(word, "=");
    const arg_t *found = NULL;
    int ambiguous = 0;

    for (const arg_t *a = opts_global_args; NULL != a->opt.name; ++a)
    {
        if (0 == strncmp(a->opt.name, word, len))
        {
            if (strlen(a->opt.name) == len)
            {
                return a;
            }
            if (NULL != found)
            {
                ambiguous = 1;
            }
            found = a;
        }
    }
    return (0 != ambiguous) ? NULL : found; /* ambiguous: no value assumed */
}

static int global_short_has_value(char c)
{
    for (const arg_t *a = opts_global_args; NULL != a->opt.name; ++a)
    {
        if ((NULL != a->c) && (c == a->c[0]))
        {
            return ':' == a->c[1];
        }
    }
    return 0;
}

/* where the command begins: the first word that is neither a global option nor its value */
static int command_index(int argc, char **argv)
{
    for (int i = 1; i < argc; ++i)
    {
        const char *w = argv[i];

        if (0 == strcmp(w, "--"))
        {
            return i + 1;
        }
        if (('-' != w[0]) || ('\0' == w[1]))
        {
            return i;
        }
        if ('-' == w[1])
        {
            const arg_t *a = global_long_find(w + 2);

            if ((NULL != a) && (required_argument == a->opt.has_arg) && (NULL == strchr(w, '=')))
            {
                ++i;
            }
            continue;
        }
        for (const char *p = w + 1; '\0' != *p; ++p)
        {
            if (global_short_has_value(*p))
            {
                if ('\0' == p[1])
                {
                    ++i; /* the value is the next word */
                }
                break;
            }
        }
    }
    return argc;
}

static int global_parse(int argc, char **argv, global_opts_t *g)
{
    const char *posargs[1] = {NULL};
    const char *v = NULL;
    int r = opts_parse(program, argc, argv, opts_global_args, global_posargs, posargs, 0, 0);

    if (OPTS_HELP == r)
    {
        commands_print(stdout);
        return OPTS_HELP;
    }
    if (0 > r)
    {
        return OPTS_ERROR;
    }
    g->host = opts_value(opts_global_args, "host");
    g->uri = opts_value(opts_global_args, "uri");
    g->no_radio = 0 != opts_count(opts_global_args, "no-radio");
    g->verbose = opts_count(opts_global_args, "verbose");
    if ((NULL != (v = opts_value(opts_global_args, "ctrl-port"))) &&
        (0 != num_parse_uint(v, 1, 65535, &g->ctrl_port)))
    {
        return opts_error(program, "invalid --ctrl-port '%s': 1 to 65535", v);
    }
    return 0;
}

static int cmd_help(const global_opts_t *global, int argc, char **argv)
{
    const char *posargs[1] = {NULL};
    const command_t *c = NULL;
    char *help_argv[3] = {NULL, "--help", NULL};
    int r = opts_parse("iqnet help", argc, argv, opts_help_args, opts_help_posargs, posargs, 0, 1);

    if (0 > r)
    {
        return OPTS_HELP == r ? EXIT_SUCCESS : EXIT_USAGE;
    }
    if (NULL == posargs[0])
    {
        args_print_usage(program, opts_global_args, (const char **)global_posargs);
        commands_print(stdout);
        return EXIT_SUCCESS;
    }
    c = command_find(posargs[0]);
    if (NULL == c)
    {
        opts_error("iqnet help", "unknown command '%s'", posargs[0]);
        return EXIT_USAGE;
    }
    help_argv[0] = (char *)c->name;
    return c->run(global, 2, help_argv);
}

static int cmd_completion(const global_opts_t *global, int argc, char **argv)
{
    const char *posargs[1] = {NULL};
    int r = opts_parse("iqnet completion", argc, argv, opts_completion_args,
                       opts_completion_posargs, posargs, 1, 1);

    (void)global;
    if (0 > r)
    {
        return OPTS_HELP == r ? EXIT_SUCCESS : EXIT_USAGE;
    }
    if (0 != cpl_script(program, posargs[0], stdout))
    {
        return EXIT_USAGE;
    }
    return 0 == fflush(stdout) ? EXIT_SUCCESS : EXIT_FAILURE;
}

/* iqnet __complete SHELL -- WORD0 ... WORDN: candidates for the last word */
static int complete_run(int argc, char **argv)
{
    int first = 1;

    if ((2 <= argc) && (0 == strcmp(argv[1], "--")))
    {
        first = 2;
    }
    else if ((3 <= argc) && (0 == strcmp(argv[2], "--")))
    {
        first = 3; /* the shell is not needed: the output is the same for all */
    }
    if (first >= argc)
    {
        fprintf(stderr, "usage: %s __complete SHELL -- WORD...\n", program);
        return EXIT_USAGE;
    }
    if (0 != cpl_complete(opts_program(program), argc - first, (const char *const *)(argv + first),
                          stdout))
    {
        return EXIT_USAGE;
    }
    return 0 == fflush(stdout) ? EXIT_SUCCESS : EXIT_FAILURE;
}

int main(int argc, char **argv)
{
    global_opts_t global = {0};
    const command_t *c = NULL;
    int index = 0;
    int r = 0;

    plat_init();
    if (0 < argc)
    {
        program_set(argv[0]);
    }
    if ((2 <= argc) && (0 == strcmp(argv[1], "__complete")))
    {
        return complete_run(argc - 1, argv + 1);
    }
    index = command_index(argc, argv);
    r = global_parse(index, argv, &global);
    if (0 > r)
    {
        opts_cleanup(opts_global_args);
        return OPTS_HELP == r ? EXIT_SUCCESS : EXIT_USAGE;
    }
    if (0 != opts_count(opts_global_args, "version"))
    {
        printf("%s %s (iqnet library API %u)\n", program, IQNET_TOOL_VERSION, iqnet_api_version());
        opts_cleanup(opts_global_args);
        return EXIT_SUCCESS;
    }
    if (index >= argc)
    {
        fprintf(stderr, "Usage: %s [OPTIONS] COMMAND [ARGS]\n", program);
        commands_print(stderr);
        opts_cleanup(opts_global_args);
        return EXIT_USAGE;
    }
    c = command_find(argv[index]);
    if (NULL == c)
    {
        opts_error(program, "unknown command '%s'", argv[index]);
        opts_cleanup(opts_global_args);
        return EXIT_USAGE;
    }
    iqnet_set_log(0 == global.verbose   ? IQNET_LOG_WARNING
                  : 1 == global.verbose ? IQNET_LOG_INFO
                                        : IQNET_LOG_DEBUG,
                  status_log, NULL);
    r = c->run(&global, argc - index, argv + index);
    opts_cleanup(opts_global_args);
    return r;
}
