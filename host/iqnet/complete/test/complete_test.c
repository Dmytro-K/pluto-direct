/* SPDX-License-Identifier: BSD-2-Clause */
/* Protocol output of cpl_complete() and the scripts of cpl_script(), for made-up programs. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "complete.h"
#include "complete_test_shells.h"
#include "cpltest_desc.h"

#define WORDS_MAX 16

typedef struct
{
    const char *words[WORDS_MAX]; /* NULL terminated; the last one is completed */
    const char *expected;
} case_t;

static const char GLOBAL_DASH[] = "-v\tMore output\n"
                                  "--verbose\tMore output\n"
                                  "-H\tAddress of the server\n"
                                  "--host\tAddress of the server\n"
                                  "-c\tColored output\n"
                                  "--color\tColored output\n"
                                  "-h\tPrint this help\n"
                                  "--help\tPrint this help\n"
                                  ":16\n";

static const char COMMANDS[] = "get\tFetch a value\n"
                               "put\tStore a file\n"
                               "completion\tPrint the completion script of a shell\n"
                               ":16\n";

static const char KEYS[] = "alpha\tFirst key\n"
                           "beta\tSecond key\n"
                           "gamma:1\tKey with a colon\n"
                           ":16\n";

static const case_t CASES[] = {
    /* commands */
    {{"cpltest", ""}, COMMANDS},
    {{"cpltest", "g"}, "get\tFetch a value\n:16\n"},
    {{"cpltest", "__"}, ":16\n"},
    {{"cpltest", "x"}, ":16\n"},
    {{"cpltest", "nope", ""}, ":16\n"},
    {{"cpltest", "nope", "-"}, ":16\n"},
    {{"cpltest", "-H", "get", ""}, COMMANDS},
    {{"cpltest", "-v", "--host", "h", "get", ""}, KEYS},

    /* global options */
    {{"cpltest", "-"}, GLOBAL_DASH},
    {{"cpltest", "--"},
     "--verbose\tMore output\n--host\tAddress of the server\n--color\tColored output\n"
     "--help\tPrint this help\n:16\n"},
    {{"cpltest", "--h"}, "--host\tAddress of the server\n--help\tPrint this help\n:16\n"},
    {{"cpltest", "--host", ""}, ":8\n"},
    {{"cpltest", "--host="}, ":8\n"},
    {{"cpltest", "--ho=loc"}, ":8\n"},
    {{"cpltest", "-H", ""}, ":8\n"},
    {{"cpltest", "-H192"}, ":16\n"},
    {{"cpltest", "-v", "-"}, GLOBAL_DASH},
    {{"cpltest", "--host", "x", "--"},
     "--verbose\tMore output\n--color\tColored output\n--help\tPrint this help\n:16\n"},
    {{"cpltest", "-Hx", "-"},
     "-v\tMore output\n--verbose\tMore output\n-c\tColored output\n--color\tColored output\n"
     "-h\tPrint this help\n--help\tPrint this help\n:16\n"},
    {{"cpltest", "--color="},
     "--color=always\tAlways colored\n--color=never\n"
     "--color=auto\tWhen the output is a terminal\n:16\n"},
    {{"cpltest", "--col=a"},
     "--col=always\tAlways colored\n--col=auto\tWhen the output is a terminal\n:16\n"},
    {{"cpltest", "-c"},
     "-c\tColored output\n-calways\tAlways colored\n-cnever\n"
     "-cauto\tWhen the output is a terminal\n:16\n"},
    {{"cpltest", "-ca"}, "-calways\tAlways colored\n-cauto\tWhen the output is a terminal\n:16\n"},
    {{"cpltest", "--color", ""}, COMMANDS},
    {{"cpltest", "-cnever", ""}, COMMANDS},
    {{"cpltest", "-v"},
     "-v\tMore output\n-vv\tMore output\n-vH\tAddress of the server\n-vc\tColored output\n"
     "-vh\tPrint this help\n:16\n"},
    {{"cpltest", "-vH"}, "-vH\tAddress of the server\n:16\n"},
    {{"cpltest", "-vH", ""}, ":8\n"},
    {{"cpltest", "-vHx", ""}, COMMANDS},
    {{"cpltest", "-x"}, ":16\n"},
    {{"cpltest", "-vx"}, ":16\n"},
    {{"cpltest", "--bogus", ""}, COMMANDS},
    {{"cpltest", "--", "get", "-q", "-"},
     "-o\tOutput file\n--output\tOutput file\n-f\tOutput format\n--format\tOutput format\n"
     "--dir\tWork directory\n-n\tNumber of items\n-l\tCompression level\n"
     "--level\tCompression level\n-t\tTag the result\n--tag\tTag the result\n"
     "--server\tMirror server\n-h\tPrint this help\n--help\tPrint this help\n:16\n"},

    /* options of a command */
    {{"cpltest", "get", "-"},
     "-o\tOutput file\n--output\tOutput file\n-f\tOutput format\n--format\tOutput format\n"
     "--dir\tWork directory\n-n\tNumber of items\n-q\tNo output\n--quiet\tNo output\n"
     "-l\tCompression level\n--level\tCompression level\n-t\tTag the result\n"
     "--tag\tTag the result\n--server\tMirror server\n-h\tPrint this help\n"
     "--help\tPrint this help\n:16\n"},
    {{"cpltest", "get", "--output", ""}, "*.txt\n*.csv\n:2\n"},
    {{"cpltest", "get", "--output=x"}, "*.txt\n*.csv\n:2\n"},
    {{"cpltest", "get", "-o", "-q"}, "*.txt\n*.csv\n:2\n"},
    {{"cpltest", "get", "-qo", ""}, "*.txt\n*.csv\n:2\n"},
    {{"cpltest", "get", "-ox"}, ":16\n"},
    {{"cpltest", "get", "--dir", ""}, ":4\n"},
    {{"cpltest", "get", "--dir=/t"}, ":4\n"},
    {{"cpltest", "get", "--server="}, ":8\n"},
    {{"cpltest", "get", "-n", ""}, "1\n10\n100\n:16\n"},
    {{"cpltest", "get", "-n", "10"}, "10\n100\n:16\n"},
    {{"cpltest", "get", "-n1"}, "-n1\n-n10\n-n100\n:16\n"},
    {{"cpltest", "get", "-qn"}, "-qn\tNumber of items\n:16\n"},
    {{"cpltest", "get", "-qn", ""}, "1\n10\n100\n:16\n"},
    {{"cpltest", "get", "-q", "--q"}, ":16\n"},
    {{"cpltest", "get", "-t", "a", "--t"}, "--tag\tTag the result\n:16\n"},
    {{"cpltest", "get", "--tag=a", "-t"}, "-t\tTag the result\n:16\n"},
    {{"cpltest", "get", "--format", "json", "--f"}, ":16\n"},
    {{"cpltest", "get", "-fjson", "--fo"}, ":16\n"},
    {{"cpltest", "get", "--fo=c"}, "--fo=csv\tComma separated\n:16\n"},
    {{"cpltest", "get", "--format="},
     "--format=json\tJSON document\n--format=csv\tComma separated\n--format=plain\n:16\n"},
    {{"cpltest", "get", "--s"}, "--server\tMirror server\n:16\n"},
    {{"cpltest", "get", "--quiet="}, ":16\n"},
    {{"cpltest", "get", "--zzz=1"}, ":16\n"},
    {{"cpltest", "get", "--=x"}, ":16\n"},
    {{"cpltest", "get", "--=x", ""}, KEYS},
    {{"cpltest", "get", "-h", "--he"}, ":16\n"},
    {{"cpltest", "get", "-l"}, "-l\tCompression level\n-l1\tFast\n-l9\tBest\n:16\n"},
    {{"cpltest", "get", "-l9", ""}, KEYS},
    {{"cpltest", "get", "--level", ""}, KEYS},
    {{"cpltest", "get", "--level="}, "--level=1\tFast\n--level=9\tBest\n:16\n"},
    {{"cpltest", "get", "--lev=9"}, "--lev=9\tBest\n:16\n"},
    {{"cpltest", "get", "--bogus", ""}, KEYS},

    /* positionals */
    {{"cpltest", "get", ""}, KEYS},
    {{"cpltest", "get", "g"}, "gamma:1\tKey with a colon\n:16\n"},
    {{"cpltest", "get", "gamma:"}, "gamma:1\tKey with a colon\n:16\n"},
    {{"cpltest", "get", "alpha", ""}, ":2\n"},
    {{"cpltest", "get", "-q", "alpha", "-o", "f", ""}, ":2\n"},
    {{"cpltest", "get", "alpha", "x", ""}, ":16\n"},
    {{"cpltest", "get", "--", "-"}, ":16\n"},
    {{"cpltest", "get", "--", "--"}, ":16\n"},
    {{"cpltest", "get", "--", "alpha", ""}, ":2\n"},
    {{"cpltest", "get", "--", "alpha", "-x"}, ":2\n"},
    {{"cpltest", "put", ""}, ":2\n"},
    {{"cpltest", "put", "-", ""}, ":16\n"},
    {{"cpltest", "put", "-"},
     "-f\tOverwrite\n--force\tOverwrite\n-h\tPrint this help\n--help\tPrint this help\n:16\n"},
    {{"cpltest", "completion", ""}, COMPLETE_TEST_SHELLS ":16\n"},
    {{"cpltest", "completion", "z"}, "zsh\n:16\n"},
    {{"cpltest", "completion", "-"}, "-h\tPrint this help\n--help\tPrint this help\n:16\n"},
};

