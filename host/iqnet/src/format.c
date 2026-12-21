/* SPDX-License-Identifier: BSD-2-Clause */
#include <string.h>

#include "iqnet.h"

#include "format.h"

static const file_format_t formats[] = {
    {"cs16", "int16 I/Q", IQNET_FORMAT_CS16, 4, "ci16_le", 0},
    {"cs8", "int8 I/Q", IQNET_FORMAT_CS8, 2, "ci8", 0},
    {"cu8", "uint8 I/Q, zero at 128 (rtl_sdr)", IQNET_FORMAT_CS8, 2, "cu8", 1},
    {"cf32", "float32 I/Q, full scale 1.0", IQNET_FORMAT_CF32, 8, "cf32_le", 0},
    {"cs12", "packed 12 bit I/Q, 3 bytes", IQNET_FORMAT_CS12, 3, NULL, 0},
    {NULL, NULL, 0, 0, NULL, 0},
};

/* other names of the same formats, as file extensions */
static const struct
{
    const char *extension;
    const char *format;
} extensions[] = {
    {".cs16", "cs16"}, {".sc16", "cs16"},  {".ci16", "cs16"}, {".cs8", "cs8"},
    {".sc8", "cs8"},   {".ci8", "cs8"},    {".cu8", "cu8"},   {".cf32", "cf32"},
    {".fc32", "cf32"}, {".cfile", "cf32"}, {".cs12", "cs12"},
};

const file_format_t *format_list(void)
{
    return formats;
}

const file_format_t *format_find(const char *name)
{
    for (const file_format_t *f = formats; NULL != f->name; ++f)
    {
        if (0 == strcmp(f->name, name))
        {
            return f;
        }
    }
    return NULL;
}

const file_format_t *format_guess(const char *path)
{
    const size_t len = strlen(path);

    for (size_t i = 0; i < sizeof(extensions) / sizeof(extensions[0]); ++i)
    {
        const size_t n = strlen(extensions[i].extension);

        if ((len > n) && (0 == strcmp(path + len - n, extensions[i].extension)))
        {
            return format_find(extensions[i].format);
        }
    }
    return NULL;
}

const file_format_t *format_find_sigmf(const char *datatype)
{
    for (const file_format_t *f = formats; NULL != f->name; ++f)
    {
        if ((NULL != f->sigmf) && (0 == strcmp(f->sigmf, datatype)))
        {
            return f;
        }
    }
    return NULL;
}

const char *format_wire_name(uint32_t wire)
{
    return IQNET_WIRE_CS8 == wire ? "cs8" : IQNET_WIRE_CS12 == wire ? "cs12" : "cs16";
}

uint32_t format_wire_bytes(uint32_t wire)
{
    return IQNET_WIRE_CS8 == wire ? 2u : IQNET_WIRE_CS12 == wire ? 3u : 4u;
}

void format_flip_sign(uint8_t *data, size_t bytes)
{
    for (size_t i = 0; i < bytes; ++i)
    {
        data[i] ^= 0x80u;
    }
}

/* Constant sizes let the compiler turn each memcpy into one load and one store. */
#define INTERLEAVE(size)                                                                          \
    for (size_t k = 0; k < samples; ++k)                                                          \
    {                                                                                             \
        memcpy(out + (2 * k) * (size), a + k * (size), (size));                                   \
        memcpy(out + (2 * k + 1) * (size), b + k * (size), (size));                               \
    }

#define DEINTERLEAVE(size)                                                                        \
    for (size_t k = 0; k < samples; ++k)                                                          \
    {                                                                                             \
        memcpy(a + k * (size), in + (2 * k) * (size), (size));                                    \
        memcpy(b + k * (size), in + (2 * k + 1) * (size), (size));                                \
    }

static void interleave(const uint8_t *a, const uint8_t *b, size_t size, size_t samples,
                       uint8_t *out)
{
    switch (size)
    {
        case 2:
            INTERLEAVE(2);
            break;
        case 3:
            INTERLEAVE(3);
            break;
        case 4:
            INTERLEAVE(4);
            break;
        default:
            INTERLEAVE(8);
            break;
    }
}

static void deinterleave(const uint8_t *in, size_t size, size_t samples, uint8_t *a, uint8_t *b)
{
    switch (size)
    {
        case 2:
            DEINTERLEAVE(2);
            break;
        case 3:
            DEINTERLEAVE(3);
            break;
        case 4:
            DEINTERLEAVE(4);
            break;
        default:
            DEINTERLEAVE(8);
            break;
    }
}

const uint8_t *format_to_file(const file_format_t *format, void *const *planes,
                              uint32_t channels_n, size_t samples, uint8_t *scratch)
{
    const size_t bytes = samples * format->sample_bytes;

    if (0 != format->offset_binary)
    {
        for (uint32_t ch = 0; ch < channels_n; ++ch)
        {
            format_flip_sign(planes[ch], bytes);
        }
    }
    if (1 == channels_n)
    {
        return planes[0];
    }
    interleave(planes[0], planes[1], format->sample_bytes, samples, scratch);
    return scratch;
}

void format_from_file(const file_format_t *format, uint8_t *in, uint32_t channels_n,
                      size_t samples, void *const *planes)
{
    const size_t bytes = samples * format->sample_bytes * channels_n;

    if (0 != format->offset_binary)
    {
        format_flip_sign(in, bytes);
    }
    if (1 == channels_n)
    {
        if (in != planes[0])
        {
            memcpy(planes[0], in, bytes);
        }
        return;
    }
    deinterleave(in, format->sample_bytes, samples, planes[0], planes[1]);
}
