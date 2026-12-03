#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdlib.h>
#include <string.h>
#include "RuneDesktopHotkeys.h"

/* Press-only chords use RegisterHotKey alone. While some binding wants release events or a
   modifier sink is set, the worker also installs a WH_KEYBOARD_LL hook (upstream b95c7652a),
   removed again as soon as nothing depends on it. The hook always calls back on the worker. */

typedef struct Binding {
    uint32_t id;
    int slot;
    UINT modifiers, key;
    int wants_release, held;
    struct Binding *next;
} Binding;

enum { REQUEST_BINDING = 0, REQUEST_MODIFIER_SINK = 1 };

typedef struct {
    RuneHotkeySink sink;
    RuneHotkeyPhaseSink phase_sink;
    void *context;
    HANDLE worker, stop, work, done;
    HDESK desktop;
    DWORD thread_id;
    CRITICAL_SECTION callers;
    /* The worker exclusively owns bindings, the hook and assigns the limited Win32 IDs. */
    Binding *bindings;
    int last_slot, release_on_exit;
    HHOOK hook;
    RuneHotkeyModifierSink modifier_sink;
    void *modifier_context;
    unsigned char down[256];
    /* Callers serialize this request and wait for its reply before reusing it. */
    int request_op;
    uint32_t request_id;
    UINT request_key, request_modifiers;
    int request_wants_release;
    RuneHotkeyModifierSink request_modifier_sink;
    void *request_modifier_context;
    int reply;
} Hotkeys;

#if defined(_MSC_VER) && !defined(__clang__)
#define RUNE_THREAD_LOCAL __declspec(thread)
#else
#define RUNE_THREAD_LOCAL _Thread_local
#endif
/* Each manager has its own worker thread, so one hook owner per thread suffices. */
static RUNE_THREAD_LOCAL Hotkeys *hook_owner;

static UINT virtual_key(const char *name, HKL layout) {
    if (!name || !*name) return 0;
    if (!name[1]) {
        static const char *const rows[] = {"1234567890", "qwertyuiop", "asdfghjkl", "zxcvbnm"};
        static const UINT first_scan[] = {0x02, 0x10, 0x1e, 0x2c};
        for (int i = 0; i < 4; ++i) {
            const char *match = strchr(rows[i], name[0]);
            if (match) return MapVirtualKeyExW(first_scan[i] + (UINT)(match - rows[i]), MAPVK_VSC_TO_VK_EX, layout);
        }
    }
    if (strcmp(name, "printscreen") == 0) return VK_SNAPSHOT;
    if (name[0] == 'f' && name[1] >= '1' && name[1] <= '9') {
        char *end;
        long number = strtol(name + 1, &end, 10);
        if (!*end && number <= 24) return VK_F1 + (UINT)number - 1;
    }
    static const struct { const char *name; UINT scan; } keys[] = {
        {"escape", 0x01}, {"backspace", 0x0e}, {"tab", 0x0f}, {"enter", 0x1c},
        {"space", 0x39}, {"insert", 0xe052}, {"delete", 0xe053}, {"home", 0xe047},
        {"end", 0xe04f}, {"pageup", 0xe049}, {"pagedown", 0xe051}, {"left", 0xe04b},
        {"right", 0xe04d}, {"up", 0xe048}, {"down", 0xe050}, {"minus", 0x0c},
        {"equal", 0x0d}, {"comma", 0x33}, {"period", 0x34}, {"slash", 0x35},
        {"semicolon", 0x27}, {"quote", 0x28}, {"bracketleft", 0x1a}, {"bracketright", 0x1b},
        {"backslash", 0x2b}, {"backquote", 0x29}
    };
    for (size_t i = 0; i < sizeof(keys) / sizeof(keys[0]); ++i)
        if (strcmp(name, keys[i].name) == 0) return MapVirtualKeyExW(keys[i].scan, MAPVK_VSC_TO_VK_EX, layout);
    return 0;
}

static int native_error(DWORD error) {
    if (error == ERROR_HOTKEY_ALREADY_REGISTERED) return RUNE_HOTKEY_CONFLICT;
    if (error == ERROR_ACCESS_DENIED) return RUNE_HOTKEY_DENIED;
    return RUNE_HOTKEY_FAILED;
}

