/* SPDX-License-Identifier: BSD-2-Clause */
/*
 * Completion of a command line described by getopt-plus tables (see complete.h). The wrappers in
 * shells/ are the other side of the protocol. Output:
 *
 *   value[<TAB>help]   one candidate per line, already narrowed to the word being completed
 *   :<directive>       last line, a decimal mask of CPL_* bits
 *
 * With CPL_FILES the candidate lines are not values but glob patterns, one per line, that narrow
 * the file names (directories are always offered). With CPL_FILES, CPL_DIRS or CPL_HOSTS and a
 * word of the form "-...=value", the shell completes the part after the first '='.
 *
 * The command line is read the way getopt_long reads it: short options may be combined (-vH),
 * a required value is the rest of the word or the next word, an optional value only the rest of
 * the word (-l2, --level=2), long options may be abbreviated, "--" ends the options. getopt-plus
 * adds -h/--help to every table. Options before the command belong to the global table.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "complete.h"
#include "complete_scripts.h"

#define CPL_NONE SIZE_MAX

typedef enum
{
    CPL_ARG_NO = 0,
    CPL_ARG_REQUIRED,
    CPL_ARG_OPTIONAL,
} cpl_has_arg_t;

/* Where the words before the cursor left the parse. */
typedef struct
{
    const cpl_command_t *cmd; /* options and positionals in effect; NULL: none */
    size_t args_n;            /* entries of cmd->args; index args_n is the implicit help */
    unsigned char *given;     /* per option: seen before the cursor */
    int help_long;            /* the implicit --help exists */
    int help_short;           /* the implicit -h exists */
    int at_global;            /* before the command */
    size_t posargs_n;         /* positionals of this command before the cursor */
    int options_end;          /* "--" seen */
    int unknown;              /* unknown command: nothing is known */
} cpl_state_t;

static const char CPL_HELP[] = "Print this help";

static size_t args_count(const arg_t *args)
{
    size_t n = 0;

    if (NULL == args)
    {
        return 0;
    }
    while ((NULL != args[n].c) || (NULL != args[n].opt.name))
    {
        ++n;
    }
    return n;
}

static char arg_short(const arg_t *arg)
{
    /* A leading '+', '-' or ':' would be a flag of getopt, not an option. */
    if ((NULL == arg->c) || ('\0' == arg->c[0]) || (NULL != strchr("+-:", arg->c[0])))
    {
        return '\0';
    }
    return arg->c[0];
}

static int command_has_commands(const cpl_program_t *program)
{
    return (NULL != program->commands) && (NULL != program->commands[0].name);
}

static const cpl_command_t *command_find(const cpl_program_t *program, const char *name)
{
    if (!command_has_commands(program))
    {
        return NULL;
    }
    for (const cpl_command_t *cmd = program->commands; NULL != cmd->name; ++cmd)
    {
        if (0 == strcmp(cmd->name, name))
        {
            return cmd;
        }
    }
    return NULL;
}

static const cpl_hint_t *hint_find(const cpl_command_t *cmd, const char *name)
{
    if ((NULL == cmd) || (NULL == cmd->hints) || (NULL == name))
    {
        return NULL;
    }
    for (const cpl_hint_t *hint = cmd->hints; NULL != hint->name; ++hint)
    {
        if (0 == strcmp(hint->name, name))
        {
            return hint;
        }
    }
    return NULL;
}

static const char *posarg_name(const cpl_command_t *cmd, size_t index)
{
    if ((NULL == cmd) || (NULL == cmd->posargs))
    {
        return NULL;
    }
    for (size_t i = 0; NULL != cmd->posargs[i]; ++i)
    {
        if (i == index)
        {
            return cmd->posargs[i];
        }
    }
    return NULL;
}