/* A program without commands and one without global options. */
static const arg_t SIMPLE_ARGS[] = {
    {{"extra", no_argument, NULL, 0}, "Two\tparts\nof help", 0, "x", NULL},
    {{0}, NULL, 0, NULL, NULL},
};

static const cpl_hint_t SIMPLE_HINTS[] = {
    {"source", CPL_VALUE_FILE, NULL, " *.c\t*.h ", 0},
    {NULL, CPL_VALUE_NONE, NULL, NULL, 0},
};

static const char *const SIMPLE_POSARGS[] = {"source", NULL};

static const cpl_command_t SIMPLE_GLOBAL = {
    NULL, NULL, SIMPLE_ARGS, SIMPLE_HINTS, SIMPLE_POSARGS, 0,
};

static const cpl_command_t NO_COMMANDS[] = {
    {NULL, NULL, NULL, NULL, NULL, 0},
};

static const cpl_program_t SIMPLE = {"simple", &SIMPLE_GLOBAL, NO_COMMANDS};

static const cpl_command_t BARE_COMMANDS[] = {
    {"run", NULL, NULL, NULL, NULL, 0},
    {NULL, NULL, NULL, NULL, NULL, 0},
};

static const cpl_program_t BARE = {"bare", NULL, BARE_COMMANDS};

