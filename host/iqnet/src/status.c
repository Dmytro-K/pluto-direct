/* SPDX-License-Identifier: BSD-2-Clause */
#include <stdio.h>

#include "num.h"
#include "platform.h"
#include "status.h"

status_t status_begin(int enabled)
{
    status_t s = {0};

    s.enabled = enabled;
    s.tty = plat_isatty(stderr);
    s.start = plat_now();
    s.last = s.start;
    return s;
}

int status_due(const status_t *s, double now)
{
    return (0 != s->enabled) && (1.0 <= now - s->last);
}

void status_print(status_t *s, double now, uint64_t samples, const char *text)
{
    char rate[32];
    const double dt = now - s->last;

    /* the count may go back once rx switches from received to written samples */
    num_format(rate, sizeof(rate),
               ((0.0 < dt) && (samples >= s->last_samples))
                   ? (double)(samples - s->last_samples) / dt
                   : 0.0,
               "SPS");
    fprintf(stderr, "%s%7.1f s  %12llu samples  %14s  %s%s", s->tty ? "\r" : "", now - s->start,
            (unsigned long long)samples, rate, text, s->tty ? "\033[K" : "\n");
    fflush(stderr);
    s->shown = s->tty;
    s->last = now;
    s->last_samples = samples;
}

void status_end(status_t *s)
{
    if (0 != s->shown)
    {
        fputc('\n', stderr);
        s->shown = 0;
    }
}

void IQNET_CALL status_log(int level, const char *text, void *user)
{
    (void)level;
    (void)user;
    /* rx and tx keep their status line on the terminal without a newline: clear it first, the
       next status line is drawn again below the message */
    fprintf(stderr, "%s%s\n", plat_isatty(stderr) ? "\r\033[K" : "", text);
    fflush(stderr);
}
