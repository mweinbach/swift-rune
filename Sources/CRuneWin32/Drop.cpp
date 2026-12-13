#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <ole2.h>
#include <shellapi.h>
#include <shlobj.h>
#include <cstring>
#include <memory>
#include <new>
#include <string>
#include <vector>
#include "Drop.h"

namespace {
constexpr DWORD dragEffects = DROPEFFECT_COPY | DROPEFFECT_MOVE | DROPEFFECT_LINK;
constexpr SIZE_T maxTextBytes = 8 * 1024 * 1024;
constexpr SIZE_T maxDescriptorBytes = 4 + 4096 * sizeof(FILEDESCRIPTORW);
static_assert(sizeof(FILEDESCRIPTORW) == 592 && offsetof(FILEDESCRIPTORW, cFileName) == 72,
              "Win32PromisedFiles expects the Windows FileGroupDescriptorW layout");

FORMATETC globalFormat(CLIPFORMAT type) {
    return {type, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
}

bool hasFormat(IDataObject *object, CLIPFORMAT type) {
    auto query = globalFormat(type);
    return type && object->QueryGetData(&query) == S_OK;
}

struct GlobalMedium {
    STGMEDIUM value{};
    bool obtained = false;
    const uint8_t *bytes = nullptr;
    GlobalMedium(IDataObject *object, CLIPFORMAT type) {
        auto query = globalFormat(type);
        obtained = type && SUCCEEDED(object->GetData(&query, &value));
    }
    HGLOBAL handle() const {
        return obtained && value.tymed == TYMED_HGLOBAL ? value.hGlobal : nullptr;
    }
    const uint8_t *lock() {
        if (!bytes && handle()) bytes = static_cast<const uint8_t *>(GlobalLock(handle()));
        return bytes;
    }
    ~GlobalMedium() {
        if (bytes) GlobalUnlock(handle());
        if (obtained) ReleaseStgMedium(&value);
    }
};

struct Payload {
    std::vector<std::wstring> files;
    std::vector<const uint16_t *> paths;
    std::vector<uint8_t> descriptors;
    std::wstring text;
    bool hasText = false;

    void read(IDataObject *object, bool dropping) {
        if (!object || rune_win_drag_mutes_local_targets()) return;
        if (hasFormat(object, CF_HDROP)) {
            GlobalMedium medium(object, CF_HDROP);
            auto drop = static_cast<HDROP>(medium.handle());
            UINT count = drop ? DragQueryFileW(drop, 0xffffffff, nullptr, 0) : 0;
            // Keep OLE callbacks bounded even for malformed shell data.
            SIZE_T total = 0;
            for (UINT i = 0; i < count && i < 65536; ++i) {
                UINT length = DragQueryFileW(drop, i, nullptr, 0);
                if (!length || length > 32767) continue;
                total += length;
                if (total > 32u * 1024u * 1024u) break;
                std::wstring path(length + 1, 0);
                if (DragQueryFileW(drop, i, &path[0], length + 1) != length) continue;
                path.resize(length);
                files.emplace_back(std::move(path));
            }
            for (const auto &path : files) paths.push_back(reinterpret_cast<const uint16_t *>(path.c_str()));
        }
        // Explorer can synthesize descriptors for its real files. Only Rune's own
        // marker denotes a deliberate mix of physical files and virtual files.
        static const auto marker = static_cast<CLIPFORMAT>(RegisterClipboardFormatW(L"Rune.PromisedFiles"));
        static const auto descriptor = static_cast<CLIPFORMAT>(RegisterClipboardFormatW(L"FileGroupDescriptorW"));
        if ((paths.empty() || hasFormat(object, marker)) && hasFormat(object, descriptor)) {
            GlobalMedium medium(object, descriptor);
            SIZE_T size = medium.handle() ? GlobalSize(medium.handle()) : 0;
            if (size > maxDescriptorBytes) size = maxDescriptorBytes;
            if (size >= 4 && medium.lock()) descriptors.assign(medium.bytes, medium.bytes + size);
        }
        if (!dropping) {
            // CF_UNICODETEXT may be expensive to produce. Never ask for the data on hover.
            hasText = hasFormat(object, CF_UNICODETEXT);
        } else {
            GlobalMedium medium(object, CF_UNICODETEXT);
            SIZE_T size = medium.handle() ? GlobalSize(medium.handle()) : 0;
            if (size >= 2 && size <= maxTextBytes && medium.lock()) {
                auto start = reinterpret_cast<const wchar_t *>(medium.bytes);
                auto nul = wmemchr(start, 0, size / sizeof(wchar_t));
                text.assign(start, nul ? static_cast<SIZE_T>(nul - start) : size / sizeof(wchar_t));
                hasText = !text.empty();
            }
        }
    }

    bool empty() const { return paths.empty() && descriptors.empty() && !hasText; }

    RuneWinDropOffer offer(IDataObject *object, DWORD allowed, DWORD selected, DROPDESCRIPTION *description) const {
        return { paths.data(), static_cast<uint32_t>(paths.size()),
                 reinterpret_cast<const uint16_t *>(text.data()), static_cast<uint32_t>(text.size()),
                 hasText, allowed, selected, descriptors.data(), static_cast<uint32_t>(descriptors.size()),
                 object, description, nullptr, 0 };
    }
};

bool setDescription(IDataObject *object, const DROPDESCRIPTION &description) {
    static const auto type = static_cast<CLIPFORMAT>(RegisterClipboardFormatW(L"DropDescription"));
    if (!type) return false;
    auto format = globalFormat(type);
    STGMEDIUM medium{};
    medium.tymed = TYMED_HGLOBAL;
    medium.hGlobal = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, sizeof(description));
    if (!medium.hGlobal) return false;
    auto bytes = GlobalLock(medium.hGlobal);
    if (!bytes) { ReleaseStgMedium(&medium); return false; }
    memcpy(bytes, &description, sizeof(description));
    GlobalUnlock(medium.hGlobal);
    if (SUCCEEDED(object->SetData(&format, &medium, TRUE))) return true;
    ReleaseStgMedium(&medium);
    return false;
}

struct Session {
    IDataObject *data;
    IDropTargetHelper *helper = nullptr;
    DWORD effect = DROPEFFECT_NONE;
    bool entered = false;
    bool helperActive = false;
    POINT lastPoint{};
    DWORD lastAllowed = 0;
    uint32_t lastModifiers = 0;
    uint64_t revision = 0;
    bool moved(POINT pt, DWORD allowed, uint32_t mods) const {
        return pt.x != lastPoint.x || pt.y != lastPoint.y || allowed != lastAllowed || mods != lastModifiers;
    }
    void remember(POINT pt, DWORD allowed, uint32_t mods) {
        lastPoint = pt;
        lastAllowed = allowed;
        lastModifiers = mods;
    }
    DROPDESCRIPTION applied{};

