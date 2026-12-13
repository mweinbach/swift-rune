#include "RuneDesktopServices.h"

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shellapi.h>
#include <shlobj.h>
#include <process.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct {
    wchar_t *path;
    int reveal;
} ShellPath;

/* Each job owns its STA. The caller may itself be in a multithreaded apartment.
   NOASYNC is necessary because this thread does not own a message pump. */
static unsigned __stdcall open_shell_path(void *data) {
    ShellPath *job = data;
    HRESULT result = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
    if (SUCCEEDED(result)) {
        if (job->reveal) {
            PIDLIST_ABSOLUTE item = ILCreateFromPathW(job->path);
            if (item) {
                result = SHOpenFolderAndSelectItems(item, 0, NULL, 0);
                ILFree(item);
            } else {
                result = HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND);
            }
        } else {
            SHELLEXECUTEINFOW action = {0};
            action.cbSize = sizeof(action);
            action.fMask = SEE_MASK_FLAG_NO_UI | SEE_MASK_NOASYNC;
            /* A default verb may be 'install', 'print' or 'runas'. */
            action.lpVerb = L"open";
            action.lpFile = job->path;
            action.nShow = SW_SHOWNORMAL;
            if (!ShellExecuteExW(&action)) result = HRESULT_FROM_WIN32(GetLastError());
        }
        CoUninitialize();
    }
    if (FAILED(result))
        fprintf(stderr, "rune: %s failed (0x%08lx)\n",
                job->reveal ? "reveal_path" : "open_path", (unsigned long)result);
    free(job->path);
    free(job);
    return 0;
}

int rune_windows_open_path(const uint16_t *wide, int reveal) {
    if (!wide || !*wide) return 0;
    DWORD size = GetFullPathNameW((const wchar_t *)wide, 0, NULL, NULL);
    if (!size) return 0;
    ShellPath *job = calloc(1, sizeof(*job));
    if (!job) return 0;
    job->reveal = reveal;
    job->path = calloc(size, sizeof(*job->path));
    if (job->path) {
        DWORD written = GetFullPathNameW((const wchar_t *)wide, size, job->path, NULL);
        if (written && written < size) {
            uintptr_t thread = _beginthreadex(NULL, 0, open_shell_path, job, 0, NULL);
            if (thread) {
                CloseHandle((HANDLE)thread);
                return 1;
            }
        }
    }
    free(job->path);
    free(job);
    return 0;
}

#elif defined(__linux__) && !defined(__ANDROID__)
#include "portal_request.h"
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <unistd.h>

#define PORTAL "org.freedesktop.portal.Desktop"
#define PORTAL_PATH "/org/freedesktop/portal/desktop"
#define FILE_MANAGER "org.freedesktop.FileManager1"
#define RPC_TIMEOUT_MS 30000

static int portal_path(GDBusConnection *bus, const char *path,
                       const char *uri, const char *app_id, int reveal) {
    if (reveal && uri) {
        const char *uris[] = {uri, NULL};
        GVariant *shown = g_dbus_connection_call_sync(bus, FILE_MANAGER,
            "/org/freedesktop/FileManager1", FILE_MANAGER, "ShowItems",
            g_variant_new("(^ass)", uris, ""), G_VARIANT_TYPE_UNIT, 0, RPC_TIMEOUT_MS, NULL, NULL);
        if (shown) { g_variant_unref(shown); return 1; }
    }
    rune_portal_register(bus, app_id, RPC_TIMEOUT_MS, NULL);
    int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return errno == ENOENT ? -1 : 0;
    GUnixFDList *files = g_unix_fd_list_new_from_array(&fd, 1);
    g_autofree char *token = rune_portal_token("open_path");
    GVariantBuilder options;
    g_variant_builder_init(&options, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&options, "{sv}", "handle_token", g_variant_new_string(token));
    guint status = G_MAXUINT;
    RunePortalResult result = rune_portal_request(bus, PORTAL, "org.freedesktop.portal.OpenURI",
        reveal ? "OpenDirectory" : "OpenFile", token, g_variant_new("(sha{sv})", "", 0, &options),
        files, RPC_TIMEOUT_MS, 0, NULL, &status, NULL, NULL);
    g_object_unref(files);
    /* Refusal and cancellation are terminal. Never try a second opener. */
    if (result == RUNE_PORTAL_UNAVAILABLE) return 0;
    return result == RUNE_PORTAL_RESPONSE && status <= 2 ? 1 : -1;
}

/* 1 = handled (including a cancellation), 0 = portal unavailable, -1 = error.
   Called on a worker, never on the app's GLib/SDL event thread. */
int rune_linux_open_path(const char *path, const char *uri, const char *app_id, int reveal) {
    if (!path || !*path) return -1;
    GMainContext *context = g_main_context_new();
    g_main_context_push_thread_default(context);
    char *address = g_dbus_address_get_for_bus_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    GDBusConnection *bus = address ? g_dbus_connection_new_for_address_sync(address,
        G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION,
        NULL, NULL, NULL) : NULL;
    g_free(address);
    int result = 0;
    if (bus) {
        g_dbus_connection_set_exit_on_close(bus, FALSE);
        result = portal_path(bus, path, uri, app_id, reveal);
        g_dbus_connection_close_sync(bus, NULL, NULL);
        g_object_unref(bus);
    }
    g_main_context_pop_thread_default(context);
    g_main_context_unref(context);
    return result;
}
#endif
