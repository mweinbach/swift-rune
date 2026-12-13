#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define COBJMACROS
#include <windows.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shobjidl.h>
#include "services_internal.h"

#define RUNE_PATHS "application/x-rune-windows-file-paths"
static wchar_t *wide(const char *source) {
    if (!source) return NULL;
    int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, source, -1, NULL, 0);
    wchar_t *result = count ? malloc((size_t)count * sizeof(*result)) : NULL;
    if (result && !MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, source, -1, result, count)) {
        free(result); return NULL;
    }
    return result;
}
static char *utf8(const wchar_t *source, int chars, int *count) {
    *count = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, source, chars, NULL, 0, NULL, NULL);
    if (!*count && chars) return NULL;
    char *result = calloc((size_t)*count + 1, 1);
    if (result && *count && !WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, source, chars,
                                                  result, *count, NULL, NULL)) { free(result); return NULL; }
    return result;
}
static UINT clipboard_format(const char *type) {
    if (!strcmp(type, RUNE_PLAIN)) return CF_UNICODETEXT;
    if (!strcmp(type, RUNE_PATHS)) return CF_HDROP;
    if (!strcmp(type, RUNE_RGBA)) return CF_DIBV5;
    if (!strcmp(type, "text/html")) return RegisterClipboardFormatW(L"HTML Format");
    if (!strcmp(type, "text/rtf")) return RegisterClipboardFormatW(L"Rich Text Format");
    if (!strcmp(type, "image/png")) return RegisterClipboardFormatW(L"PNG");
    wchar_t *name = wide(type);
    UINT result = name ? RegisterClipboardFormatW(name) : 0;
    free(name);
    return result;
}
static int open_board(HWND owner) {
    for (int attempt = 0; attempt < 4; ++attempt) {
        if (OpenClipboard(owner)) return 1;
        if (attempt < 3) Sleep(2);
    }
    return 0;
}
static HGLOBAL block(const void *bytes, size_t length, size_t terminator) {
    HGLOBAL handle = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, length + terminator ? length + terminator : 1);
    void *out = handle ? GlobalLock(handle) : NULL;
    if (!out) { if (handle) GlobalFree(handle); return NULL; }
    if (length) memcpy(out, bytes, length);
    GlobalUnlock(handle);
    return handle;
}
/* Input is a list of NUL-delimited UTF-8 file paths; DROPFILES takes a
   double-NUL-terminated UTF-16 list. */
static HGLOBAL files_block(const struct RuneMimeEntry *entry) {
    if (!entry->length || entry->bytes[entry->length - 1] != 0) return NULL;
    int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)entry->bytes,
                                     (int)entry->length, NULL, 0);
    if (!count) return NULL;
    size_t bytes = sizeof(DROPFILES) + ((size_t)count + 1) * sizeof(wchar_t);
    HGLOBAL handle = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, bytes);
    DROPFILES *drop = handle ? GlobalLock(handle) : NULL;
    if (!drop) { if (handle) GlobalFree(handle); return NULL; }
    drop->pFiles = sizeof(*drop);
    drop->fWide = TRUE;
    MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)entry->bytes,
                        (int)entry->length, (wchar_t *)(drop + 1), count);
    GlobalUnlock(handle);
    return handle;
}
/* Internal RGBA entry holds two little-endian UInt32 dimensions followed
   by straight-alpha pixels. CF_DIBV5 is DWORD-aligned BGRA with explicit
   channel masks and a negative height for top-down rows. */
static HGLOBAL dib_block(const struct RuneMimeEntry *entry) {
    if (entry->length < 8 || entry->length > (size_t)RUNE_BITMAP_PIXELS * 4 + 8) return NULL;
    size_t size = RUNE_DIB_V5_HEADER + entry->length - 8;
    HGLOBAL handle = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, size);
    uint8_t *data = handle ? GlobalLock(handle) : NULL;
    int ok = data && rune_dib_encode_v5(entry->bytes, entry->length, data, size);
    if (data) GlobalUnlock(handle);
    if (!ok && handle) GlobalFree(handle);
    return ok ? handle : NULL;
}

