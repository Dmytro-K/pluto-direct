/* SPDX-License-Identifier: BSD-2-Clause */
#include <stdlib.h>
#include <string.h>

#include "blockq.h"

int blockq_init(blockq_t *q, size_t blocks_n, size_t planes_n, size_t plane_bytes)
{
    const blockq_t empty = {0};

    *q = empty;
    if ((0 == blocks_n) || (BLOCKQ_PLANES_MAX < planes_n))
    {
        return -1;
    }
    q->blocks = calloc(blocks_n, sizeof(block_t));
    q->memory = malloc(blocks_n * planes_n * plane_bytes);
    if ((NULL == q->blocks) || (NULL == q->memory) || (0 != plat_mutex_init(&q->mutex)))
    {
        free(q->blocks);
        free(q->memory);
        return -1;
    }
    if (0 != plat_cond_init(&q->changed))
    {
        plat_mutex_destroy(&q->mutex);
        free(q->blocks);
        free(q->memory);
        return -1;
    }
    q->blocks_n = blocks_n;
    for (size_t i = 0; i < blocks_n; ++i)
    {
        for (size_t p = 0; p < planes_n; ++p)
        {
            q->blocks[i].planes[p] = q->memory + (i * planes_n + p) * plane_bytes;
        }
    }
    return 0;
}

void blockq_free(blockq_t *q)
{
    if (NULL == q->blocks)
    {
        return;
    }
    plat_cond_destroy(&q->changed);
    plat_mutex_destroy(&q->mutex);
    free(q->blocks);
    free(q->memory);
    q->blocks = NULL;
    q->memory = NULL;
}

block_t *blockq_get_free(blockq_t *q, int32_t timeout_ms)
{
    block_t *b = NULL;

    plat_mutex_lock(&q->mutex);
    if ((q->blocks_n == q->count) && (0 == q->failed))
    {
        plat_cond_wait(&q->changed, &q->mutex, timeout_ms);
    }
    if ((q->blocks_n > q->count) && (0 == q->failed))
    {
        b = &q->blocks[q->head];
        b->samples = 0;
    }
    plat_mutex_unlock(&q->mutex);
    return b;
}

void blockq_put_full(blockq_t *q)
{
    plat_mutex_lock(&q->mutex);
    q->head = (q->head + 1) % q->blocks_n;
    ++q->count;
    plat_cond_broadcast(&q->changed);
    plat_mutex_unlock(&q->mutex);
}

void blockq_close(blockq_t *q)
{
    plat_mutex_lock(&q->mutex);
    q->closed = 1;
    plat_cond_broadcast(&q->changed);
    plat_mutex_unlock(&q->mutex);
}

block_t *blockq_get_full(blockq_t *q, int32_t timeout_ms)
{
    block_t *b = NULL;

    plat_mutex_lock(&q->mutex);
    while ((0 == q->count) && (0 == q->closed))
    {
        if (0 != plat_cond_wait(&q->changed, &q->mutex, timeout_ms))
        {
            break;
        }
    }
    if (0 != q->count)
    {
        b = &q->blocks[q->tail];
    }
    plat_mutex_unlock(&q->mutex);
    return b;
}

void blockq_put_free(blockq_t *q)
{
    plat_mutex_lock(&q->mutex);
    q->tail = (q->tail + 1) % q->blocks_n;
    --q->count;
    plat_cond_broadcast(&q->changed);
    plat_mutex_unlock(&q->mutex);
}

void blockq_fail(blockq_t *q)
{
    plat_mutex_lock(&q->mutex);
    q->failed = 1;
    plat_cond_broadcast(&q->changed);
    plat_mutex_unlock(&q->mutex);
}

int blockq_failed(blockq_t *q)
{
    int failed = 0;

    plat_mutex_lock(&q->mutex);
    failed = q->failed;
    plat_mutex_unlock(&q->mutex);
    return failed;
}

int blockq_closed(blockq_t *q)
{
    int closed = 0;

    plat_mutex_lock(&q->mutex);
    closed = q->closed;
    plat_mutex_unlock(&q->mutex);
    return closed;
}

int blockq_done(blockq_t *q)
{
    int done = 0;

    plat_mutex_lock(&q->mutex);
    done = (0 != q->closed) && (0 == q->count);
    plat_mutex_unlock(&q->mutex);
    return done;
}

size_t blockq_level(blockq_t *q)
{
    size_t level = 0;

    plat_mutex_lock(&q->mutex);
    level = q->count;
    plat_mutex_unlock(&q->mutex);
    return level;
}

uint64_t blockq_samples(blockq_t *q)
{
    uint64_t samples = 0;
    size_t i = 0;

    plat_mutex_lock(&q->mutex);
    for (i = 0; i < q->count; i++)
    {
        samples += q->blocks[(q->tail + i) % q->blocks_n].samples;
    }
    plat_mutex_unlock(&q->mutex);
    return samples;
}