static char *output_take(FILE *f)
{
    const long size = ftell(f);
    if (0 > size)
    {
        return NULL;
    }
    char *text = calloc((size_t)size + 1, 1);
    if (NULL == text)
    {
        return NULL;
    }
    rewind(f);
    if ((size_t)size != fread(text, 1, (size_t)size, f))
    {
        free(text);
        return NULL;
    }
    return text;
}

static int program_check(const cpl_program_t *program, const char *const *words,
                         const char *expected)
{
    int words_n = 0;
    while (NULL != words[words_n])
    {
        ++words_n;
    }

    FILE *f = tmpfile();
    if (NULL == f)
    {
        perror("tmpfile");
        return 1;
    }
    const int result = cpl_complete(program, words_n, words, f);
    char *text = output_take(f);
    fclose(f);

    int failed = (0 != result) || (NULL == text) || (0 != strcmp(text, expected));
    if (failed)
    {
        fprintf(stderr, "FAIL:");
        for (int i = 0; i < words_n; ++i)
        {
            fprintf(stderr, " '%s'", words[i]);
        }
        fprintf(stderr, "\n--- expected\n%s--- got (%d)\n%s---\n", expected, result,
                (NULL != text) ? text : "(none)");
    }
    free(text);
    return failed;
}

static char *script_take(const char *program, const char *shell, int *result)
{
    FILE *f = tmpfile();
    if (NULL == f)
    {
        perror("tmpfile");
        return NULL;
    }
    *result = cpl_script(program, shell, f);
    char *text = output_take(f);
    fclose(f);
    return text;
}

