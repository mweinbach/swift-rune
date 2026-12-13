#include "CRuneWindowsSpeech.h"

#if defined(_WIN32)
#define NOMINMAX
#include <windows.h>
#include <sapi.h>
#include <wchar.h>
#include <stdlib.h>

// The object tokens never escape the voice's single-threaded apartment.
struct RuneVoiceToken {
    RuneVoiceToken *next;
    ISpObjectToken *token;
    wchar_t *id;
};

struct RuneSapi {
    ISpVoice *voice;
    ISpObjectToken *initial;
    RuneVoiceToken *tokens;
    HANDLE ready;
};

void *rune_sapi_signal_create(void) { return CreateEventW(nullptr, FALSE, FALSE, nullptr); }
void rune_sapi_signal_set(void *signal) { SetEvent(signal); }
void rune_sapi_signal_free(void *signal) { CloseHandle(signal); }

static void clearTokens(RuneSapi *context) {
    while (context->tokens) {
        auto *entry = context->tokens;
        context->tokens = entry->next;
        entry->token->Release();
        CoTaskMemFree(entry->id);
        free(entry);
    }
}

RuneSapi *rune_sapi_create(void) {
    if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) return nullptr;
    auto *context = static_cast<RuneSapi *>(calloc(1, sizeof(RuneSapi)));
    if (!context || FAILED(CoCreateInstance(CLSID_SpVoice, nullptr, CLSCTX_INPROC_SERVER,
                                              IID_ISpVoice, reinterpret_cast<void **>(&context->voice)))) {
        free(context);
        CoUninitialize();
        return nullptr;
    }
    const ULONGLONG interest = (1ull << SPEI_RESERVED1) | (1ull << SPEI_RESERVED2) |
        (1ull << SPEI_START_INPUT_STREAM) | (1ull << SPEI_END_INPUT_STREAM) |
        (1ull << SPEI_WORD_BOUNDARY) | (1ull << SPEI_SENTENCE_BOUNDARY);
    auto *voice = context->voice;
    if (FAILED(voice->SetNotifyWin32Event()) || FAILED(voice->SetInterest(interest, interest)) ||
        !(context->ready = voice->GetNotifyEventHandle()) || context->ready == INVALID_HANDLE_VALUE) {
        rune_sapi_destroy(context);
        return nullptr;
    }
    voice->GetVoice(&context->initial);
    return context;
}

void rune_sapi_destroy(RuneSapi *context) {
    clearTokens(context);
    if (context->initial) context->initial->Release();
    context->voice->Release();
    free(context);
    CoUninitialize();
}

static ISpObjectToken *findVoice(RuneSapi *context, const wchar_t *id) {
    for (auto *item = context->tokens; item; item = item->next) {
        if (wcscmp(item->id, id) == 0) return item->token;
    }
    return nullptr;
}

static const uint16_t *units(const wchar_t *value) {
    return reinterpret_cast<const uint16_t *>(value);
}

static void appendToken(RuneSapi *context, ISpObjectToken *token, const wchar_t *initial,
                        void *user, RuneSapiVoice append) {
    wchar_t *id = nullptr;
    if (FAILED(token->GetId(&id)) || !id) return;
    if (findVoice(context, id)) {
        CoTaskMemFree(id);
        return;
    }
    auto *entry = static_cast<RuneVoiceToken *>(calloc(1, sizeof(RuneVoiceToken)));
    if (!entry) {
        CoTaskMemFree(id);
        return;
    }
    entry->token = token;
    token->AddRef();
    entry->id = id;
    entry->next = context->tokens;
    context->tokens = entry;

    wchar_t *name = nullptr;
    wchar_t language[LOCALE_NAME_MAX_LENGTH] = {};
    token->GetStringValue(nullptr, &name);
    ISpDataKey *attrs = nullptr;
    if (SUCCEEDED(token->OpenKey(L"Attributes", &attrs)) && attrs) {
        if (!name || !*name) {
            CoTaskMemFree(name);
            name = nullptr;
            attrs->GetStringValue(L"Name", &name);
        }
        wchar_t *hex = nullptr;
        if (SUCCEEDED(attrs->GetStringValue(L"Language", &hex)) && hex) {
            wchar_t *end = nullptr;
            const auto code = wcstoul(hex, &end, 16);
            if (code && end != hex) LCIDToLocaleName(code, language, LOCALE_NAME_MAX_LENGTH, 0);
            CoTaskMemFree(hex);
        }
        attrs->Release();
    }
    append(user, units(id), units(name && *name ? name : id), units(language),
           initial && !wcscmp(id, initial));
    CoTaskMemFree(name);
}