/* Legacy managers only ever see presses. */
static void emit(Hotkeys *host, uint32_t id, uint8_t phase) {
    if (host->phase_sink) host->phase_sink(host->context, id, phase, NULL);
    else if (phase == RUNE_HOTKEY_PRESSED) host->sink(host->context, id, NULL);
}

static void handle_key(Hotkeys *host, DWORD vk, int down, DWORD time) {
    int repeat = 0;
    if (vk < 256) {
        repeat = down && host->down[vk];
        host->down[vk] = (unsigned char)(down ? 1 : 0);
    }
    if (!down) {
        /* Rescan after each callback: the sink may change bindings reentrantly. */
        for (;;) {
            Binding *binding = host->bindings;
            while (binding && !(binding->held && binding->key == vk)) binding = binding->next;
            if (!binding) break;
            binding->held = 0;
            emit(host, binding->id, RUNE_HOTKEY_RELEASED);
        }
    }
    if (!repeat && host->modifier_sink)
        host->modifier_sink(host->modifier_context, (uint32_t)vk, (uint8_t)(down ? 1 : 0), (uint32_t)time);
}

static LRESULT CALLBACK ll_keyboard(int code, WPARAM w, LPARAM l) {
    Hotkeys *host = hook_owner;
    if (code == HC_ACTION && l && host && host->hook) {
        const KBDLLHOOKSTRUCT *key = (const KBDLLHOOKSTRUCT *)l;
        int down = w == WM_KEYDOWN || w == WM_SYSKEYDOWN;
        int up = w == WM_KEYUP || w == WM_SYSKEYUP;
        if (down || up) handle_key(host, key->vkCode, down, key->time);
    }
    return CallNextHookEx(NULL, code, w, l);
}

static int needs_hook(const Hotkeys *host) {
    if (host->modifier_sink) return 1;
    for (const Binding *binding = host->bindings; binding; binding = binding->next)
        if (binding->wants_release) return 1;
    return 0;
}

static int ensure_hook(Hotkeys *host) {
    if (host->hook) return RUNE_HOTKEY_OK;
    memset(host->down, 0, sizeof(host->down));
    hook_owner = host;
    host->hook = SetWindowsHookExW(WH_KEYBOARD_LL, ll_keyboard, GetModuleHandleW(NULL), 0);
    if (!host->hook) {
        hook_owner = NULL;
        return native_error(GetLastError());
    }
    return RUNE_HOTKEY_OK;
}

static void uninstall_hook(Hotkeys *host) {
    if (!host->hook) return;
    UnhookWindowsHookEx(host->hook);
    host->hook = NULL;
    if (hook_owner == host) hook_owner = NULL;
}

static void sync_hook(Hotkeys *host) {
    if (host->hook && !needs_hook(host)) uninstall_hook(host);
}

static int change_binding(Hotkeys *host, uint32_t id, UINT key, UINT mods, int wants_release) {
    Binding **entry = &host->bindings;
    while (*entry && (*entry)->id != id) entry = &(*entry)->next;
    if (!key) {
        Binding *binding = *entry;
        if (!binding) return RUNE_HOTKEY_UNKNOWN_ID;
        if (!UnregisterHotKey(NULL, binding->slot)) return native_error(GetLastError());
        *entry = binding->next;
        free(binding);
        sync_hook(host);
        return RUNE_HOTKEY_OK;
    }
    if (*entry) return RUNE_HOTKEY_CONFLICT;
    for (Binding *binding = host->bindings; binding; binding = binding->next)
        if (binding->modifiers == mods && binding->key == key) return RUNE_HOTKEY_CONFLICT;
    if (wants_release) {
        int hooked = ensure_hook(host);
        if (hooked != RUNE_HOTKEY_OK) return hooked;
    }
    for (int attempt = 0; attempt < 0xbfff; ++attempt) {
        host->last_slot = host->last_slot % 0xbfff + 1;
        Binding *binding = host->bindings;
        while (binding && binding->slot != host->last_slot) binding = binding->next;
        if (binding) continue;
        binding = malloc(sizeof(*binding));
        if (!binding) {
            sync_hook(host);
            return RUNE_HOTKEY_FAILED;
        }
        if (!RegisterHotKey(NULL, host->last_slot, mods | MOD_NOREPEAT, key)) {
            int result = native_error(GetLastError());
            free(binding);
            sync_hook(host);
            return result;
        }
        *binding = (Binding){id, host->last_slot, mods, key, wants_release ? 1 : 0, 0, host->bindings};
        host->bindings = binding;
        return RUNE_HOTKEY_OK;
    }
    sync_hook(host);
    return RUNE_HOTKEY_FAILED;
}

