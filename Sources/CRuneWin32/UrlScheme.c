// SPDX-License-Identifier: MIT
// crates/rune/src/open_url/scheme.rs
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdlib.h>
#include <wchar.h>
#include "CRuneWin32.h"

static LSTATUS write_string(HKEY key, const wchar_t *name, const wchar_t *value) {
    DWORD bytes = (DWORD)((wcslen(value) + 1) * sizeof(wchar_t));
    return RegSetValueExW(key, name, 0, REG_SZ, (const BYTE *)value, bytes);
}

static LSTATUS write_default(HKEY parent, const wchar_t *path, const wchar_t *value) {
    HKEY key;
    LSTATUS status = RegCreateKeyExW(parent, path, 0, NULL, 0, KEY_SET_VALUE, NULL, &key, NULL);
    if (status != ERROR_SUCCESS) return status;
    status = write_string(key, NULL, value);
    RegCloseKey(key);
    return status;
}

uint32_t rune_win_register_url_scheme(const char *scheme) {
    // Validate at the C boundary too. A scheme is a single registry key.
    if (!scheme || !*scheme) return ERROR_INVALID_PARAMETER;
    wchar_t path[sizeof(L"Software\\Classes\\") / sizeof(wchar_t) + 256] = L"Software\\Classes\\";
    wchar_t name[4 + 256 + 1] = L"URL:";
    size_t prefix = wcslen(path);
    for (size_t i = 0; scheme[i]; i++) {
        unsigned char c = (unsigned char)scheme[i];
        int letter = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
        int extra = (c >= '0' && c <= '9') || c == '+' || c == '-' || c == '.';
        if (i >= 256 || !(letter || (i && extra))) return ERROR_INVALID_PARAMETER;
        path[prefix + i] = name[4 + i] = (wchar_t)c;
    }

    // Keep extended paths intact and pass the complete URL as one argument.
    const DWORD capacity = 32768;
    wchar_t *value = calloc(capacity + 8, sizeof(*value));
    if (!value) return ERROR_OUTOFMEMORY;
    value[0] = L'"';
    DWORD n = GetModuleFileNameW(NULL, value + 1, capacity);
    if (!n || n >= capacity) {
        DWORD error = n ? ERROR_INSUFFICIENT_BUFFER : GetLastError();
        free(value);
        return error;
    }
    HKEY classes;
    LSTATUS status = RegCreateKeyExW(HKEY_CURRENT_USER, path, 0, NULL, 0,
                                     KEY_SET_VALUE | KEY_CREATE_SUB_KEY, NULL, &classes, NULL);
    if (status == ERROR_SUCCESS) {
        status = write_string(classes, NULL, name);
        if (status == ERROR_SUCCESS) status = write_string(classes, L"URL Protocol", L"");
        if (status == ERROR_SUCCESS) {
            wcscpy(value + 1 + n, L"\",0");
            status = write_default(classes, L"DefaultIcon", value);
        }
        if (status == ERROR_SUCCESS) {
            wcscpy(value + 1 + n, L"\" \"%1\"");
            status = write_default(classes, L"shell\\open\\command", value);
        }
        RegCloseKey(classes);
    }
    free(value);
    return (uint32_t)status;
}
#endif