static RuneDibStatus copy_dib(RuneMimeData *list, UINT format) {
    HGLOBAL memory = GetClipboardData(format);
    size_t size = memory ? GlobalSize(memory) : 0;
    const uint8_t *data = size && size <= RUNE_DIB_LIMIT ? GlobalLock(memory) : NULL;
    if (!data) return RUNE_DIB_INVALID;
    size_t length;
    uint8_t *rgba;
    RuneDibStatus status = rune_dib_decode(data, size, &rgba, &length);
    GlobalUnlock(memory);
    if (status == RUNE_DIB_DECODED) {
        rune_mime_add(list, RUNE_RGBA, rgba, length);
        free(rgba);
    }
    return status;
}

/* Match ClipboardImage.fromPNG's header and size check before deciding
   whether a registered PNG takes precedence over the DIB. */
static uint32_t big_endian(const uint8_t *p) {
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}
static int valid_png(const struct RuneMimeEntry *png) {
    static const uint8_t signature[] = {137, 80, 78, 71, 13, 10, 26, 10};
    if (!png || png->length < 24 || png->length > 32u * 1024u * 1024u ||
        memcmp(png->bytes, signature, sizeof(signature)) || memcmp(png->bytes + 12, "IHDR", 4)) return 0;
    uint32_t w = big_endian(png->bytes + 16), h = big_endian(png->bytes + 20);
    return w && h && (uint64_t)w * h <= RUNE_BITMAP_PIXELS;
}

static void copy_bitmap(RuneMimeData *list) {
    HBITMAP bitmap = GetClipboardData(CF_BITMAP);
    BITMAP desc;
    if (!bitmap || !GetObjectW(bitmap, sizeof(desc), &desc) || desc.bmWidth <= 0 || desc.bmHeight <= 0) return;
    uint32_t width = (uint32_t)desc.bmWidth, height = (uint32_t)desc.bmHeight;
    uint64_t pixels = (uint64_t)width * height;
    if (pixels > RUNE_BITMAP_PIXELS) return;
    size_t length = (size_t)pixels * 4;
    uint8_t *buffer = malloc(8 + length);
    if (!buffer) return;
    memcpy(buffer, &width, 4); memcpy(buffer + 4, &height, 4);
    BITMAPINFO info = {0};
    info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    info.bmiHeader.biWidth = (LONG)width; info.bmiHeader.biHeight = -(LONG)height;
    info.bmiHeader.biPlanes = 1; info.bmiHeader.biBitCount = 32; info.bmiHeader.biCompression = BI_RGB;
    HDC dc = GetDC(NULL);
    int rows = dc ? GetDIBits(dc, bitmap, 0, height, buffer + 8, &info, DIB_RGB_COLORS) : 0;
    if (dc) ReleaseDC(NULL, dc);
    if (rows == (int)height) {
        for (size_t i = 8; i < 8 + length; i += 4) {
            uint8_t b = buffer[i]; buffer[i] = buffer[i+2]; buffer[i+2] = b;
            /* GDI's BI_RGB fourth channel is reserved. */
            buffer[i+3] = 255;
        }
        rune_mime_add(list, RUNE_RGBA, buffer, length + 8);
    }
    free(buffer);
}
struct Slot { UINT format; HGLOBAL memory; };
struct SizeTag { uint32_t format, length; };
static UINT token_format(void) { return RegisterClipboardFormatW(L"Rune clipboard write identity"); }
static UINT lengths_format(void) { return RegisterClipboardFormatW(L"Rune MIME byte lengths"); }
/* Win32 may round up GlobalAlloc's size; keep exact lengths without wrapping
   the public representation that external applications consume. */