static int change_modifier_sink(Hotkeys *host, RuneHotkeyModifierSink sink, void *context) {
    host->modifier_sink = sink;
    host->modifier_context = sink ? context : NULL;
    if (!sink) {
        sync_hook(host);
        return RUNE_HOTKEY_OK;
    }
    int hooked = ensure_hook(host);
    if (hooked != RUNE_HOTKEY_OK) {
        host->modifier_sink = NULL;
        host->modifier_context = NULL;
    }
    return hooked;
}

static int perform_request(Hotkeys *host) {
    if (host->request_op == REQUEST_MODIFIER_SINK)
        return change_modifier_sink(host, host->request_modifier_sink, host->request_modifier_context);
    return change_binding(host, host->request_id, host->request_key, host->request_modifiers,
                          host->request_wants_release);
}

static void release_host(Hotkeys *host) {
    if (host->worker) CloseHandle(host->worker);
    if (host->stop) CloseHandle(host->stop);
    if (host->work) CloseHandle(host->work);
    if (host->done) CloseHandle(host->done);
    DeleteCriticalSection(&host->callers);
    free(host);
}

static void deliver_hotkey(Hotkeys *host, const MSG *message) {
    for (Binding *binding = host->bindings; binding; binding = binding->next) {
        if (binding->slot == (int)message->wParam && binding->key == HIWORD(message->lParam)
            && binding->modifiers == LOWORD(message->lParam)) {
            uint32_t id = binding->id;
            /* Sent hook calls run before posted messages, so a quick tap's key-up can be
               observed before its WM_HOTKEY; then the release follows immediately. */
            int released_already = 0;
            if (binding->wants_release && host->hook) {
                binding->held = 1;
                if (binding->key < 256 && !host->down[binding->key]) {
                    binding->held = 0;
                    released_already = 1;
                }
            }
            emit(host, id, RUNE_HOTKEY_PRESSED);
            if (released_already) emit(host, id, RUNE_HOTKEY_RELEASED);
            break;
        }
    }
}

static DWORD WINAPI run_hotkeys(void *opaque) {
    Hotkeys *host = opaque;
    /* Match the window's desktop, including apps hosted on a private desktop. */
    if (!SetThreadDesktop(host->desktop)) {
        host->reply = native_error(GetLastError());
        SetEvent(host->done);
        return 0;
    }
    host->reply = RUNE_HOTKEY_OK;
    SetEvent(host->done);
    HANDLE handles[] = {host->stop, host->work};
    for (;;) {
        /* QS_SENDMESSAGE wakes the worker so PeekMessage can run low-level hook calls. */
        DWORD event = MsgWaitForMultipleObjectsEx(2, handles, INFINITE,
            QS_HOTKEY | QS_POSTMESSAGE | QS_SENDMESSAGE, MWMO_INPUTAVAILABLE);
        if (event == WAIT_OBJECT_0 + 1) {
            host->reply = perform_request(host);
            SetEvent(host->done);
        } else if (event == WAIT_OBJECT_0 + 2) {
            MSG message;
            while (PeekMessageW(&message, NULL, 0, 0, PM_REMOVE)) {
                if (message.message == WM_HOTKEY) deliver_hotkey(host, &message);
                if (WaitForSingleObject(host->stop, 0) == WAIT_OBJECT_0) break;
            }
        } else {
            break;
        }
    }
    uninstall_hook(host);
    host->modifier_sink = NULL;
    while (host->bindings) {
        Binding *binding = host->bindings;
        host->bindings = binding->next;
        UnregisterHotKey(NULL, binding->slot);
        free(binding);
    }
    if (host->release_on_exit) release_host(host);
    return 0;
}

