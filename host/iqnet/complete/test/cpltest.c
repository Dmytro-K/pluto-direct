/* SPDX-License-Identifier: BSD-2-Clause */
/*
 * The made-up program "cpltest" for the shell tests: it only completes.
 *   cpltest __complete <shell> -- <words>
 *   cpltest completion <shell>
 * With CPLTEST_LOG set, the words of each __complete call are appended to that file, one line
 * per call, separated by '|'.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "cpltest_desc.h"

static void words_log(int words_n, char **words)
{
    const char *path = getenv("CPLTEST_LOG");
    if ((NULL == path) || ('\0' == path[0]))
    {
        return;
    }
    FILE *log = fopen(path, "a");
    if (NULL == log)
    {
        return;
    }
    for (int i = 0; i < words_n; ++i)
    {
        fprintf(log, "%s%s", (0 == i) ? "" : "|", words[i]);
    }
    fputc('\n', log);
    fclose(log);
}

int main(int argc, char **argv)
{
    if ((5 <= argc) && (0 == strcmp(argv[1], "__complete")) && (0 == strcmp(argv[3], "--")))
    {
        words_log(argc - 4, argv + 4);
        if (0 != cpl_complete(&cpltest_program, argc - 4, (const char *const *)(argv + 4), stdout))
        {
            fprintf(stderr, "cpltest: malformed completion request\n");
            return EXIT_FAILURE;
        }
        return EXIT_SUCCESS;
    }
    if ((3 == argc) && (0 == strcmp(argv[1], "completion")))
    {
        return (0 == cpl_script("cpltest", argv[2], stdout)) ? EXIT_SUCCESS : EXIT_FAILURE;
    }
    fprintf(stderr, "usage: cpltest __complete <shell> -- <words>\n"
                    "       cpltest completion <shell>\n");
    return EXIT_FAILURE;
}