    explicit Session(IDataObject *object) : data(object) {
        data->AddRef();
        applied.type = DROPIMAGE_INVALID;
    }
    void describe(const DROPDESCRIPTION &desired) {
        if (memcmp(&desired, &applied, sizeof(desired)) && setDescription(data, desired)) applied = desired;
    }
    ~Session() {
        if (applied.type != DROPIMAGE_INVALID) {
            DROPDESCRIPTION empty{};
            empty.type = DROPIMAGE_INVALID;
            try { setDescription(data, empty); } catch (...) {}
        }
        try { if (helperActive) helper->DragLeave(); } catch (...) {}
        try { if (helper) helper->Release(); } catch (...) {}
        try { data->Release(); } catch (...) {}
    }
};

uint32_t modifiers(DWORD keys) {
    return (keys & MK_SHIFT ? 1 : 0) | (keys & MK_CONTROL ? 2 : 0) | (keys & 0x0020 ? 4 : 0);
}
} // namespace

// All callbacks run on the HWND's apartment. QueryGetData, GetData, SetData and
// the shell helper can pump messages. Keep a local session alive during those
// calls and discard answers if a nested enter/leave replaced its generation.
struct RuneWinDropTarget final : IDropTarget {
    explicit RuneWinDropTarget(RuneWinWindow *owner) : window(owner) {}
    RuneWinWindow *window;
    LONG references = 1;
    uint64_t generation = 0;
    std::shared_ptr<Session> active;
    // COM and Swift callbacks may synchronously unregister this very target.
    struct Pin {
        IDropTarget *target;
        explicit Pin(IDropTarget *p) : target(p) { target->AddRef(); }
        ~Pin() { target->Release(); }
    };

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (iid != IID_IDropTarget && iid != IID_IUnknown) return E_NOINTERFACE;
        *out = static_cast<IDropTarget *>(this);
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return InterlockedIncrement(&references); }
    ULONG STDMETHODCALLTYPE Release() override {
        ULONG remaining = InterlockedDecrement(&references);
        if (!remaining) delete this;
        return remaining;
    }

    void end() {
        ++generation;
        auto session = std::move(active);
        if (window && session && session->entered)
            rune_win_drop_offer_event(window, RUNE_WIN_DROP_LEAVE, nullptr, 0, 0, 0);
    }

    DWORD dispatch(RuneWinEventKind kind, RuneWinDropOffer offer, DWORD keys, POINT pt) {
        if (!window || !ScreenToClient(static_cast<HWND>(rune_win_hwnd(window)), &pt)) return DROPEFFECT_NONE;
        offer.current_generation = &generation;
        offer.generation = generation;
        DWORD reply = rune_win_drop_offer_event(window, kind, &offer, modifiers(keys), pt.x, pt.y) & offer.allowed;
        if (reply & DROPEFFECT_COPY) return DROPEFFECT_COPY;
        if (reply & DROPEFFECT_MOVE) return DROPEFFECT_MOVE;
        return reply & DROPEFFECT_LINK;
    }

    HRESULT STDMETHODCALLTYPE DragEnter(IDataObject *object, DWORD keys, POINTL at, DWORD *effect) override {
        if (!effect) return E_INVALIDARG;
        Pin pin(this);
        DWORD allowed = *effect & dragEffects;
        *effect = DROPEFFECT_NONE;
        const auto token = generation + 1;
        try {
            end();
            if (!object) return E_INVALIDARG;
            if (!window || generation != token) return S_OK;
            Payload payload;
            payload.read(object, false);
            if (!window || generation != token) return S_OK;
            auto session = std::make_shared<Session>(object);
            if (!window || generation != token) return S_OK;
            active = session;
            POINT pt{at.x, at.y};
            session->entered = !payload.empty();
            if (session->entered) {
                DROPDESCRIPTION desc{};
                desc.type = DROPIMAGE_INVALID;
                session->remember(pt, allowed, modifiers(keys));
                DWORD reply = dispatch(RUNE_WIN_DROP_ENTER, payload.offer(object, allowed, 0, &desc), keys, pt);
                if (active != session) return S_OK;
                if (!session->revision) {
                    session->effect = reply;
                    session->describe(desc);
                    if (active != session) return S_OK;
                }
            }
            // The shell maintains the drag image for unrecognized and muted
            // payloads too. Such a session never sends Rune input callbacks.
            if (SUCCEEDED(CoCreateInstance(CLSID_DragDropHelper, nullptr, CLSCTX_INPROC_SERVER,
                                          IID_PPV_ARGS(&session->helper))) && active == session) {
                auto hwnd = static_cast<HWND>(rune_win_hwnd(window));
                session->helperActive = SUCCEEDED(session->helper->DragEnter(hwnd, object, &pt, session->effect));
            }
            if (active == session) *effect = session->effect;
        } catch (...) {
            if (generation == token) end();
        }
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE DragOver(DWORD keys, POINTL at, DWORD *effect) override {
        if (!effect) return E_INVALIDARG;
        Pin pin(this);
        auto session = active;
        DWORD allowed = *effect & dragEffects;
        *effect = DROPEFFECT_NONE;
        if (!session) return S_OK;
        POINT pt{at.x, at.y};
        try {
            if (session->entered && session->moved(pt, allowed, modifiers(keys))) {
                auto revision = ++session->revision;
                session->remember(pt, allowed, modifiers(keys));
                DROPDESCRIPTION desc{};
                desc.type = DROPIMAGE_INVALID;
                RuneWinDropOffer offer{};
                offer.allowed = allowed;
                offer.description = &desc;
                DWORD reply = dispatch(RUNE_WIN_DROP_OVER, offer, keys, pt);
                if (active != session || revision != session->revision) return S_OK;
                session->effect = reply;
                session->describe(desc);
                if (revision != session->revision) return S_OK;
            }
            if (active == session && session->helperActive) session->helper->DragOver(&pt, session->effect);
            if (active == session) *effect = session->effect;
        } catch (...) {
            if (active == session) end();
        }
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE DragLeave() override {
        Pin pin(this);
        try { end(); } catch (...) {}
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE Drop(IDataObject *object, DWORD keys, POINTL at, DWORD *effect) override {
        if (!effect) return E_INVALIDARG;
        Pin pin(this);
        DWORD allowed = *effect & dragEffects;
        *effect = DROPEFFECT_NONE;
        if (!object) { DragLeave(); return E_INVALIDARG; }
        auto session = std::move(active);
        if (!session) return S_OK;
        const auto token = ++generation;
        POINT pt{at.x, at.y};
        try {
            DWORD selected = session->effect & allowed;
            if (selected) {
                Payload payload;
                payload.read(object, true);
                if (!payload.empty() && generation == token && window) {
                    DWORD reply = dispatch(RUNE_WIN_DROP_END, payload.offer(object, allowed, selected, nullptr), keys, pt);
                    if (generation == token && window) *effect = reply & selected;
                }
            }
        } catch (...) {
            *effect = DROPEFFECT_NONE;
        }
        if (!*effect && session->entered && generation == token && window) {
            try { rune_win_drop_offer_event(window, RUNE_WIN_DROP_LEAVE, nullptr, 0, 0, 0); } catch (...) {}
        }
        if (session->helperActive) {
            session->helperActive = false;
            try { session->helper->Drop(object, &pt, *effect); } catch (...) { *effect = DROPEFFECT_NONE; }
        }
        return S_OK;
    }
};

extern "C" RuneWinDropTarget *rune_win_drop_attach(RuneWinWindow *window) {
    if (FAILED(OleInitialize(nullptr))) return nullptr;
    auto *target = new (std::nothrow) RuneWinDropTarget(window);
    auto hwnd = static_cast<HWND>(rune_win_hwnd(window));
    if (target && SUCCEEDED(RegisterDragDrop(hwnd, target))) {
        DragAcceptFiles(hwnd, FALSE);
        return target;
    }
    if (target) target->Release();
    OleUninitialize();
    return nullptr;
}

extern "C" void rune_win_drop_detach(RuneWinDropTarget *target) {
    if (!target) return;
    auto hwnd = static_cast<HWND>(rune_win_hwnd(target->window));
    target->window = nullptr;
    target->end();
    RevokeDragDrop(hwnd);
    target->Release();
    OleUninitialize();
}
#endif