static void state_enter(cpl_state_t *state, const cpl_command_t *cmd, int at_global)
{
    unsigned char *given = state->given;

    *state = (cpl_state_t){0};
    state->given = given;
    state->cmd = cmd;
    state->at_global = at_global;
    state->args_n = (NULL == cmd) ? 0 : args_count(cmd->args);
    memset(given, 0, state->args_n + 1);
    if (NULL == cmd)
    {
        return;
    }
    state->help_long = 1;
    state->help_short = 1;
    for (size_t i = 0; i < state->args_n; ++i)
    {
        if ((NULL != cmd->args[i].opt.name) && (0 == strcmp(cmd->args[i].opt.name, "help")))
        {
            state->help_long = 0;
        }
        if ('h' == arg_short(&cmd->args[i]))
        {
            state->help_short = 0;
        }
    }
}

static const char *option_long(const cpl_state_t *state, size_t index)
{
    if (index < state->args_n)
    {
        return state->cmd->args[index].opt.name;
    }
    return state->help_long ? "help" : NULL;
}

static char option_short(const cpl_state_t *state, size_t index)
{
    if (index < state->args_n)
    {
        return arg_short(&state->cmd->args[index]);
    }
    return state->help_short ? 'h' : '\0';
}

static const char *option_help(const cpl_state_t *state, size_t index)
{
    return (index < state->args_n) ? state->cmd->args[index].help : CPL_HELP;
}

static cpl_has_arg_t option_long_has_arg(const cpl_state_t *state, size_t index)
{
    if (index >= state->args_n)
    {
        return CPL_ARG_NO;
    }
    switch (state->cmd->args[index].opt.has_arg)
    {
        case required_argument:
            return CPL_ARG_REQUIRED;
        case optional_argument:
            return CPL_ARG_OPTIONAL;
        default:
            return CPL_ARG_NO;
    }
}

static cpl_has_arg_t option_short_has_arg(const cpl_state_t *state, size_t index)
{
    if (index >= state->args_n)
    {
        return CPL_ARG_NO;
    }
    const size_t colons_n = strspn(state->cmd->args[index].c + 1, ":");
    if (0 == colons_n)
    {
        return CPL_ARG_NO;
    }
    return (1 == colons_n) ? CPL_ARG_REQUIRED : CPL_ARG_OPTIONAL;
}

/* The hint of an option: by its long name, or by its letter for an option without one. */
static const cpl_hint_t *option_hint(const cpl_state_t *state, size_t index)
{
    if (index >= state->args_n)
    {
        return NULL;
    }
    const arg_t *arg = &state->cmd->args[index];
    if (NULL != arg->opt.name)
    {
        return hint_find(state->cmd, arg->opt.name);
    }
    const char letter[2] = {arg_short(arg), '\0'};
    return hint_find(state->cmd, letter);
}

/* Not offered again: given before and not repeatable. */
static int option_used(const cpl_state_t *state, size_t index)
{
    const cpl_hint_t *hint = option_hint(state, index);

    return state->given[index] && ((NULL == hint) || !hint->repeatable);
}

/* An exact long name, or an unambiguous abbreviation as getopt_long takes it. */
static size_t option_find_long(const cpl_state_t *state, const char *name, size_t len)
{
    size_t found = CPL_NONE;
    int ambiguous = 0;

    if (0 == len)
    {
        return CPL_NONE;
    }
    for (size_t i = 0; i <= state->args_n; ++i)
    {
        const char *opt = option_long(state, i);
        if ((NULL == opt) || (0 != strncmp(opt, name, len)))
        {
            continue;
        }
        if ('\0' == opt[len])
        {
            return i;
        }
        ambiguous = (CPL_NONE != found);
        found = i;
    }
    return ambiguous ? CPL_NONE : found;
}

static size_t option_find_short(const cpl_state_t *state, char letter)
{
    for (size_t i = 0; i <= state->args_n; ++i)
    {
        if (('\0' != letter) && (letter == option_short(state, i)))
        {
            return i;
        }
    }
    return CPL_NONE;
}

static int text_starts(const char *text, const char *prefix)
{
    return 0 == strncmp(text, prefix, strlen(prefix));
}

