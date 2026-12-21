/* SPDX-License-Identifier: BSD-2-Clause */
/*
 * What differs between POSIX and Windows: Ctrl+C, binary standard streams, file names, time and
 * threads. Nothing else in the tool includes a system header of its own.
 */
#ifndef IQNET_PLATFORM_H
#define IQNET_PLATFORM_H

#include <stdint.h>
#include <stdio.h>

#if defined(_WIN32)
#include <windows.h>
#else
#include <pthread.h>
#endif

/**
 * Standard streams in binary mode, UTF-8 on the console, Ctrl+C and SIGTERM ask to stop.
 * A broken pipe is an error of the write, not a signal. A second Ctrl+C ends the program at once.
 */
void plat_init(void);

/** 1 after Ctrl+C or SIGTERM (Windows: also closing the console window). */
int plat_stop_requested(void);

/** Seconds of a monotonic clock. */
double plat_now(void);

void plat_sleep_ms(uint32_t ms);

/** fopen() with a UTF-8 file name; "-" is not special here. */
FILE *plat_fopen(const char *path, const char *mode);

/** 1 if the stream is a terminal. */
int plat_isatty(FILE *stream);

/** Seek in files above 2 GiB as well. */
int plat_fseek(FILE *stream, int64_t offset, int whence);

/** 1 if the error of the last failed write means that the reader has gone (broken pipe). */
int plat_write_closed(int error);

/** remove() with a UTF-8 file name. @return 0 or -1 */
int plat_remove(const char *path);

/** @return 1 for a regular file, 0 for anything else there (a pipe, a device), -1 for nothing */
int plat_is_file(const char *path);

#define PLAT_READ_TIMEOUT (-2)

/**
 * Read what the stream has, at most size bytes, past the buffer of the FILE: do not mix with
 * fread(). Waits at most timeout_ms for the first byte; on Windows a pipe waits until data comes
 * or plat_thread_wake_io() or plat_thread_join_io() cancel the read.
 * @return bytes (> 0), 0 at the end of the input, PLAT_READ_TIMEOUT, or -1 with errno set
 */
int64_t plat_read(FILE *stream, void *buffer, size_t size, int32_t timeout_ms);

#if defined(_WIN32)
typedef SRWLOCK plat_mutex_t;
typedef CONDITION_VARIABLE plat_cond_t;
typedef HANDLE plat_thread_t;
#else
typedef pthread_mutex_t plat_mutex_t;
typedef pthread_cond_t plat_cond_t;
typedef pthread_t plat_thread_t;
#endif

int plat_mutex_init(plat_mutex_t *mutex);
void plat_mutex_destroy(plat_mutex_t *mutex);
void plat_mutex_lock(plat_mutex_t *mutex);
void plat_mutex_unlock(plat_mutex_t *mutex);

int plat_cond_init(plat_cond_t *cond);
void plat_cond_destroy(plat_cond_t *cond);
void plat_cond_broadcast(plat_cond_t *cond);
/**
 * Wait with the mutex held.
 * @param timeout_ms negative = no limit
 * @return 0, or 1 at the timeout
 */
int plat_cond_wait(plat_cond_t *cond, plat_mutex_t *mutex, int32_t timeout_ms);

typedef void (*plat_thread_fn)(void *arg);

/** @return 0, or -1 if the thread could not be started */
int plat_thread_start(plat_thread_t *thread, plat_thread_fn fn, void *arg);
void plat_thread_join(plat_thread_t thread);

/** Ends a wait of the thread in plat_read() early, as at its timeout. */
void plat_thread_wake_io(plat_thread_t thread);

/**
 * Join a thread that may wait in plat_read(): on Windows its read is cancelled.
 * @return 0, or -1 if the thread did not end; it then ends with the program
 */
int plat_thread_join_io(plat_thread_t thread);

#endif /* IQNET_PLATFORM_H */
