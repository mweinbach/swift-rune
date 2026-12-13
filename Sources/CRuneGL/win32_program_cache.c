#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <stdlib.h>
#include "CRuneGL.h"

// Check the opened handle, never a path that could be replaced between
// checking its size and consuming the driver blob.
uint8_t *rune_gl_cache_read(const uint16_t *path, uint32_t limit, uint32_t *length) {
    if (!path || !length || !limit) return NULL;
    *length = 0;
    HANDLE file = CreateFileW((LPCWSTR)path, GENERIC_READ,
                              FILE_SHARE_READ | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
                              FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_SEQUENTIAL_SCAN, NULL);
    if (file == INVALID_HANDLE_VALUE) return NULL;
    BY_HANDLE_FILE_INFORMATION info;
    uint8_t *bytes = NULL;
    if (GetFileType(file) == FILE_TYPE_DISK && GetFileInformationByHandle(file, &info) &&
        !(info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) &&
        !info.nFileSizeHigh && info.nFileSizeLow > 0 && info.nFileSizeLow <= limit) {
        bytes = (uint8_t *)malloc(info.nFileSizeLow);
        if (bytes) {
            DWORD count = 0;
            if (ReadFile(file, bytes, info.nFileSizeLow, &count, NULL) && count == info.nFileSizeLow) {
                *length = count;
            } else {
                free(bytes);
                bytes = NULL;
            }
        }
    }
    CloseHandle(file);
    return bytes;
}

void rune_gl_cache_free(uint8_t *data) { free(data); }

int rune_gl_cache_publish(const uint16_t *temporary, const uint16_t *target,
                          const uint8_t *bytes, uint32_t length) {
    if (!temporary || !target || !bytes || !length) return 0;
    HANDLE file = CreateFileW((LPCWSTR)temporary, GENERIC_WRITE, 0, NULL, CREATE_NEW,
                              FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    if (file == INVALID_HANDLE_VALUE) return 0;
    DWORD count = 0;
    int ok = WriteFile(file, bytes, length, &count, NULL) && count == length;
    if (!CloseHandle(file)) ok = 0;
    if (ok && MoveFileExW((LPCWSTR)temporary, (LPCWSTR)target, MOVEFILE_REPLACE_EXISTING)) return 1;
    DeleteFileW((LPCWSTR)temporary);
    return 0;
}

void rune_gl_cache_remove(const uint16_t *path) {
    if (path) DeleteFileW((LPCWSTR)path);
}
#endif
