#include "CRuneProcwatch.h"
#if defined(_WIN32)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN 1
#endif
#include <windows.h>
#include <psapi.h>
#include <stdio.h>
#include <wchar.h>

typedef struct {
    HANDLE handle;
    PROCESS_HEAP_ENTRY entry;
} NativeWalk;

static bool start_walk(void *context) {
    NativeWalk *walk = context;
    ZeroMemory(&walk->entry, sizeof(walk->entry));
    return HeapLock(walk->handle) != 0;
}

static void finish_walk(void *context) {
    HeapUnlock(((NativeWalk *)context)->handle);
}

static bool next_entry(void *context, RuneHeapEntry *out) {
    NativeWalk *walk = context;
    PROCESS_HEAP_ENTRY *entry = &walk->entry;
    if (!HeapWalk(walk->handle, entry)) return false;
    out->address = (uintptr_t)entry->lpData;
    out->size = entry->cbData;
    out->flags = entry->wFlags;
    if (entry->wFlags & PROCESS_HEAP_REGION) {
        out->committed = entry->Region.dwCommittedSize;
        out->uncommitted = entry->Region.dwUnCommittedSize;
    }
    return true;
}

void rune_process_heaps(RuneHeapVisitor visitor, void *context) {
    HANDLE heaps[256] = {0};
    DWORD count = GetProcessHeaps(256, heaps);
    for (DWORD i = 0; i < count && i < 256; ++i) {
        if (!heaps[i]) continue;
        NativeWalk walk = {.handle = heaps[i]};
        RuneHeapSource source = { &walk, start_walk, finish_walk, next_entry };
        rune_heap_collect(&source, (uintptr_t)heaps[i], visitor, context);
    }
}

void rune_process_modules(RuneModuleVisitor visitor, void *context) {
    if (!visitor) return;
    HMODULE modules[1024];
    HANDLE process = GetCurrentProcess();
    DWORD needed = 0;
    if (!EnumProcessModules(process, modules, sizeof(modules), &needed)) return;
    for (DWORD i = 0; i < needed / sizeof(HMODULE) && i < 1024; ++i) {
        MODULEINFO info = {0};
        WCHAR name[520];
        if (!GetModuleInformation(process, modules[i], &info, sizeof(info))) continue;
        DWORD n = GetModuleFileNameExW(process, modules[i], name, 520);
        visitor(context, (uintptr_t)info.lpBaseOfDll, info.SizeOfImage, (const uint16_t *)name, n);
    }
}

size_t rune_allocation_stack(uintptr_t *frames, size_t count) {
    if (!frames || !count) return 0;
    return CaptureStackBackTrace(1, (DWORD)count, (void **)frames, NULL);
}

void *rune_allocation_zeroed(size_t size) {
    return VirtualAlloc(NULL, size, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
}

void rune_allocation_release(void *region) {
    VirtualFree(region, 0, MEM_RELEASE);
}

typedef struct {
    RuneAllocationDumper dump;
} Listener;

static DWORD WINAPI wait_for_dumps(void *context) {
    RuneAllocationDumper dump = ((Listener *)context)->dump;
    rune_allocation_release(context);
    DWORD pid = GetCurrentProcessId();
    WCHAR name[64];
    swprintf(name, 64, L"Local\\procwatch-alloc-sites-%lu", (unsigned long)pid);
    HANDLE event = CreateEventW(NULL, FALSE, FALSE, name);
    if (!event) return 0;
    uint64_t index = 0;
    while (WaitForSingleObject(event, INFINITE) == WAIT_OBJECT_0) {
        dump(pid, index);
        if (index == UINT64_MAX) break;
        ++index;
    }
    CloseHandle(event);
    return 0;
}

void rune_allocation_listen(RuneAllocationDumper dump) {
    if (!dump || !GetEnvironmentVariableW(L"PROCWATCH_ALLOC_SITES", NULL, 0)) return;
    Listener *listener = rune_allocation_zeroed(sizeof(*listener));
    if (!listener) return;
    listener->dump = dump;
    HANDLE thread = CreateThread(NULL, 0, wait_for_dumps, listener, 0, NULL);
    if (thread) CloseHandle(thread);
    else rune_allocation_release(listener);
}
#endif
