// Run with a native SDK (Developer Command Prompt, from the package root):
// cl /nologo /std:c++17 /EHsc /I Sources/CRuneWin32/include Tests/Support/WindowsDrop/Target.cpp Sources/CRuneWin32/DropContents.cpp /link ole32.lib shell32.lib user32.lib uuid.lib
// Uses a private hidden HWND. No system clipboard mutation or real drag input.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <ole2.h>
#include <shellapi.h>
#include <shlobj.h>
#include <cassert>
#include <cstdio>
#include <cstring>
#include <functional>
#include <memory>
#include <string>
#include <vector>
#include "CRuneWin32.h"

using Action = std::function<void()>;
static void runOnce(Action &callback) {
    Action action = std::move(callback);
    callback = {};
    if (action) action();
}
static Action onHelperEnter, onHelperOver;
static unsigned helperEnters, helperOvers, helperLeaves, helperDrops, helpers;
static DWORD lastHelperEffect;

struct ShellHelper final : IDropTargetHelper {
    ULONG refs = 1;
    ShellHelper() { ++helpers; }
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (iid != IID_IUnknown && iid != __uuidof(IDropTargetHelper)) return E_NOINTERFACE;
        AddRef();
        *out = static_cast<IDropTargetHelper *>(this);
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return ++refs; }
    ULONG STDMETHODCALLTYPE Release() override {
        auto remaining = --refs;
        if (!remaining) { --helpers; delete this; }
        return remaining;
    }
    HRESULT STDMETHODCALLTYPE DragEnter(HWND, IDataObject *, POINT *, DWORD effect) override {
        ++helperEnters;
        lastHelperEffect = effect;
        runOnce(onHelperEnter);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE DragOver(POINT *, DWORD effect) override {
        ++helperOvers;
        lastHelperEffect = effect;
        runOnce(onHelperOver);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE DragLeave() override { ++helperLeaves; return S_OK; }
    HRESULT STDMETHODCALLTYPE Drop(IDataObject *, POINT *, DWORD effect) override {
        ++helperDrops;
        lastHelperEffect = effect;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE Show(BOOL) override { return S_OK; }
};

static HRESULT WINAPI createHelper(REFCLSID cls, IUnknown *outer, DWORD mode, REFIID iid, void **out) {
    assert(cls == CLSID_DragDropHelper && !outer && mode == CLSCTX_INPROC_SERVER);
    assert(iid == __uuidof(IDropTargetHelper));
    *out = static_cast<IDropTargetHelper *>(new ShellHelper());
    return S_OK;
}

// Only replace the shell's optional image helper. Exercise the production
// target, object registration, extraction, COM ownership and move dispatch.
#define CoCreateInstance createHelper
#include "../../../Sources/CRuneWin32/Drop.cpp"
#undef CoCreateInstance

static CLIPFORMAT format(const wchar_t *name) {
    return static_cast<CLIPFORMAT>(RegisterClipboardFormatW(name));
}
static HRESULT globalBytes(STGMEDIUM *medium, const void *bytes, SIZE_T count) {
    *medium = {};
    medium->tymed = TYMED_HGLOBAL;
    medium->hGlobal = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, count);
    assert(medium->hGlobal);
    auto dst = GlobalLock(medium->hGlobal);
    assert(dst);
    memcpy(dst, bytes, count);
    GlobalUnlock(medium->hGlobal);
    return S_OK;
}

struct Data final : IDataObject {
    ULONG refs = 1;
    bool text = true, files = false, promise = false, marker = false;
    bool unspecific = false, stream = false, failWrite = false, noContents = false;
    unsigned reads = 0, writes = 0, descriptions = 0;
    Action query, write, set;
    DROPDESCRIPTION desc{};
    Data() { desc.type = DROPIMAGE_INVALID; }
    ~Data() { assert(refs == 1); }
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (iid != IID_IUnknown && iid != IID_IDataObject) return E_NOINTERFACE;
        *out = static_cast<IDataObject *>(this);
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return ++refs; }
    ULONG STDMETHODCALLTYPE Release() override { assert(refs > 1); return --refs; }
    HRESULT STDMETHODCALLTYPE QueryGetData(FORMATETC *queryFormat) override {
        runOnce(query);
        auto type = queryFormat->cfFormat;
        if (files && type == CF_HDROP) return S_OK;
        if (text && type == CF_UNICODETEXT) return S_OK;
        if (marker && type == format(L"Rune.PromisedFiles")) return S_OK;
        if (promise && type == format(L"FileGroupDescriptorW")) return S_OK;
        if (promise && !noContents && type == format(L"FileContents"))
            return queryFormat->lindex == (unspecific ? -1 : 0) ? S_OK : DV_E_LINDEX;
        return DV_E_FORMATETC;
    }
    HRESULT STDMETHODCALLTYPE GetData(FORMATETC *request, STGMEDIUM *medium) override {
        auto result = QueryGetData(request);
        if (FAILED(result)) return result;
        if (request->cfFormat == CF_UNICODETEXT) {
            ++reads;
            const wchar_t sample[] = L"Rune \u03a9 \U0001f680";
            return globalBytes(medium, sample, sizeof(sample));
        }
        if (request->cfFormat == CF_HDROP) {
            struct FileList { DROPFILES header; wchar_t path[32]; };
            FileList list{};
            list.header.pFiles = offsetof(FileList, path);
            list.header.fWide = TRUE;
            wcscpy(list.path, L"C:\\example\\file.txt");
            return globalBytes(medium, &list, sizeof(list));
        }
        if (request->cfFormat == format(L"FileGroupDescriptorW")) {
            FILEGROUPDESCRIPTORW group{};
            group.cItems = 1;
            group.fgd[0].dwFlags = FD_FILESIZE;
            group.fgd[0].nFileSizeLow = 3;
            wcscpy(group.fgd[0].cFileName, L"promise.bin");
            return globalBytes(medium, &group, sizeof(group));
        }
        if (request->cfFormat == format(L"FileContents")) {
            ++writes;
            runOnce(write);
            if (failWrite) return E_FAIL;
            if (!stream) return globalBytes(medium, "abc--padding", 12);
            *medium = {};
            medium->tymed = TYMED_ISTREAM;
            assert(SUCCEEDED(CreateStreamOnHGlobal(nullptr, TRUE, &medium->pstm)));
            assert(SUCCEEDED(medium->pstm->Write("abc", 3, nullptr)));
            LARGE_INTEGER zero{};
            assert(SUCCEEDED(medium->pstm->Seek(zero, STREAM_SEEK_SET, nullptr)));
            return S_OK;
        }
        return DV_E_FORMATETC;
    }
    HRESULT STDMETHODCALLTYPE SetData(FORMATETC *request, STGMEDIUM *medium, BOOL take) override {
        assert(request->cfFormat == format(L"DropDescription") && take);
        assert(medium->tymed == TYMED_HGLOBAL && GlobalSize(medium->hGlobal) >= sizeof(desc));
        memcpy(&desc, GlobalLock(medium->hGlobal), sizeof(desc));
        GlobalUnlock(medium->hGlobal);
        ReleaseStgMedium(medium);
        ++descriptions;
        runOnce(set);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetDataHere(FORMATETC *, STGMEDIUM *) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE GetCanonicalFormatEtc(FORMATETC *, FORMATETC *) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE EnumFormatEtc(DWORD, IEnumFORMATETC **) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE DAdvise(FORMATETC *, DWORD, IAdviseSink *, DWORD *) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE DUnadvise(DWORD) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE EnumDAdvise(IEnumSTATDATA **) override { return E_NOTIMPL; }
};

struct RuneWinWindow {
    HWND hwnd;
    unsigned enters = 0, moves = 0, leaves = 0, drops = 0;
    bool seenText = false;
    unsigned paths = 0, staged = 0;
    DWORD feedback = DROPEFFECT_COPY;
    uint32_t mods = 0;
};
static bool muted;
extern "C" int rune_win_drag_mutes_local_targets() { return muted; }
extern "C" void *rune_win_hwnd(RuneWinWindow *window) { return window->hwnd; }

static bool writePromise(const RuneWinDropOffer *offer) {
    wchar_t tmp[MAX_PATH], path[MAX_PATH];
    assert(GetTempPathW(MAX_PATH, tmp));
    assert(GetTempFileNameW(tmp, L"RDT", 0, path));
    assert(DeleteFileW(path));
    auto destination = reinterpret_cast<const uint16_t *>(path);
    if (!rune_win_drop_write_contents(offer, 0, 1, 1, 3, destination)) {
        assert(GetFileAttributesW(path) == INVALID_FILE_ATTRIBUTES);
        return false;
    }
    HANDLE file = CreateFileW(path, GENERIC_READ, 0, nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    assert(file != INVALID_HANDLE_VALUE);
    char data[16];
    DWORD got = 0;
    assert(ReadFile(file, data, sizeof(data), &got, nullptr));
    assert(got == 3 && memcmp(data, "abc", 3) == 0);
    CloseHandle(file);
    assert(DeleteFileW(path));
    return true;
}

extern "C" int rune_win_drop_offer_event(RuneWinWindow *w, RuneWinEventKind phase, const RuneWinDropOffer *offer,
                                           uint32_t mods, int32_t, int32_t) {
    if (phase == RUNE_WIN_DROP_LEAVE) { ++w->leaves; return 0; }
    assert(rune_win_drop_is_current(offer));
    w->mods = mods;
    if (phase != RUNE_WIN_DROP_OVER) {
        w->seenText = !!offer->has_text;
        w->paths = offer->path_count;
        if (w->paths) {
            assert(w->paths == 1);
            assert(wcscmp(reinterpret_cast<const wchar_t *>(offer->paths[0]), L"C:\\example\\file.txt") == 0);
        }
        if (offer->descriptor_bytes) {
            assert(offer->descriptor_bytes >= sizeof(FILEGROUPDESCRIPTORW));
            if (rune_win_drop_has_contents(offer, 0, 1)) {
                if (phase == RUNE_WIN_DROP_ENTER) ++w->paths;
                else if (writePromise(offer)) { ++w->paths; ++w->staged; }
            }
        }
        if (!rune_win_drop_is_current(offer)) return 0;
        if (!w->seenText && !w->paths) return 0;
    }
    if (phase == RUNE_WIN_DROP_ENTER) {
        ++w->enters;
        assert(!offer->text_length && !offer->selected);
    } else if (phase == RUNE_WIN_DROP_OVER) {
        ++w->moves;
    } else {
        assert(phase == RUNE_WIN_DROP_END && offer->selected);
        ++w->drops;
        if (w->seenText)
            assert(std::wstring(reinterpret_cast<const wchar_t *>(offer->text), offer->text_length) == L"Rune \u03a9 \U0001f680");
        return static_cast<int>(offer->selected);
    }
    if (w->feedback) {
        rune_win_drop_description(offer, static_cast<int32_t>(w->feedback),
                                  reinterpret_cast<const uint16_t *>(L"Add to %1"),
                                  reinterpret_cast<const uint16_t *>(L"Documents"));
    }
    return static_cast<int>(w->feedback);
}

static DWORD enter(RuneWinDropTarget *target, Data &data, DWORD keys = 0) {
    DWORD effect = DROPEFFECT_COPY | DROPEFFECT_MOVE | DROPEFFECT_LINK;
    assert(target->DragEnter(&data, keys, POINTL{40, 50}, &effect) == S_OK);
    return effect;
}
static DWORD over(RuneWinDropTarget *target, DWORD keys = 0, POINTL point = {40, 50}) {
    DWORD effect = DROPEFFECT_COPY | DROPEFFECT_MOVE | DROPEFFECT_LINK;
    assert(target->DragOver(keys, point, &effect) == S_OK);
    return effect;
}
static DWORD commit(RuneWinDropTarget *target, Data &data, DWORD allowed = DROPEFFECT_COPY | DROPEFFECT_MOVE) {
    assert(target->Drop(&data, 0, POINTL{40, 50}, &allowed) == S_OK);
    return allowed;
}

static void ordinary(RuneWinDropTarget *target, RuneWinWindow &w) {
    Data data;
    assert(enter(target, data) == DROPEFFECT_COPY);
    assert(!data.reads && data.descriptions == 1 && data.desc.type == DROPIMAGE_COPY);
    assert(wcscmp(data.desc.szInsert, L"Documents") == 0);
    // Stationary callbacks still track the Shell drag image without waking Rune.
    assert(over(target) == DROPEFFECT_COPY && !w.moves && helperOvers == 1);
    w.feedback = DROPEFFECT_MOVE;
    assert(over(target, MK_CONTROL | MK_SHIFT | 0x20) == DROPEFFECT_MOVE);
    assert(data.desc.type == DROPIMAGE_MOVE && w.moves == 1 && w.mods == 7);
    assert(over(target, MK_CONTROL | MK_SHIFT | 0x20, {45, 50}) == DROPEFFECT_MOVE);
    assert(w.moves == 2 && data.descriptions == 2);
    assert(commit(target, data) == DROPEFFECT_MOVE && data.reads == 1 && w.drops == 1);
    assert(helperDrops == 1 && !helpers && data.desc.type == DROPIMAGE_INVALID);
    data.files = true;
    w.feedback = DROPEFFECT_COPY;
    assert(enter(target, data) == DROPEFFECT_COPY && w.paths == 1 && w.seenText);
    assert(commit(target, data) == DROPEFFECT_COPY && w.drops == 2 && w.seenText && w.paths == 1);
    data.text = false;
    assert(enter(target, data) == DROPEFFECT_COPY && w.paths == 1 && !w.seenText);
    assert(commit(target, data, DROPEFFECT_MOVE) == 0 && w.leaves == 1);
    assert(!helpers && data.desc.type == DROPIMAGE_INVALID);
    assert(enter(target, data) == DROPEFFECT_COPY);
    assert(enter(target, data) == DROPEFFECT_COPY && w.leaves == 2 && helpers == 1);
    target->DragLeave();
    target->DragLeave();
    assert(w.leaves == 3 && data.desc.type == DROPIMAGE_INVALID && !helpers);
    unsigned count = w.enters;
    for (bool unsupported : {false, true}) {
        muted = !unsupported;
        data.files = !unsupported;
        auto prior = helperEnters;
        assert(!enter(target, data) && w.enters == count);
        assert(helpers == 1 && helperEnters == prior + 1 && !lastHelperEffect);
        assert(!over(target, MK_CONTROL) && !lastHelperEffect);
        assert(!commit(target, data) && w.leaves == 3 && !helpers);
    }
    muted = false;
}

static void promised(RuneWinDropTarget *target, RuneWinWindow &w) {
    Data data;
    data.text = false;
    data.promise = true;
    assert(enter(target, data) == DROPEFFECT_COPY && !data.writes);
    assert(!commit(target, data, DROPEFFECT_MOVE) && !data.writes);
    w.feedback = 0;
    assert(!enter(target, data) && !commit(target, data) && !data.writes);
    w.feedback = DROPEFFECT_COPY;
    data.noContents = true;
    assert(!enter(target, data) && !commit(target, data) && !data.writes);
    data.noContents = false;
    data.unspecific = true;
    assert(enter(target, data) == DROPEFFECT_COPY && !data.writes && w.paths == 1);
    assert(commit(target, data) == DROPEFFECT_COPY && data.writes == 1 && w.staged == 1);
    data.unspecific = false;
    data.stream = true;
    assert(enter(target, data) == DROPEFFECT_COPY && data.writes == 1);
    assert(commit(target, data) == DROPEFFECT_COPY && w.staged == 2);
    data.files = true;
    assert(enter(target, data) == DROPEFFECT_COPY && w.paths == 1);
    assert(commit(target, data) == DROPEFFECT_COPY && data.writes == 2 && w.paths == 1);
    data.marker = true; // Deliberate mixed real and promised files.
    assert(enter(target, data) == DROPEFFECT_COPY && w.paths == 2);
    assert(commit(target, data) == DROPEFFECT_COPY && data.writes == 3 && w.paths == 2);
    data.failWrite = true;
    // Partial failure must still deliver the physical path or readable text.
    assert(enter(target, data) == DROPEFFECT_COPY && w.paths == 2);
    assert(commit(target, data) == DROPEFFECT_COPY && w.paths == 1);
    data.files = false;
    data.text = true;
    assert(enter(target, data) == DROPEFFECT_COPY && w.paths == 1);
    assert(commit(target, data) == DROPEFFECT_COPY && !w.paths && w.seenText);
    data.text = false;
    assert(enter(target, data) == DROPEFFECT_COPY && !commit(target, data));
    assert(!helpers);
}

static void nested(RuneWinDropTarget *target, RuneWinWindow &w) {
    Data data, replacement;
    unsigned before = w.enters;
    data.query = [&] { target->DragLeave(); };
    assert(!enter(target, data));
    assert(before == w.enters && !helpers);
    data.query = [&] { assert(enter(target, replacement) == DROPEFFECT_COPY); };
    assert(!enter(target, data) && w.enters == before + 1 && helpers == 1);
    assert(over(target) == DROPEFFECT_COPY);
    target->DragLeave();
    data.set = [&] { target->DragLeave(); };
    assert(!enter(target, data) && !helpers && data.desc.type == DROPIMAGE_INVALID);
    onHelperEnter = [&] { target->DragLeave(); };
    assert(!enter(target, data) && !helpers);
    onHelperEnter = [&] { assert(enter(target, replacement) == DROPEFFECT_COPY); };
    assert(!enter(target, data) && helpers == 1);
    assert(over(target) == DROPEFFECT_COPY);
    onHelperOver = [&] { target->DragLeave(); };
    assert(!over(target, MK_SHIFT) && !helpers);
    assert(!over(target));
    data.text = false;
    data.promise = true;
    before = w.drops;
    assert(enter(target, data) == DROPEFFECT_COPY);
    data.write = [&] { target->DragLeave(); };
    assert(!commit(target, data) && before == w.drops);
    assert(data.writes == 1 && !helpers && data.refs == 1);
    data.query = [] { throw 3; };
    assert(!enter(target, data) && !helpers);
}

static void walk(RuneWinDropTarget *target, RuneWinWindow &w) {
    Data data;
    constexpr unsigned length = 6;
    for (unsigned word = 0; word < (1u << (2 * length)); ++word) {
        bool active = false;
        for (unsigned i = 0; i < length; ++i) {
            switch ((word >> (i * 2)) & 3u) {
            case 0:
                assert(enter(target, data) == DROPEFFECT_COPY);
                active = true;
                break;
            case 1:
                assert(over(target, i & 1 ? MK_SHIFT : MK_CONTROL) == (active ? DROPEFFECT_COPY : 0));
                break;
            case 2:
                assert(commit(target, data) == (active ? DROPEFFECT_COPY : 0));
                active = false;
                break;
            default:
                target->DragLeave();
                active = false;
            }
            assert(helpers == (active ? 1u : 0u));
            assert(data.refs == (active ? 2u : 1u));
            assert((data.desc.type != DROPIMAGE_INVALID) == active);
        }
        target->DragLeave();
        assert(!helpers && data.refs == 1);
    }
}

int main() {
    assert(SUCCEEDED(OleInitialize(nullptr)));
    RuneWinWindow window{};
    window.hwnd = CreateWindowExW(WS_EX_TOOLWINDOW, L"STATIC", L"Rune OLE probe", WS_POPUP,
                                  20, 30, 100, 100, nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
    assert(window.hwnd);
    auto target = rune_win_drop_attach(&window);
    assert(target && !rune_win_drop_attach(&window));
    ordinary(target, window);
    promised(target, window);
    nested(target, window);
    walk(target, window);
    rune_win_drop_detach(target);
    assert(!helpers);
    target = rune_win_drop_attach(&window);
    assert(target);
    Data data;
    data.text = false;
    data.promise = true;
    assert(enter(target, data) == DROPEFFECT_COPY);
    auto before = window.drops;
    data.write = [&] { rune_win_drop_detach(target); };
    assert(!commit(target, data) && window.drops == before);
    assert(!helpers && data.refs == 1);
    assert(helperEnters == helperLeaves + helperDrops);
    DestroyWindow(window.hwnd);
    OleUninitialize();
    printf("Passed 4096 OLE sequences, %u balanced helper sessions and %u staged files.\n",
           helperEnters, window.staged);
}