int64_t rune_clipboard_write(const RuneMimeData *list, int concealed) {
    if (!list || !list->count) return -1;
    struct Slot slots[RUNE_CLIPBOARD_TYPES + 5] = {{0}};
    struct SizeTag lengths[RUNE_CLIPBOARD_TYPES] = {{0}};
    GUID token;
    if (FAILED(CoCreateGuid(&token))) return -1;
    size_t n = 0;
    int64_t result = -1;
    HWND temporary = NULL;
    for (size_t i = 0; i < list->count; ++i) {
        const struct RuneMimeEntry *entry = &list->entries[i];
        UINT format = clipboard_format(entry->type);
        HGLOBAL memory = NULL;
        if (format == CF_UNICODETEXT) {
            wchar_t *value = wide((const char *)entry->bytes);
            if (value) { memory = block(value, wcslen(value) * sizeof(*value), sizeof(*value)); free(value); }
        } else if (format == CF_HDROP) {
            memory = files_block(entry);
        } else if (format == CF_DIBV5) {
            memory = dib_block(entry);
        } else if (format) {
            memory = block(entry->bytes, entry->length, 1);
        }
        if (!memory) goto cleanup;
        slots[n] = (struct Slot){format, memory};
        lengths[n++] = (struct SizeTag){format, (uint32_t)entry->length};
    }
    size_t entries = n;
    slots[n++] = (struct Slot){token_format(), block(&token, sizeof(token), 0)};
    slots[n++] = (struct Slot){lengths_format(), block(lengths, entries * sizeof(*lengths), 0)};
    if (concealed) {
        DWORD zero = 0;
        slots[n++] = (struct Slot){RegisterClipboardFormatW(L"CanIncludeInClipboardHistory"), block(&zero, sizeof(zero), 0)};
        slots[n++] = (struct Slot){RegisterClipboardFormatW(L"CanUploadToCloudClipboard"), block(&zero, sizeof(zero), 0)};
        slots[n++] = (struct Slot){RegisterClipboardFormatW(L"ExcludeClipboardContentFromMonitorProcessing"), block(NULL, 0, 1)};
    }
    for (size_t i = 0; i < n; ++i) if (!slots[i].format || !slots[i].memory) goto cleanup;
    HWND owner = GetActiveWindow();
    if (!owner) { temporary = CreateWindowExW(0, L"STATIC", NULL, 0, 0, 0, 0, 0, HWND_MESSAGE, NULL, NULL, NULL); owner = temporary; }
    if (!owner || !open_board(owner)) goto cleanup;
    if (EmptyClipboard()) {
        for (size_t i = 0; i < n; ++i) {
            if (!SetClipboardData(slots[i].format, slots[i].memory)) { EmptyClipboard(); goto close; }
            slots[i].memory = NULL;
        }
        result = GetClipboardSequenceNumber();
    }
close:
    CloseClipboard();
cleanup:
    if (temporary) DestroyWindow(temporary);
    if (result >= 0) {
        /* CloseClipboard may add synthesized formats and advance the Win32
           sequence. Reopen, verify this exact write survived, and take the
           sequence while other writers are excluded. */
        result = -1;
        if (open_board(NULL)) {
            HGLOBAL memory = GetClipboardData(token_format());
            const GUID *stored = memory && GlobalSize(memory) >= sizeof(token) ? GlobalLock(memory) : NULL;
            if (stored) {
                int matches = !memcmp(stored, &token, sizeof(token));
                GlobalUnlock(memory);
                if (matches) {
                    DWORD sequence = GetClipboardSequenceNumber();
                    if (sequence) result = sequence;
                    else if (concealed) EmptyClipboard();
                }
            }
            CloseClipboard();
        }
    }
    for (size_t i = 0; i < n; ++i) if (slots[i].memory) GlobalFree(slots[i].memory);
    return result;
}
static void copy_paths(RuneMimeData *list, HDROP drop) {
    UINT count = DragQueryFileW(drop, 0xffffffff, NULL, 0);
    if (!count || count > 65536) return;
    char *paths = NULL;
    size_t size = 0;
    for (UINT i = 0; i < count; ++i) {
        UINT chars = DragQueryFileW(drop, i, NULL, 0);
        if (!chars || chars > 32767) goto done;
        wchar_t *name = calloc((size_t)chars + 1, sizeof(*name));
        if (!name) goto done;
        UINT read = DragQueryFileW(drop, i, name, chars + 1);
        int bytes = 0;
        char *path = read ? utf8(name, (int)read, &bytes) : NULL;
        free(name);
        if (!path || (size_t)bytes + 1 > RUNE_CLIPBOARD_LIMIT - size) { free(path); goto done; }
        char *next = realloc(paths, size + (size_t)bytes + 1);
        if (!next) { free(path); goto done; }
        paths = next;
        memcpy(paths + size, path, (size_t)bytes + 1);
        size += (size_t)bytes + 1;
        free(path);
    }
    rune_mime_add(list, RUNE_PATHS, (const uint8_t *)paths, size);
done:
    free(paths);
}
RuneMimeData *rune_clipboard_read(void) {
    RuneMimeData *list = rune_mime_create();
    if (!list || !open_board(NULL)) return list;
    UINT size_fmt = lengths_format();
    HGLOBAL sizes_handle = GetClipboardData(size_fmt);
    const struct SizeTag *sizes = sizes_handle ? GlobalLock(sizes_handle) : NULL;
    size_t nsizes = sizes ? GlobalSize(sizes_handle) / sizeof(*sizes) : 0;
    if (nsizes > RUNE_CLIPBOARD_TYPES) nsizes = 0;
    /* CF_UNICODETEXT may be synthesized from an ANSI source. Request it even
       when it was not one of the originally advertised formats. */
    HGLOBAL text = GetClipboardData(CF_UNICODETEXT);
    const wchar_t *wtext = text ? GlobalLock(text) : NULL;
    if (wtext) {
        size_t capacity = GlobalSize(text) / sizeof(*wtext);
        if (capacity <= RUNE_CLIPBOARD_LIMIT / sizeof(*wtext)) {
            size_t chars = 0;
            while (chars < capacity && wtext[chars]) ++chars;
            int count = 0;
            char *value = utf8(wtext, (int)chars, &count);
            if (value) { rune_mime_add(list, RUNE_PLAIN, (uint8_t *)value, count); free(value); }
        }
        GlobalUnlock(text);
    }
    HDROP drop = GetClipboardData(CF_HDROP);
    if (drop) copy_paths(list, drop);
    UINT format = 0;
    while ((format = EnumClipboardFormats(format)) && list->count < RUNE_CLIPBOARD_TYPES) {
        if (format < 0xc000 || format == size_fmt) continue;
        wchar_t name[256];
        int length = GetClipboardFormatNameW(format, name, 256);
        if (!length) continue;
        int bytes = 0;
        char *type = utf8(name, length, &bytes);
        if (!type) continue;
        const char *mime = type;
        if (!strcmp(type, RUNE_RGBA) || !strcmp(type, RUNE_PATHS)) { free(type); continue; }
        if (!strcmp(type, "HTML Format")) mime = "text/html";
        else if (!strcmp(type, "Rich Text Format")) mime = "text/rtf";
        else if (!strcmp(type, "PNG")) mime = "image/png";
        else if (!strcmp(type, "ExcludeClipboardContentFromMonitorProcessing")) mime = RUNE_CONCEALED;
        else if (!strchr(type, '/') && strcmp(type, RUNE_CONCEALED) &&
                 strcmp(type, "UniformResourceLocatorW") && strcmp(type, "UniformResourceLocator")) {
            free(type);
            continue;
        }
        HGLOBAL memory = GetClipboardData(format);
        size_t size = memory ? GlobalSize(memory) : 0;
        if (size <= RUNE_CLIPBOARD_LIMIT && memory && !rune_mime_find(list, mime)) {
            const uint8_t *data = GlobalLock(memory);
            if (data) {
                for (size_t j = 0; j < nsizes; ++j)
                    if (sizes[j].format == format && sizes[j].length <= size) { size = sizes[j].length; break; }
                if (!strncmp(mime, "text/", 5)) {
                    const uint8_t *end = memchr(data, 0, size);
                    if (end) size = (size_t)(end - data);
                }
                rune_mime_add(list, mime, data, size);
                GlobalUnlock(memory);
            }
        }
        free(type);
    }
    const struct RuneMimeEntry *png = rune_mime_find(list, "image/png");
    if (!valid_png(png)) {
        int has_v5 = IsClipboardFormatAvailable(CF_DIBV5);
        int has_dib = IsClipboardFormatAvailable(CF_DIB);
        RuneDibStatus first = has_v5 ? copy_dib(list, CF_DIBV5) : RUNE_DIB_INVALID;
        if (first != RUNE_DIB_DECODED) {
            RuneDibStatus second = has_dib ? copy_dib(list, CF_DIB) : RUNE_DIB_INVALID;
            /* A corrupt or oversized image must never reach GetDIBits. */
            if (!png && second != RUNE_DIB_DECODED &&
                ((!has_v5 && !has_dib) || first == RUNE_DIB_UNSUPPORTED ||
                 (!has_v5 && second == RUNE_DIB_UNSUPPORTED))) copy_bitmap(list);
        }
    }
    if (sizes) GlobalUnlock(sizes_handle);
    CloseClipboard();
    return list;
}
int64_t rune_clipboard_revision(void) {
    DWORD sequence = GetClipboardSequenceNumber();
    return sequence ? (int64_t)sequence : -1;
}
int rune_clipboard_clear(int64_t expected) {
    if (expected == 0) return 0;
    if (!open_board(NULL)) return 0;
    int cleared = (expected < 0 || (int64_t)GetClipboardSequenceNumber() == expected) && EmptyClipboard();
    CloseClipboard();
    return cleared;
}
int rune_desktop_open_url(const char *url) {
    wchar_t *link = wide(url);
    if (!link) return 0;
    INT_PTR result = (INT_PTR)ShellExecuteW(GetActiveWindow(), L"open", link, NULL, NULL, SW_SHOWNORMAL);
    free(link);
    return result > 32;
}
static HRESULT add_item(RuneDesktopPicker *picker, IShellItem *item) {
    wchar_t *path = NULL;
    HRESULT hr = IShellItem_GetDisplayName(item, SIGDN_FILESYSPATH, &path);
    if (SUCCEEDED(hr)) {
        int count;
        char *name = utf8(path, -1, &count);
        if (!name || !rune_picker_add_path(picker, name)) hr = E_OUTOFMEMORY;
        free(name);
        CoTaskMemFree(path);
    }
    return hr;
}
void rune_picker_parent(RuneDesktopPicker *picker, uintptr_t hwnd) {
    if (picker) { picker->parent = hwnd; picker->standalone = 0; }
}
void rune_picker_standalone(RuneDesktopPicker *picker) {
    if (picker) { picker->parent = 0; picker->standalone = 1; }
}
uint32_t rune_picker_thread_id(void) { return GetCurrentThreadId(); }
static BOOL CALLBACK close_visible_picker(HWND hwnd, LPARAM data) {
    DWORD process = 0;
    if (GetWindowThreadProcessId(hwnd, &process) && process == GetCurrentProcessId() &&
        IsWindowVisible(hwnd) && PostMessageW(hwnd, WM_CLOSE, 0, 0)) *(int *)data = 1;
    return TRUE;
}
int rune_picker_close_dialogs(uint32_t thread_id) {
    int posted = 0;
    if (thread_id) EnumThreadWindows(thread_id, close_visible_picker, (LPARAM)&posted);
    return posted;
}

