/* SPDX-License-Identifier: BSD-2-Clause */
/* SigMF metadata (https://sigmf.org, version 1.x) for a capture of iqnet rx. */
#ifndef IQNET_SIGMF_H
#define IQNET_SIGMF_H

#include <stddef.h>
#include <stdint.h>
#include <time.h>

typedef struct
{
    const char *datatype; /* "ci16_le", "ci8", "cu8", "cf32_le" */
    double rate;          /* 0 = unknown */
    double freq;          /* 0 = unknown */
    uint32_t channels_n;
    struct timespec start; /* UTC */
    uint64_t samples;      /* per channel, in the file */
    uint64_t lost;         /* samples per channel the network or the board lost */
    uint64_t gaps;
    const char *description; /* settings in words; may be NULL */
} sigmf_meta_t;

/**
 * The name of the metadata file: FILE.sigmf-data gives FILE.sigmf-meta, any other name gets
 * ".sigmf-meta" appended.
 */
void sigmf_meta_path(const char *data_path, char *buffer, size_t size);

/** 1 if the name ends in .sigmf-data */
int sigmf_is_data(const char *path);

/**
 * Writes the metadata. A data file whose name does not end in .sigmf-data is named in it
 * (core:dataset), so that readers find it.
 * @return 0, or -1 after a message on stderr
 */
int sigmf_write(const char *data_path, const sigmf_meta_t *meta);

typedef struct
{
    char datatype[32];   /* "" if not given */
    uint32_t channels_n; /* 0 if not given */
} sigmf_info_t;

/**
 * Reads what a player needs from the metadata of FILE.sigmf-data: FILE.sigmf-meta, else
 * FILE.sigmf-data.sigmf-meta.
 * @param meta_path gets the name of the file read, or the one looked for first
 * @return 0, or -1 if there is none or it cannot be read
 */
int sigmf_read(const char *data_path, sigmf_info_t *info, char *meta_path, size_t size);

#endif /* IQNET_SIGMF_H */