static void candidate_print(FILE *out, const char *prefix, const char *value, const char *help)
{
    fputs(prefix, out);
    fputs(value, out);
    if ((NULL != help) && ('\0' != help[0]))
    {
        fputc('\t', out);
        for (const char *p = help; '\0' != *p; ++p)
        {
            fputc((('\t' == *p) || ('\n' == *p) || ('\r' == *p)) ? ' ' : *p, out);
        }
    }
    fputc('\n', out);
}

static void choices_print(FILE *out, const cpl_hint_t *hint, const char *prefix, const char *typed)
{
    if ((NULL == hint) || (CPL_VALUE_CHOICE != hint->value) || (NULL == hint->choices))
    {
        return;
    }
    for (const cpl_choice_t *choice = hint->choices; NULL != choice->value; ++choice)
    {
        if (text_starts(choice->value, typed))
        {
            candidate_print(out, prefix, choice->value, choice->help);
        }
    }
}

/* The value of an option or a positional; prefix is what precedes it in the word. */
static int value_complete(FILE *out, const cpl_hint_t *hint, const char *prefix, const char *typed)
{
    if (NULL == hint)
    {
        return CPL_NO_FILES;
    }
    switch (hint->value)
    {
        case CPL_VALUE_CHOICE:
            choices_print(out, hint, prefix, typed);
            return CPL_NO_FILES;
        case CPL_VALUE_FILE:
            /* The patterns are separated by blanks: "*.cs16 *.cs8". */
            for (const char *p = hint->pattern; (NULL != p) && ('\0' != *p);)
            {
                const size_t len = strcspn(p, " \t");
                if (0 < len)
                {
                    fprintf(out, "%.*s\n", (int)len, p);
                }
                p += len + strspn(p + len, " \t");
            }
            return CPL_FILES;
        case CPL_VALUE_DIR:
            return CPL_DIRS;
        case CPL_VALUE_HOST:
            return CPL_HOSTS;
        default:
            return CPL_NO_FILES;
    }
}

/* Take one word before the cursor; return the option whose value the next word is. */
static size_t state_take(cpl_state_t *state, const cpl_program_t *program, const char *word)
{
    if (state->unknown)
    {
        return CPL_NONE;
    }
    if (!state->options_end && ('-' == word[0]) && ('\0' != word[1]))
    {
        if (0 == strcmp(word, "--"))
        {
            state->options_end = 1;
            return CPL_NONE;
        }
        if ('-' == word[1])
        {
            const char *name = word + 2;
            const char *equal = strchr(name, '=');
            const size_t len = (NULL != equal) ? (size_t)(equal - name) : strlen(name);
            const size_t index = option_find_long(state, name, len);
            if (CPL_NONE == index)
            {
                return CPL_NONE;
            }
            state->given[index] = 1;
            if ((NULL == equal) && (CPL_ARG_REQUIRED == option_long_has_arg(state, index)))
            {
                return index;
            }
            return CPL_NONE;
        }
        for (const char *p = word + 1; '\0' != *p; ++p)
        {
            const size_t index = option_find_short(state, *p);
            if (CPL_NONE == index)
            {
                return CPL_NONE;
            }
            state->given[index] = 1;
            const cpl_has_arg_t has_arg = option_short_has_arg(state, index);
            if (CPL_ARG_NO != has_arg)
            {
                return ((CPL_ARG_REQUIRED == has_arg) && ('\0' == p[1])) ? index : CPL_NONE;
            }
        }
        return CPL_NONE;
    }
    if (state->at_global)
    {
        const cpl_command_t *cmd = command_find(program, word);
        if (NULL == cmd)
        {
            state->unknown = 1;
            return CPL_NONE;
        }
        state_enter(state, cmd, 0);
        return CPL_NONE;
    }
    ++state->posargs_n;
    return CPL_NONE;
}