void rune_sapi_voices(RuneSapi *context, void *user, RuneSapiVoice append) {
    clearTokens(context);
    wchar_t *initial = nullptr;
    if (context->initial) context->initial->GetId(&initial);
    const wchar_t *categories[] = {
        L"HKEY_LOCAL_MACHINE\\SOFTWARE\\Microsoft\\Speech\\Voices",
        L"HKEY_LOCAL_MACHINE\\SOFTWARE\\Microsoft\\Speech_OneCore\\Voices"
    };
    for (auto path : categories) {
        ISpObjectTokenCategory *category = nullptr;
        if (FAILED(CoCreateInstance(CLSID_SpObjectTokenCategory, nullptr, CLSCTX_INPROC_SERVER,
            IID_ISpObjectTokenCategory, reinterpret_cast<void **>(&category)))) continue;
        IEnumSpObjectTokens *tokens = nullptr;
        if (SUCCEEDED(category->SetId(path, FALSE)) &&
            SUCCEEDED(category->EnumTokens(nullptr, nullptr, &tokens)) && tokens) {
            ISpObjectToken *token = nullptr;
            ULONG count = 0;
            while (tokens->Next(1, &token, &count) == S_OK && count == 1 && token) {
                appendToken(context, token, initial, user, append);
                token->Release();
            }
            tokens->Release();
        }
        category->Release();
    }
    CoTaskMemFree(initial);
}

int32_t rune_sapi_wait(RuneSapi *context, void *signal) {
    const HANDLE events[] = {signal, context->ready};
    DWORD status = MsgWaitForMultipleObjects(2, events, FALSE, INFINITE, QS_ALLINPUT);
    if (status == WAIT_FAILED) return 0;
    MSG message;
    while (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
    return 1;
}

int32_t rune_sapi_event(RuneSapi *context, RuneSapiEvent *out) {
    SPEVENT event = {};
    ULONG count = 0;
    if (FAILED(context->voice->GetEvents(1, &event, &count)) || !count) return 0;
    out->kind = event.eEventId;
    out->stream = event.ulStreamNum;
    out->start = event.lParam < 0 ? 0 : static_cast<uint32_t>(event.lParam);
    out->length = static_cast<uint32_t>(event.wParam);
    if (event.lParam) {
        if (event.elParamType == SPET_LPARAM_IS_OBJECT || event.elParamType == SPET_LPARAM_IS_TOKEN)
            reinterpret_cast<IUnknown *>(event.lParam)->Release();
        if (event.elParamType == SPET_LPARAM_IS_POINTER || event.elParamType == SPET_LPARAM_IS_STRING)
            CoTaskMemFree(reinterpret_cast<void *>(event.lParam));
    }
    return 1;
}

int32_t rune_sapi_start(RuneSapi *context, const uint16_t *text, int32_t xml,
                        const uint16_t *voiceID, int32_t rate, uint16_t volume, uint32_t *stream) {
    auto *token = findVoice(context, reinterpret_cast<const wchar_t *>(voiceID));
    auto *voice = context->voice;
    voice->SetVoice(token ? token : context->initial);
    voice->SetRate(rate);
    voice->SetVolume(volume);
    ULONG number = 0;
    const DWORD flags = SPF_ASYNC | SPF_PURGEBEFORESPEAK | (xml ? SPF_IS_XML : SPF_IS_NOT_XML);
    HRESULT result = voice->Speak(reinterpret_cast<const wchar_t *>(text), flags, &number);
    *stream = number;
    return static_cast<int32_t>(result);
}

int32_t rune_sapi_pause(RuneSapi *context) { return SUCCEEDED(context->voice->Pause()); }
int32_t rune_sapi_resume(RuneSapi *context) { return SUCCEEDED(context->voice->Resume()); }
void rune_sapi_stop(RuneSapi *context) {
    context->voice->Speak(L"", SPF_ASYNC | SPF_PURGEBEFORESPEAK, nullptr);
}
#endif
