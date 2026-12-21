// SPDX-License-Identifier: BSD-2-Clause
// All that the SDR++ headers used here need from VOLK (dsp/buffer/buffer.h). The functions are
// those of the VOLK library that SDR++ itself has loaded, so VOLK need not be installed. On
// Windows volk_windows.cpp finds them at run time.
#pragma once

#include <stddef.h>

extern "C" void *volk_malloc(size_t size, size_t alignment);
extern "C" void volk_free(void *memory);
extern "C" size_t volk_get_alignment(void);
