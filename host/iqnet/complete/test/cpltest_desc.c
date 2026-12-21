/* SPDX-License-Identifier: BSD-2-Clause */
#include <stddef.h>

#include "complete_test_shells.h"
#include "cpltest_desc.h"

static const arg_t GLOBAL_ARGS[] = {
    {{"verbose", no_argument, NULL, 0}, "More output", 0, "v", NULL},
    {{"host", required_argument, NULL, 0}, "Address of the server", 0, "H:", NULL},
    {{"color", optional_argument, NULL, 0}, "Colored output", 0, "c::", NULL},
    {{0}, NULL, 0, NULL, NULL},
};

static const cpl_choice_t COLOR_CHOICES[] = {
    {"always", "Always colored"},
    {"never", NULL},
    {"auto", "When the output is a terminal"},
    {NULL, NULL},
};

static const cpl_hint_t GLOBAL_HINTS[] = {
    {"verbose", CPL_VALUE_NONE, NULL, NULL, 1},
    {"host", CPL_VALUE_HOST, NULL, NULL, 0},
    {"color", CPL_VALUE_CHOICE, COLOR_CHOICES, NULL, 0},
    {NULL, CPL_VALUE_NONE, NULL, NULL, 0},
};

static const arg_t GET_ARGS[] = {
    {{"output", required_argument, NULL, 0}, "Output file", 0, "o:", NULL},
    {{"format", required_argument, NULL, 0}, "Output format", 0, "f:", NULL},
    {{"dir", required_argument, NULL, 0}, "Work directory", 0, NULL, NULL},
    {{0}, "Number of items", 0, "n:", NULL},
    {{"quiet", no_argument, NULL, 0}, "No output", 0, "q", NULL},
    {{"level", optional_argument, NULL, 0}, "Compression level", 0, "l::", NULL},
    {{"tag", required_argument, NULL, 0}, "Tag the result", 0, "t:", NULL},
    {{"server", required_argument, NULL, 0}, "Mirror server", 0, NULL, NULL},
    {{0}, NULL, 0, NULL, NULL},
};

static const cpl_choice_t FORMAT_CHOICES[] = {
    {"json", "JSON document"},
    {"csv", "Comma separated"},
    {"plain", NULL},
    {NULL, NULL},
};

static const cpl_choice_t COUNT_CHOICES[] = {
    {"1", NULL},
    {"10", NULL},
    {"100", NULL},
    {NULL, NULL},
};

static const cpl_choice_t LEVEL_CHOICES[] = {
    {"1", "Fast"},
    {"9", "Best"},
    {NULL, NULL},
};

static const cpl_choice_t KEY_CHOICES[] = {
    {"alpha", "First key"},
    {"beta", "Second key"},
    {"gamma:1", "Key with a colon"},
    {NULL, NULL},
};

static const cpl_hint_t GET_HINTS[] = {
    {"output", CPL_VALUE_FILE, NULL, "*.txt *.csv", 0},
    {"format", CPL_VALUE_CHOICE, FORMAT_CHOICES, NULL, 0},
    {"dir", CPL_VALUE_DIR, NULL, NULL, 0},
    {"n", CPL_VALUE_CHOICE, COUNT_CHOICES, NULL, 0},
    {"level", CPL_VALUE_CHOICE, LEVEL_CHOICES, NULL, 0},
    {"tag", CPL_VALUE_NONE, NULL, NULL, 1},
    {"server", CPL_VALUE_HOST, NULL, NULL, 0},
    {"key", CPL_VALUE_CHOICE, KEY_CHOICES, NULL, 0},
    {"dest", CPL_VALUE_FILE, NULL, NULL, 0},
    {NULL, CPL_VALUE_NONE, NULL, NULL, 0},
};

static const char *const GET_POSARGS[] = {"key", "dest", NULL};

static const arg_t PUT_ARGS[] = {
    {{"force", no_argument, NULL, 0}, "Overwrite", 0, "f", NULL},
    {{0}, NULL, 0, NULL, NULL},
};

static const cpl_hint_t PUT_HINTS[] = {
    {"file", CPL_VALUE_FILE, NULL, NULL, 0},
    {NULL, CPL_VALUE_NONE, NULL, NULL, 0},
};

static const char *const PUT_POSARGS[] = {"file", NULL};

static const arg_t NO_ARGS[] = {
    {{0}, NULL, 0, NULL, NULL},
};

static const cpl_choice_t SHELL_CHOICES[] = {
    COMPLETE_TEST_SHELL_CHOICES{NULL, NULL},
};

static const cpl_hint_t COMPLETION_HINTS[] = {
    {"shell", CPL_VALUE_CHOICE, SHELL_CHOICES, NULL, 0},
    {NULL, CPL_VALUE_NONE, NULL, NULL, 0},
};

static const char *const COMPLETION_POSARGS[] = {"shell", NULL};

static const cpl_command_t GLOBAL = {
    NULL, NULL, GLOBAL_ARGS, GLOBAL_HINTS, NULL, 0,
};

static const cpl_command_t COMMANDS[] = {
    {"get", "Fetch a value", GET_ARGS, GET_HINTS, GET_POSARGS, 0},
    {"put", "Store a file", PUT_ARGS, PUT_HINTS, PUT_POSARGS, 0},
    {"completion", "Print the completion script of a shell", NO_ARGS, COMPLETION_HINTS,
     COMPLETION_POSARGS, 0},
    {"__complete", NULL, NO_ARGS, NULL, NULL, 1},
    {NULL, NULL, NULL, NULL, NULL, 0},
};

const cpl_program_t cpltest_program = {
    "cpltest",
    &GLOBAL,
    COMMANDS,
};