static void *open_hotkeys(RuneHotkeySink sink, RuneHotkeyPhaseSink phase_sink, void *context, int *status) {
    if (status) *status = RUNE_HOTKEY_FAILED;
    if (!sink && !phase_sink) return NULL;
    Hotkeys *host = calloc(1, sizeof(*host));
    if (!host) return NULL;
    InitializeCriticalSection(&host->callers);
    host->context = context;
    host->sink = sink;
    host->phase_sink = phase_sink;
    host->desktop = GetThreadDesktop(GetCurrentThreadId());
    host->stop = CreateEventW(NULL, TRUE, FALSE, NULL);
    host->work = CreateEventW(NULL, FALSE, FALSE, NULL);
    host->done = CreateEventW(NULL, FALSE, FALSE, NULL);
    if (host->desktop && host->stop && host->work && host->done)
        host->worker = CreateThread(NULL, 0, run_hotkeys, host, 0, &host->thread_id);
    if (!host->worker) {
        release_host(host);
        return NULL;
    }
    WaitForSingleObject(host->done, INFINITE);
    if (host->reply != RUNE_HOTKEY_OK) {
        if (status) *status = host->reply;
        WaitForSingleObject(host->worker, INFINITE);
        release_host(host);
        return NULL;
    }
    if (status) *status = RUNE_HOTKEY_OK;
    return host;
}

void *rune_win_hotkeys_open(RuneHotkeySink sink, void *context, int *status) {
    if (!sink) {
        if (status) *status = RUNE_HOTKEY_FAILED;
        return NULL;
    }
    return open_hotkeys(sink, NULL, context, status);
}

void *rune_win_hotkeys_open_phased(RuneHotkeyPhaseSink sink, void *context, int *status) {
    if (!sink) {
        if (status) *status = RUNE_HOTKEY_FAILED;
        return NULL;
    }
    return open_hotkeys(NULL, sink, context, status);
}

/* Runs `perform_request` on the worker with the request fields the caller already set
   while holding `callers`. */
static int submit(Hotkeys *host) {
    HANDLE handles[] = {host->done, host->worker};
    int result = RUNE_HOTKEY_FAILED;
    if (SetEvent(host->work) && WaitForMultipleObjects(2, handles, FALSE, INFINITE) == WAIT_OBJECT_0)
        result = host->reply;
    return result;
}

static int request(Hotkeys *host, uint32_t id, UINT key, UINT mods, int wants_release) {
    if (!host) return RUNE_HOTKEY_FAILED;
    if (GetCurrentThreadId() == host->thread_id) return change_binding(host, id, key, mods, wants_release);
    EnterCriticalSection(&host->callers);
    host->request_op = REQUEST_BINDING;
    host->request_id = id;
    host->request_key = key;
    host->request_modifiers = mods;
    host->request_wants_release = wants_release;
    int result = submit(host);
    LeaveCriticalSection(&host->callers);
    return result;
}

int rune_win_hotkeys_register_ex(void *manager, uint32_t id, uint8_t mods, const char *name, uint8_t wants_release) {
    UINT key = virtual_key(name, GetKeyboardLayout(0));
    if (!key || (mods & ~15u)) return RUNE_HOTKEY_INVALID;
    UINT mask = 0;
    if (mods & 1) mask |= MOD_CONTROL;
    if (mods & 2) mask |= MOD_ALT;
    if (mods & 4) mask |= MOD_SHIFT;
    if (mods & 8) mask |= MOD_WIN;
    return request(manager, id, key, mask, wants_release ? 1 : 0);
}

int rune_win_hotkeys_register(void *manager, uint32_t id, uint8_t mods, const char *name) {
    return rune_win_hotkeys_register_ex(manager, id, mods, name, 0);
}

int rune_win_hotkeys_set_modifier_sink(void *manager, RuneHotkeyModifierSink sink, void *context) {
    Hotkeys *host = manager;
    if (!host) return RUNE_HOTKEY_FAILED;
    if (GetCurrentThreadId() == host->thread_id) return change_modifier_sink(host, sink, context);
    EnterCriticalSection(&host->callers);
    host->request_op = REQUEST_MODIFIER_SINK;
    host->request_modifier_sink = sink;
    host->request_modifier_context = context;
    int result = submit(host);
    LeaveCriticalSection(&host->callers);
    return result;
}

int rune_win_hotkeys_unregister(void *manager, uint32_t id) {
    return request(manager, id, 0, 0, 0);
}

void rune_win_hotkeys_close(void *manager) {
    Hotkeys *host = manager;
    if (!host) return;
    if (GetCurrentThreadId() == host->thread_id) {
        host->release_on_exit = 1;
        SetEvent(host->stop);
        return;
    }
    SetEvent(host->stop);
    WaitForSingleObject(host->worker, INFINITE);
    release_host(host);
}
#endif
