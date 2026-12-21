/* SPDX-License-Identifier: BSD-2-Clause */
#include <errno.h>
#include <fcntl.h>
#include <io.h>
#include <stdlib.h>
#include <string.h>

#include "platform.h"

static volatile LONG stop_requests;

static BOOL WINAPI on_console_event(DWORD event)
{
    switch (event)
    {
        case CTRL_C_EVENT:
        case CTRL_BREAK_EVENT:
        case CTRL_CLOSE_EVENT:
            if (0 != InterlockedExchange(&stop_requests, 1))
            {
                ExitProcess(130); /* the second Ctrl+C */
            }
            return TRUE;
        default:
            return FALSE;
    }
}

void plat_init(void)
{
    HANDLE err = GetStdHandle(STD_ERROR_HANDLE);
    DWORD mode = 0;

    _setmode(_fileno(stdin), _O_BINARY);
    _setmode(_fileno(stdout), _O_BINARY);
    SetConsoleOutputCP(CP_UTF8);
    /* the status line is redrawn with escape sequences */
    if (GetConsoleMode(err, &mode))
    {
        SetConsoleMode(err, mode | ENABLE_VIRTUAL_TERMINAL_PROCESSING);
    }
    SetConsoleCtrlHandler(on_console_event, TRUE);
}

int plat_stop_requested(void)
{
    return 0 != InterlockedCompareExchange(&stop_requests, 0, 0);
}

double plat_now(void)
{
    static LARGE_INTEGER frequency;
    LARGE_INTEGER now;

    if (0 == frequency.QuadPart)
    {
        QueryPerformanceFrequency(&frequency);
    }
    QueryPerformanceCounter(&now);
    return (double)now.QuadPart / (double)frequency.QuadPart;
}

void plat_sleep_ms(uint32_t ms)
{
    Sleep(ms);
}

static wchar_t *utf8_to_wide(const char *text)
{
    const int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, -1, NULL, 0);
    wchar_t *wide = NULL;

    if (0 >= n)
    {
        return NULL;
    }
    wide = malloc((size_t)n * sizeof(wchar_t));
    if (NULL == wide)
    {
        return NULL;
    }
    MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, -1, wide, n);
    return wide;
}

FILE *plat_fopen(const char *path, const char *mode)
{
    wchar_t *wide_path = utf8_to_wide(path);
    wchar_t *wide_mode = utf8_to_wide(mode);
    FILE *f = NULL;

    if ((NULL == wide_path) || (NULL == wide_mode))
    {
        /* not UTF-8: the code page of the system, as the C runtime does it */
        f = fopen(path, mode);
    }
    else
    {
        f = _wfopen(wide_path, wide_mode);
    }
    free(wide_path);
    free(wide_mode);
    return f;
}

int plat_isatty(FILE *stream)
{
    return 0 != _isatty(_fileno(stream));
}

int plat_fseek(FILE *stream, int64_t offset, int whence)
{
    return _fseeki64(stream, offset, whence);
}

int plat_write_closed(int error)
{
    /* the C runtime reports a closed pipe as EPIPE or, while it is being closed, EINVAL */
    return (EPIPE == error) || (EINVAL == error);
}

int plat_remove(const char *path)
{
    wchar_t *wide = utf8_to_wide(path);
    int r = 0;

    r = NULL == wide ? remove(path) : _wremove(wide);
    free(wide);
    return r;
}

int plat_is_file(const char *path)
{
    wchar_t *wide = utf8_to_wide(path);
    const DWORD attributes = NULL == wide ? GetFileAttributesA(path) : GetFileAttributesW(wide);

    free(wide);
    if (INVALID_FILE_ATTRIBUTES == attributes)
    {
        return -1;
    }
    return 0 == (attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_DEVICE)) ? 1 : 0;
}

int64_t plat_read(FILE *stream, void *buffer, size_t size, int32_t timeout_ms)
{
    const HANDLE h = (HANDLE)_get_osfhandle(_fileno(stream));
    const DWORD want = (1u << 30) < size ? (1u << 30) : (DWORD)size;
    DWORD got = 0;

    /*
     * An anonymous pipe cannot be read with a timeout, and polling it would slow down a writer
     * with a small pipe buffer: the read blocks until plat_thread_wake_io() cancels it.
     */
    (void)timeout_ms;
    if (INVALID_HANDLE_VALUE == h)
    {
        errno = EBADF;
        return -1;
    }
    if (!ReadFile(h, buffer, want, &got, NULL))
    {
        const DWORD error = GetLastError();

        if ((ERROR_BROKEN_PIPE == error) || (ERROR_HANDLE_EOF == error))
        {
            return 0;
        }
        if (ERROR_OPERATION_ABORTED == error)
        {
            return PLAT_READ_TIMEOUT; /* plat_thread_wake_io(); a pipe has lost nothing */
        }
        errno = EIO;
        return -1;
    }
    return (int64_t)got;
}

int plat_mutex_init(plat_mutex_t *mutex)
{
    InitializeSRWLock(mutex);
    return 0;
}

void plat_mutex_destroy(plat_mutex_t *mutex)
{
    (void)mutex;
}

void plat_mutex_lock(plat_mutex_t *mutex)
{
    AcquireSRWLockExclusive(mutex);
}

void plat_mutex_unlock(plat_mutex_t *mutex)
{
    ReleaseSRWLockExclusive(mutex);
}

int plat_cond_init(plat_cond_t *cond)
{
    InitializeConditionVariable(cond);
    return 0;
}

void plat_cond_destroy(plat_cond_t *cond)
{
    (void)cond;
}

void plat_cond_broadcast(plat_cond_t *cond)
{
    WakeAllConditionVariable(cond);
}

int plat_cond_wait(plat_cond_t *cond, plat_mutex_t *mutex, int32_t timeout_ms)
{
    const DWORD ms = 0 > timeout_ms ? INFINITE : (DWORD)timeout_ms;

    if (SleepConditionVariableSRW(cond, mutex, ms, 0))
    {
        return 0;
    }
    return ERROR_TIMEOUT == GetLastError() ? 1 : 0;
}

typedef struct
{
    plat_thread_fn fn;
    void *arg;
} trampoline_t;

static DWORD WINAPI thread_main(LPVOID arg)
{
    const trampoline_t t = *(const trampoline_t *)arg;

    free(arg);
    t.fn(t.arg);
    return 0;
}

int plat_thread_start(plat_thread_t *thread, plat_thread_fn fn, void *arg)
{
    trampoline_t *t = malloc(sizeof(*t));

    if (NULL == t)
    {
        return -1;
    }
    t->fn = fn;
    t->arg = arg;
    *thread = CreateThread(NULL, 0, thread_main, t, 0, NULL);
    if (NULL == *thread)
    {
        free(t);
        return -1;
    }
    return 0;
}

void plat_thread_join(plat_thread_t thread)
{
    WaitForSingleObject(thread, INFINITE);
    CloseHandle(thread);
}

void plat_thread_wake_io(plat_thread_t thread)
{
    CancelSynchronousIo(thread);
}

int plat_thread_join_io(plat_thread_t thread)
{
    /* a blocking ReadFile() of a pipe ends only when it is cancelled */
    for (int i = 0; i < 40; ++i)
    {
        if (WAIT_OBJECT_0 == WaitForSingleObject(thread, 50))
        {
            CloseHandle(thread);
            return 0;
        }
        CancelSynchronousIo(thread);
    }
    return -1;
}
