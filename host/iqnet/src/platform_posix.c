/* SPDX-License-Identifier: BSD-2-Clause */
#define _POSIX_C_SOURCE 200809L
#define _FILE_OFFSET_BITS 64

#include <errno.h>
#include <poll.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#include "platform.h"

static volatile sig_atomic_t stop_requests;

static void on_signal(int signal_number)
{
    (void)signal_number;
    if (0 != stop_requests)
    {
        _exit(130); /* the second Ctrl+C: the board stops the stream when the connection closes */
    }
    stop_requests = 1;
}

void plat_init(void)
{
    struct sigaction action = {0};

    action.sa_handler = on_signal;
    sigemptyset(&action.sa_mask);
    sigaction(SIGINT, &action, NULL);
    sigaction(SIGTERM, &action, NULL);
    /* EPIPE instead: the reader of stdout may go away at any time, e.g. "| head -c 1M" */
    signal(SIGPIPE, SIG_IGN);
}

int plat_stop_requested(void)
{
    return 0 != stop_requests;
}

double plat_now(void)
{
    struct timespec ts = {0};

    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

void plat_sleep_ms(uint32_t ms)
{
    struct timespec ts = {.tv_sec = (time_t)(ms / 1000u),
                          .tv_nsec = (long)(ms % 1000u) * 1000000L};

    while ((0 != nanosleep(&ts, &ts)) && (EINTR == errno) && (0 == stop_requests))
    {
        ;
    }
}

FILE *plat_fopen(const char *path, const char *mode)
{
    return fopen(path, mode);
}

int plat_isatty(FILE *stream)
{
    return isatty(fileno(stream));
}

int plat_fseek(FILE *stream, int64_t offset, int whence)
{
    return fseeko(stream, (off_t)offset, whence);
}

int plat_write_closed(int error)
{
    return EPIPE == error;
}

int plat_remove(const char *path)
{
    return remove(path);
}

int plat_is_file(const char *path)
{
    struct stat st;

    if (0 != stat(path, &st))
    {
        return -1;
    }
    return S_ISREG(st.st_mode) ? 1 : 0;
}

int64_t plat_read(FILE *stream, void *buffer, size_t size, int32_t timeout_ms)
{
    struct pollfd p = {.fd = fileno(stream), .events = POLLIN};
    const int r = poll(&p, 1, timeout_ms);
    ssize_t n = 0;

    if (0 == r)
    {
        return PLAT_READ_TIMEOUT;
    }
    if (0 > r)
    {
        return EINTR == errno ? PLAT_READ_TIMEOUT : -1;
    }
    n = read(p.fd, buffer, size);
    if (0 > n)
    {
        return ((EINTR == errno) || (EAGAIN == errno)) ? PLAT_READ_TIMEOUT : -1;
    }
    return (int64_t)n;
}

int plat_mutex_init(plat_mutex_t *mutex)
{
    return 0 == pthread_mutex_init(mutex, NULL) ? 0 : -1;
}

void plat_mutex_destroy(plat_mutex_t *mutex)
{
    pthread_mutex_destroy(mutex);
}

void plat_mutex_lock(plat_mutex_t *mutex)
{
    pthread_mutex_lock(mutex);
}

void plat_mutex_unlock(plat_mutex_t *mutex)
{
    pthread_mutex_unlock(mutex);
}

int plat_cond_init(plat_cond_t *cond)
{
    pthread_condattr_t attr;
    int r = 0;

    if (0 != pthread_condattr_init(&attr))
    {
        return -1;
    }
    pthread_condattr_setclock(&attr, CLOCK_MONOTONIC);
    r = pthread_cond_init(cond, &attr);
    pthread_condattr_destroy(&attr);
    return 0 == r ? 0 : -1;
}

void plat_cond_destroy(plat_cond_t *cond)
{
    pthread_cond_destroy(cond);
}

void plat_cond_broadcast(plat_cond_t *cond)
{
    pthread_cond_broadcast(cond);
}

int plat_cond_wait(plat_cond_t *cond, plat_mutex_t *mutex, int32_t timeout_ms)
{
    struct timespec until = {0};

    if (0 > timeout_ms)
    {
        pthread_cond_wait(cond, mutex);
        return 0;
    }
    clock_gettime(CLOCK_MONOTONIC, &until);
    until.tv_sec += (time_t)(timeout_ms / 1000);
    until.tv_nsec += (long)(timeout_ms % 1000) * 1000000L;
    if (1000000000L <= until.tv_nsec)
    {
        until.tv_sec += 1;
        until.tv_nsec -= 1000000000L;
    }
    return ETIMEDOUT == pthread_cond_timedwait(cond, mutex, &until) ? 1 : 0;
}

typedef struct
{
    plat_thread_fn fn;
    void *arg;
} trampoline_t;

static void *thread_main(void *arg)
{
    const trampoline_t t = *(const trampoline_t *)arg;

    free(arg);
    t.fn(t.arg);
    return NULL;
}

int plat_thread_start(plat_thread_t *thread, plat_thread_fn fn, void *arg)
{
    trampoline_t *t = malloc(sizeof(*t));
    sigset_t all;
    sigset_t old;
    int r = 0;

    if (NULL == t)
    {
        return -1;
    }
    t->fn = fn;
    t->arg = arg;
    /* signals go to the main thread, which looks at the stop request */
    sigfillset(&all);
    pthread_sigmask(SIG_SETMASK, &all, &old);
    r = pthread_create(thread, NULL, thread_main, t);
    pthread_sigmask(SIG_SETMASK, &old, NULL);
    if (0 != r)
    {
        free(t);
        return -1;
    }
    return 0;
}

void plat_thread_join(plat_thread_t thread)
{
    pthread_join(thread, NULL);
}

void plat_thread_wake_io(plat_thread_t thread)
{
    (void)thread; /* the timeout of plat_read() is short enough */
}

int plat_thread_join_io(plat_thread_t thread)
{
    pthread_join(thread, NULL); /* plat_read() returns after its timeout */
    return 0;
}