static int script_check(void)
{
    int failed = 0;
    int result = 0;

    /* the shells of COMPLETE_SHELLS, in its order */
    const char *const *shells = cpl_shells();
    const char *expected = COMPLETE_TEST_SHELLS;
    size_t i = 0;
    for (; (NULL != shells[i]) && ('\0' != *expected); ++i)
    {
        size_t length = strlen(shells[i]);
        if ((0 != strncmp(expected, shells[i], length)) || ('\n' != expected[length]))
        {
            break;
        }
        expected += length + 1;
    }
    if ((NULL != shells[i]) || ('\0' != *expected))
    {
        fprintf(stderr, "FAIL: cpl_shells\n");
        ++failed;
    }

    for (i = 0; NULL != shells[i]; ++i)
    {
        char *text = script_take("my-prog.1", shells[i], &result);
        if ((0 != result) || (NULL == text) || (NULL != strstr(text, "@CPL_")) ||
            (NULL == strstr(text, "my-prog.1 __complete")))
        {
            fprintf(stderr, "FAIL: script of %s\n", shells[i]);
            ++failed;
        }
        free(text);
    }

    /* bash functions are named after the program as an identifier, as CMake makes it */
    char *text = script_take("my-prog.1", "bash", &result);
    if ((NULL == text) || (NULL == strstr(text, "complete -F __my_prog_1_complete my-prog.1\n")))
    {
        fprintf(stderr, "FAIL: bash function of my-prog.1\n");
        ++failed;
    }
    free(text);
    text = script_take("9tool", "bash", &result);
    if ((NULL == text) || (NULL == strstr(text, "complete -F ___9tool_complete 9tool\n")))
    {
        fprintf(stderr, "FAIL: bash function of a name that starts with a digit\n");
        ++failed;
    }
    free(text);

    text = script_take("x", "no-such-shell", &result);
    if (-1 != result)
    {
        fprintf(stderr, "FAIL: unknown shell accepted\n");
        ++failed;
    }
    free(text);
    return failed;
}

int main(void)
{
    int failed = 0;
    const size_t cases_n = sizeof(CASES) / sizeof(CASES[0]);

    for (size_t i = 0; i < cases_n; ++i)
    {
        failed += program_check(&cpltest_program, CASES[i].words, CASES[i].expected);
    }

    static const char *const SIMPLE_EMPTY[] = {"simple", "", NULL};
    static const char *const SIMPLE_DASH[] = {"simple", "-", NULL};
    static const char *const SIMPLE_SECOND[] = {"simple", "a.c", "", NULL};
    static const char *const BARE_DASH[] = {"bare", "-", NULL};
    static const char *const BARE_EMPTY[] = {"bare", "", NULL};
    static const char *const BARE_RUN[] = {"bare", "run", "-", NULL};
    failed += program_check(&SIMPLE, SIMPLE_EMPTY, "*.c\n*.h\n:2\n");
    failed += program_check(&SIMPLE, SIMPLE_DASH,
                            "-x\tTwo parts of help\n--extra\tTwo parts of help\n"
                            "-h\tPrint this help\n--help\tPrint this help\n:16\n");
    failed += program_check(&SIMPLE, SIMPLE_SECOND, ":16\n");
    failed += program_check(&BARE, BARE_DASH, ":16\n");
    failed += program_check(&BARE, BARE_EMPTY, "run\n:16\n");
    failed +=
        program_check(&BARE, BARE_RUN, "-h\tPrint this help\n--help\tPrint this help\n:16\n");

    /* malformed requests */
    static const char *const ONE[] = {"cpltest"};
    static const char *const HOLE[] = {"cpltest", NULL, ""};
    if ((-1 != cpl_complete(&cpltest_program, 1, ONE, stdout)) ||
        (-1 != cpl_complete(&cpltest_program, 3, HOLE, stdout)) ||
        (-1 != cpl_complete(NULL, 1, ONE, stdout)))
    {
        fprintf(stderr, "FAIL: malformed request accepted\n");
        ++failed;
    }

    failed += script_check();

    if (0 != failed)
    {
        fprintf(stderr, "%d failed\n", failed);
        return EXIT_FAILURE;
    }
    printf("all %zu completion cases passed\n", cases_n + 6);
    return EXIT_SUCCESS;
}
