/* SPDX-License-Identifier: BSD-2-Clause */
/*
 * Shell completion for programs that parse their arguments with getopt-plus. Generic: it knows
 * nothing of the program. The program describes its commands; a small wrapper per shell calls
 * "<program> __complete <shell> -- <words>" and shows what this module prints.
 */
#ifndef COMPLETE_H
#define COMPLETE_H

#include <stdio.h>

#include "getopt-plus/getopt-plus.h"

/** What the value of an option or a positional argument is. */
typedef enum
{
    CPL_VALUE_NONE = 0, /* free text or a number: nothing to offer */
    CPL_VALUE_CHOICE,   /* one of cpl_hint_t.choices */
    CPL_VALUE_FILE,     /* a file name; cpl_hint_t.pattern may narrow it, e.g. "*.cs16" */
    CPL_VALUE_DIR,
    CPL_VALUE_HOST,
} cpl_value_t;

/** Directive bits of the last output line. */
enum
{
    CPL_NO_SPACE = 1,
    CPL_FILES = 2,
    CPL_DIRS = 4,
    CPL_HOSTS = 8,
    CPL_NO_FILES = 16,
};

typedef struct
{
    const char *value;
    const char *help; /* may be NULL */
} cpl_choice_t;

/** How to complete the value of one option, or of one positional argument. */
typedef struct
{
    const char *name;  /* long name of the option without "--", or the name of a positional */
    cpl_value_t value;
    const cpl_choice_t *choices; /* ends with {NULL, NULL}; for CPL_VALUE_CHOICE */
    const char *pattern;         /* for CPL_VALUE_FILE, may be NULL */
    int repeatable;              /* the option may be given more than once */
} cpl_hint_t;

typedef struct
{
    const char *name; /* NULL for the options before any command */
    const char *help;
    const arg_t *args;           /* the getopt-plus table of this command */
    const cpl_hint_t *hints;     /* ends with {NULL}; options without a hint take no value hint */
    const char *const *posargs;  /* names of the positionals, NULL terminated, may be NULL */
    int hidden;                  /* not offered, e.g. "__complete" */
} cpl_command_t;

/** The whole program: global options and commands. commands ends with {NULL}. */
typedef struct
{
    const char *program;
    const cpl_command_t *global;  /* may be NULL */
    const cpl_command_t *commands;
} cpl_program_t;

/**
 * Write the candidates for the last word to out, in the protocol of the wrappers.
 * @param words words of the command line up to the cursor; words[0] is the program
 * @return 0, or -1 if the arguments are malformed
 */
int cpl_complete(const cpl_program_t *program, int words_n, const char *const words[], FILE *out);

/**
 * Write the wrapper script of a shell, with the program name filled in.
 * @return 0, or -1 if the shell is unknown (then the known ones are listed on stderr)
 */
int cpl_script(const char *program, const char *shell, FILE *out);

/** Names of the shells with a wrapper, NULL terminated. */
const char *const *cpl_shells(void);

#endif /* COMPLETE_H */
