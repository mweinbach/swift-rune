#include "CRuneProcwatch.h"

#if defined(_WIN32)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

static INIT_ONCE version_once = INIT_ONCE_STATIC_INIT;
static OSVERSIONINFOW version_info;
static bool version_available;

static BOOL CALLBACK query_version(PINIT_ONCE once, PVOID argument, PVOID *context) {
    (void)once; (void)argument; (void)context;
    typedef LONG (WINAPI *VersionFn)(OSVERSIONINFOW *);
    HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
    VersionFn read_version = ntdll ? (VersionFn)GetProcAddress(ntdll, "RtlGetVersion") : NULL;
    version_info.dwOSVersionInfoSize = sizeof(version_info);
    version_available = read_version && read_version(&version_info) == 0;
    // A failed lookup is permanent too. Never retry on the window hot path.
    return TRUE;
}

bool rune_procwatch_windows_version(uint32_t *major, uint32_t *minor, uint32_t *build) {
    if (!InitOnceExecuteOnce(&version_once, query_version, NULL, NULL) || !version_available)
        return false;
    if (major) *major = version_info.dwMajorVersion;
    if (minor) *minor = version_info.dwMinorVersion;
    if (build) *build = version_info.dwBuildNumber;
    return true;
}
#elif defined(__ANDROID__)
#include <string.h>
#include <sys/system_properties.h>
#include <sys/utsname.h>

size_t rune_procwatch_android_release(char *out, size_t capacity) {
    if (!out || capacity == 0) return 0;
    char property[PROP_VALUE_MAX] = {0};
    struct utsname info = {0};
    const char *source = property;
    if (__system_property_get("ro.build.version.release", property) <= 0 ||
        strspn(property, " \t\r\n") == strlen(property)) {
        if (uname(&info) != 0) return 0;
        source = info.release;
    }
    size_t n = strlen(source);
    if (n >= capacity) return 0;
    memcpy(out, source, n + 1);
    return n;
}
#endif
