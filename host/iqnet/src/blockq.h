/* SPDX-License-Identifier: BSD-2-Clause */
/*
 * Blocks of samples between two threads: the one that talks to the board and the one that reads
 * or writes the file. So a slow disk or pipe holds up neither the network nor the other side, as
 * long as there are free blocks. One producer, one consumer, blocks in a ring.
 */
#ifndef IQNET_BLOCKQ_H
#define IQNET_BLOCKQ_H

#include <stddef.h>
#include <stdint.h>

#include "platform.h"

#define BLOCKQ_PLANES_MAX 2

typedef struct
{
    void *planes[BLOCKQ_PLANES_MAX]; /* one buffer per channel */
    size_t samples;                  /* per channel */
} block_t;

typedef struct
{
    block_t *blocks;
    uint8_t *memory;
    size_t blocks_n;
    size_t head;  /* next block the producer fills */
    size_t tail;  /* next block the consumer takes */
    size_t count; /* filled blocks */
    int closed;   /* the producer has no more */
    int failed;   /* the consumer gave up */
    plat_mutex_t mutex;
    plat_cond_t changed;
} blockq_t;

/**
 * @param plane_bytes size of every plane
 * @return 0, or -1 without memory
 */
int blockq_init(blockq_t *q, size_t blocks_n, size_t planes_n, size_t plane_bytes);
void blockq_free(blockq_t *q);

/**
 * The next block to fill (producer).
 * @return NULL after the timeout or when the consumer has failed (see blockq_failed())
 */
block_t *blockq_get_free(blockq_t *q, int32_t timeout_ms);
/** Hands the block from blockq_get_free() to the consumer. */
void blockq_put_full(blockq_t *q);
/** No more blocks will come (producer). */
void blockq_close(blockq_t *q);

/**
 * The next filled block (consumer).
 * @return NULL after the timeout, or when the queue is closed and empty (see blockq_done())
 */
block_t *blockq_get_full(blockq_t *q, int32_t timeout_ms);
/** Gives the block from blockq_get_full() back to the producer. */
void blockq_put_free(blockq_t *q);
/** The consumer stops; the producer gets no more blocks. */
void blockq_fail(blockq_t *q);

int blockq_failed(blockq_t *q);
/** 1 if the producer has closed the queue */
int blockq_closed(blockq_t *q);
/** 1 if the queue is closed and the consumer has taken every block */
int blockq_done(blockq_t *q);
/** Filled blocks that wait for the consumer. */
size_t blockq_level(blockq_t *q);
/* samples per channel in the filled blocks */
uint64_t blockq_samples(blockq_t *q);

#endif /* IQNET_BLOCKQ_H */
