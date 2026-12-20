// SPDX-License-Identifier: BSD-2-Clause
// All that the SDR++ headers used here need from VOLK (dsp/buffer/buffer.h). The functions are
// those of the VOLK library that SDR++ itself has loaded, so VOLK need not be installed.
#pragma once

#include <stddef.h>

#ifdef _WIN32
#define PLUTO_DIRECT_VOLK extern "C" __declspec(dllimport)
#else
#define PLUTO_DIRECT_VOLK extern "C"
#endif

PLUTO_DIRECT_VOLK void *volk_malloc(size_t size, size_t alignment);
PLUTO_DIRECT_VOLK void volk_free(void *memory);
PLUTO_DIRECT_VOLK size_t volk_get_alignment(void);