int rune_picker_show(RuneDesktopPicker *picker, int save, int folders, int multiple,
                     const char *title, const char *directory, const char *filename) {
    if (!picker) return -1;
    picker->selected_filter = 0;
    HRESULT hr = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
    if (FAILED(hr)) return -1;
    IFileDialog *dialog = NULL;
    IShellItem *item = NULL;
    IFileOpenDialog *open = NULL;
    IShellItemArray *items = NULL;
    const size_t count = folders ? 0 : picker->filters->count;
    COMDLG_FILTERSPEC *filters = count ? calloc(count, sizeof(*filters)) : NULL;
    wchar_t *wide_title = wide(title), *wide_dir = wide(directory), *wide_name = wide(filename);
    wchar_t *confirm = wide(picker->confirm_label), *name_field = wide(picker->name_field_label);
    if ((picker->confirm_label && !confirm) || (picker->name_field_label && !name_field)) {
        hr = E_OUTOFMEMORY;
        goto done;
    }
    hr = CoCreateInstance(save ? &CLSID_FileSaveDialog : &CLSID_FileOpenDialog, NULL,
                          CLSCTX_INPROC_SERVER, &IID_IFileDialog, (void **)&dialog);
    if (FAILED(hr)) goto done;
    FILEOPENDIALOGOPTIONS flags;
    hr = IFileDialog_GetOptions(dialog, &flags);
    if (FAILED(hr)) goto done;
    flags |= FOS_FORCEFILESYSTEM | FOS_NOCHANGEDIR;
    if (folders) flags |= FOS_PICKFOLDERS;
    if (multiple && !save && !folders) flags |= FOS_ALLOWMULTISELECT;
    // `FileDialogOptions.addToRecent == false` keeps the choice out of Recent files (bf6dd2573).
    if (picker->dont_add_to_recent) flags |= FOS_DONTADDTORECENT;
    else flags &= ~FOS_DONTADDTORECENT;
    hr = IFileDialog_SetOptions(dialog, flags);
    if (FAILED(hr)) goto done;
    if (wide_title && *wide_title) IFileDialog_SetTitle(dialog, wide_title);
    if (confirm && FAILED(hr = IFileDialog_SetOkButtonLabel(dialog, confirm))) goto done;
    if (name_field && FAILED(hr = IFileDialog_SetFileNameLabel(dialog, name_field))) goto done;
    if (wide_name && *wide_name && !folders) IFileDialog_SetFileName(dialog, wide_name);
    if (wide_dir && *wide_dir) {
        IShellItem *folder = NULL;
        if (SUCCEEDED(SHCreateItemFromParsingName(wide_dir, NULL, &IID_IShellItem, (void **)&folder))) {
            IFileDialog_SetFolder(dialog, folder);
            IShellItem_Release(folder);
        }
    }
    if (count) {
        if (!filters) { hr = E_OUTOFMEMORY; goto done; }
        for (size_t i = 0; i < count; ++i) {
            filters[i].pszName = wide(picker->filters->entries[i].type);
            filters[i].pszSpec = wide((const char *)picker->filters->entries[i].bytes);
            if (!filters[i].pszName || !filters[i].pszSpec) { hr = E_OUTOFMEMORY; goto done; }
        }
        hr = IFileDialog_SetFileTypes(dialog, (UINT)count, filters);
        if (FAILED(hr)) goto done;
        hr = IFileDialog_SetFileTypeIndex(dialog, 1);
        if (FAILED(hr)) goto done;
    }
    if (save && picker->default_extension) {
        wchar_t *extension = wide(picker->default_extension);
        if (extension) {
            hr = IFileDialog_SetDefaultExtension(dialog, extension);
            free(extension);
            if (FAILED(hr)) goto done;
        }
    }
    HWND owner = picker->standalone ? NULL : (picker->parent ? (HWND)picker->parent : GetActiveWindow());
    if (picker->parent) {
        DWORD process = 0;
        if (!GetWindowThreadProcessId(owner, &process) || process != GetCurrentProcessId()) {
            hr = HRESULT_FROM_WIN32(ERROR_CANCELLED);
            goto done;
        }
    }
    hr = IFileDialog_Show(dialog, owner);
    if (FAILED(hr)) goto done;
    if (save && count) {
        UINT index = 0;
        if (SUCCEEDED(IFileDialog_GetFileTypeIndex(dialog, &index)) && index <= count)
            picker->selected_filter = index;
    }
    if (multiple && !save && !folders) {
        hr = IFileDialog_QueryInterface(dialog, &IID_IFileOpenDialog, (void **)&open);
        if (FAILED(hr)) goto done;
        hr = IFileOpenDialog_GetResults(open, &items);
        if (FAILED(hr)) goto done;
        DWORD n = 0;
        hr = IShellItemArray_GetCount(items, &n);
        for (DWORD i = 0; SUCCEEDED(hr) && i < n; ++i) {
            hr = IShellItemArray_GetItemAt(items, i, &item);
            if (SUCCEEDED(hr)) { hr = add_item(picker, item); IShellItem_Release(item); item = NULL; }
        }
    } else {
        hr = IFileDialog_GetResult(dialog, &item);
        if (SUCCEEDED(hr)) hr = add_item(picker, item);
    }
done:
    if (item) IShellItem_Release(item);
    if (items) IShellItemArray_Release(items);
    if (open) IFileOpenDialog_Release(open);
    if (dialog) IFileDialog_Release(dialog);
    if (filters) for (size_t i = 0; i < count; ++i) {
        free((void *)filters[i].pszName); free((void *)filters[i].pszSpec);
    }
    free(filters); free(wide_title); free(wide_dir); free(wide_name);
    free(confirm); free(name_field);
    CoUninitialize();
    return hr == HRESULT_FROM_WIN32(ERROR_CANCELLED) ? 0 : SUCCEEDED(hr) && picker->count ? 1 : -1;
}
#endif