static void options_print(FILE *out, const cpl_state_t *state, const char *typed, int with_short)
{
    for (size_t i = 0; i <= state->args_n; ++i)
    {
        if (option_used(state, i))
        {
            continue;
        }
        const char letter = option_short(state, i);
        if (with_short && ('\0' != letter))
        {
            const char name[3] = {'-', letter, '\0'};
            candidate_print(out, "", name, option_help(state, i));
        }
        const char *name = option_long(state, i);
        if ((NULL != name) && text_starts(name, typed))
        {
            candidate_print(out, "--", name, option_help(state, i));
        }
    }
}

static int long_complete(FILE *out, const cpl_state_t *state, const char *word)
{
    const char *name = word + 2;
    const char *equal = strchr(name, '=');

    if (NULL == equal)
    {
        options_print(out, state, name, 0);
        return CPL_NO_FILES;
    }
    const size_t index = option_find_long(state, name, (size_t)(equal - name));
    if ((CPL_NONE == index) || (CPL_ARG_NO == option_long_has_arg(state, index)))
    {
        return CPL_NO_FILES;
    }

    /* The prefix "--name=" as typed, abbreviation included. */
    const size_t prefix_len = (size_t)(equal - word) + 1;
    char *prefix = malloc(prefix_len + 1);
    if (NULL == prefix)
    {
        return CPL_NO_FILES;
    }
    memcpy(prefix, word, prefix_len);
    prefix[prefix_len] = '\0';
    const int directive = value_complete(out, option_hint(state, index), prefix, equal + 1);
    free(prefix);
    return directive;
}

/* A word of short options: "-v", "-vH", "-H192.168", "-l2". */
static int short_complete(FILE *out, cpl_state_t *state, const char *word)
{
    size_t last = CPL_NONE;

    for (const char *p = word + 1; '\0' != *p; ++p)
    {
        const size_t index = option_find_short(state, *p);
        if (CPL_NONE == index)
        {
            return CPL_NO_FILES;
        }
        const cpl_has_arg_t has_arg = option_short_has_arg(state, index);
        if (CPL_ARG_NO == has_arg)
        {
            state->given[index] = 1;
            last = index;
            continue;
        }

        /* The rest of the word is the value; only choices can be completed attached. */
        const size_t prefix_len = (size_t)(p - word) + 1;
        char *prefix = malloc(prefix_len + 1);
        if (NULL == prefix)
        {
            return CPL_NO_FILES;
        }
        memcpy(prefix, word, prefix_len);
        prefix[prefix_len] = '\0';
        if ('\0' == p[1])
        {
            candidate_print(out, "", word, option_help(state, index));
        }
        if (('\0' != p[1]) || (CPL_ARG_OPTIONAL == has_arg))
        {
            choices_print(out, option_hint(state, index), prefix, p + 1);
        }
        free(prefix);
        return CPL_NO_FILES;
    }

    /* Only flags so far: the word itself, or one more option attached. */
    candidate_print(out, "", word, option_help(state, last));
    for (size_t i = 0; i <= state->args_n; ++i)
    {
        const char letter[2] = {option_short(state, i), '\0'};
        if (('\0' != letter[0]) && !option_used(state, i))
        {
            candidate_print(out, word, letter, option_help(state, i));
        }
    }
    return CPL_NO_FILES;
}

static int word_complete(FILE *out, cpl_state_t *state, const cpl_program_t *program,
                         const char *word)
{
    if (state->unknown)
    {
        return CPL_NO_FILES;
    }
    if (!state->options_end && ('-' == word[0]))
    {
        if ('-' == word[1])
        {
            return long_complete(out, state, word);
        }
        if ('\0' == word[1])
        {
            options_print(out, state, "", 1);
            return CPL_NO_FILES;
        }
        return short_complete(out, state, word);
    }
    if (state->at_global)
    {
        for (const cpl_command_t *cmd = program->commands; NULL != cmd->name; ++cmd)
        {
            if (!cmd->hidden && text_starts(cmd->name, word))
            {
                candidate_print(out, "", cmd->name, cmd->help);
            }
        }
        return CPL_NO_FILES;
    }
    const char *name = posarg_name(state->cmd, state->posargs_n);
    if (NULL == name)
    {
        return CPL_NO_FILES;
    }
    return value_complete(out, hint_find(state->cmd, name), "", word);
}

