// SPDX-License-Identifier: BSD-2-Clause
// The VOLK functions of the module on Windows, taken at run time from the volk.dll that SDR++ has
// loaded. Builds of SDR++ differ: one volk.dll exports volk_malloc, another one, built without
// extern "C", ?volk_malloc@@YAPEAX_K0@Z. Linking against either would fail with the other.
#include <volk/volk.h>

#include <malloc.h>
#include <windows.h>

namespace
{

FARPROC find(HMODULE dll, const char *c_name, const char *cpp_name)
{
    const FARPROC f = GetProcAddress(dll, c_name);
    return f != nullptr ? f : GetProcAddress(dll, cpp_name);
}

struct Volk
{
    void *(*alloc)(size_t, size_t) = nullptr;
    void (*release)(void *) = nullptr;
    size_t (*alignment)() = nullptr;

    Volk()
    {
        const HMODULE dll = GetModuleHandleW(L"volk.dll");  // loaded by sdrpp_core.dll
        if (dll == nullptr)
            return;
        alloc = reinterpret_cast<void *(*)(size_t, size_t)>(
            find(dll, "volk_malloc", "?volk_malloc@@YAPEAX_K0@Z"));
        release = reinterpret_cast<void (*)(void *)>(
            find(dll, "volk_free", "?volk_free@@YAXPEAX@Z"));
        alignment = reinterpret_cast<size_t (*)()>(
            find(dll, "volk_get_alignment", "?volk_get_alignment@@YA_KXZ"));
        if (alloc == nullptr || release == nullptr || alignment == nullptr)
        {
            // all three from one place: memory of volk_malloc must go back to volk_free
            alloc = nullptr;
            release = nullptr;
            alignment = nullptr;
        }
    }
};

const Volk &volk()
{
    static const Volk v;
    return v;
}

}  // namespace

// Without VOLK the memory is aligned by Windows itself; the module allocates and frees its own
// buffers, so the two are never mixed.
extern "C" void *volk_malloc(size_t size, size_t alignment)
{
    return volk().alloc != nullptr ? volk().alloc(size, alignment)
                                   : _aligned_malloc(size, alignment);
}

extern "C" void volk_free(void *memory)
{
    if (volk().release != nullptr)
        volk().release(memory);
    else
        _aligned_free(memory);
}

extern "C" size_t volk_get_alignment(void)
{
    return volk().alignment != nullptr ? volk().alignment() : 64;
}
