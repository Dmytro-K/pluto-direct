/* SPDX-License-Identifier: BSD-2-Clause */
/*
 * Sample files. A file holds I/Q pairs, little endian; with two channels the pairs alternate,
 * A before B. The full scale is that of iqnet.h: CS16 is 2047 in RX (12 bit in the low end,
 * 32767 with --cs16-full) and 32767 in TX; CS8 and CU8 127; CF32 1.0.
 */
#ifndef IQNET_FORMAT_H
#define IQNET_FORMAT_H

#include <stddef.h>
#include <stdint.h>

typedef struct
{
    const char *name;
    const char *help;
    uint32_t library;      /* IQNET_FORMAT_* the library reads or writes */
    uint32_t sample_bytes; /* one I/Q pair of one channel */
    const char *sigmf;     /* SigMF datatype; NULL if SigMF has none */
    int offset_binary;     /* unsigned with the zero at 128; the library has it as CS8 */
} file_format_t;

/** All formats, ending with {NULL}. */
const file_format_t *format_list(void);

/** @return the format of this name, or NULL */
const file_format_t *format_find(const char *name);

/** @return the format the extension of the file name stands for, or NULL */
const file_format_t *format_guess(const char *path);

/** @return the format of a SigMF datatype ("ci16_le", "cf32_le", ...), or NULL */
const file_format_t *format_find_sigmf(const char *datatype);

/**
 * Samples of the library (one buffer per channel) in the order of the file. The planes are
 * changed: offset binary is made in place.
 * @param scratch room for the samples of all channels; not used with one channel
 * @return the bytes to write: planes[0] with one channel, else scratch
 */
const uint8_t *format_to_file(const file_format_t *format, void *const *planes,
                              uint32_t channels_n, size_t samples, uint8_t *scratch);

/**
 * Samples of a file to the buffers of the library, the reverse of format_to_file(). With one
 * channel in may be planes[0]; in is changed.
 */
void format_from_file(const file_format_t *format, uint8_t *in, uint32_t channels_n,
                      size_t samples, void *const *planes);

/** "cs16", "cs12", "cs8", "ad8-b32" or "ad6-b32" for an IQNET_WIRE_* in use. */
const char *format_wire_name(uint32_t wire);

/** I/Q pairs per channel in so many bytes of the network. */
uint64_t format_wire_samples(uint32_t wire, uint32_t channels_n, uint64_t bytes);

/** I/Q bytes per datagram the library asks for. @param wanted 0 = the default */
uint32_t format_wire_payload(uint32_t wire, uint32_t channels_n, uint32_t wanted);

/** Makes offset binary of signed bytes or the reverse; the same operation. */
void format_flip_sign(uint8_t *data, size_t bytes);

#endif /* IQNET_FORMAT_H */