static size_t program_args_max(const cpl_program_t *program)
{
    size_t max = (NULL == program->global) ? 0 : args_count(program->global->args);

    if (command_has_commands(program))
    {
        for (const cpl_command_t *cmd = program->commands; NULL != cmd->name; ++cmd)
        {
            const size_t n = args_count(cmd->args);
            max = (n > max) ? n : max;
        }
    }
    return max;
}

int cpl_complete(const cpl_program_t *program, int words_n, const char *const words[], FILE *out)
{
    if ((NULL == program) || (NULL == words) || (NULL == out) || (2 > words_n))
    {
        return -1;
    }
    for (int i = 0; i < words_n; ++i)
    {
        if (NULL == words[i])
        {
            return -1;
        }
    }

    cpl_state_t state = {0};
    state.given = calloc(program_args_max(program) + 1, 1);
    if (NULL == state.given)
    {
        return -1;
    }
    state_enter(&state, program->global, command_has_commands(program));

    size_t pending = CPL_NONE;
    for (int i = 1; i < (words_n - 1); ++i)
    {
        if (CPL_NONE != pending)
        {
            pending = CPL_NONE; /* the value of the option before */
            continue;
        }
        pending = state_take(&state, program, words[i]);
    }

    const char *word = words[words_n - 1];
    int directive;
    if (CPL_NONE != pending)
    {
        directive = value_complete(out, option_hint(&state, pending), "", word);
    }
    else
    {
        directive = word_complete(out, &state, program, word);
    }
    fprintf(out, ":%d\n", directive);
    free(state.given);
    return ferror(out) ? -1 : 0;
}

static int char_is_ident(char c)
{
    return (('a' <= c) && ('z' >= c)) || (('A' <= c) && ('Z' >= c)) ||
           (('0' <= c) && ('9' >= c)) || ('_' == c);
}

/* The program name as an identifier, the way CMake's string(MAKE_C_IDENTIFIER) makes it. */
static void ident_write(const char *program, FILE *out)
{
    if (('0' <= program[0]) && ('9' >= program[0]))
    {
        fputc('_', out);
    }
    for (const char *p = program; '\0' != *p; ++p)
    {
        fputc(char_is_ident(*p) ? *p : '_', out);
    }
}

int cpl_script(const char *program, const char *shell, FILE *out)
{
    static const char PROGRAM_KEY[] = "@CPL_PROGRAM@";
    static const char IDENT_KEY[] = "@CPL_IDENT@";
    const cpl_script_t *script = cpl_scripts;

    if ((NULL == program) || (NULL == shell) || (NULL == out))
    {
        return -1;
    }
    while ((NULL != script->shell) && (0 != strcmp(script->shell, shell)))
    {
        ++script;
    }
    if (NULL == script->shell)
    {
        fprintf(stderr, "unknown shell '%s', known:", shell);
        for (const char *const *name = cpl_script_names; NULL != *name; ++name)
        {
            fprintf(stderr, " %s", *name);
        }
        fputc('\n', stderr);
        return -1;
    }

    for (const char *p = script->text; '\0' != *p;)
    {
        if (text_starts(p, PROGRAM_KEY))
        {
            fputs(program, out);
            p += sizeof(PROGRAM_KEY) - 1;
        }
        else if (text_starts(p, IDENT_KEY))
        {
            ident_write(program, out);
            p += sizeof(IDENT_KEY) - 1;
        }
        else
        {
            fputc(*p, out);
            ++p;
        }
    }
    return ferror(out) ? -1 : 0;
}

const char *const *cpl_shells(void)
{
    return cpl_script_names;
}
