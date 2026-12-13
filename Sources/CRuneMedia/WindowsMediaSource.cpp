#ifdef _WIN32
#define NOMINMAX
#include "WindowsMediaSource.h"
#include <wrl/client.h>
#include <mferror.h>
#include <algorithm>
#include <atomic>
#include <limits>
#include <mutex>
#include <new>

namespace rune_mf {
using Microsoft::WRL::ComPtr;
namespace {

// Keep caller state intact. The byte count belongs to the result's object.
constexpr GUID asyncBytes = {0x6d3b29a4, 0x57c1, 0x4f0e, {0x8c, 0x2a, 0x9c, 0x6e, 0x5f, 0x0a, 0x1d, 0x43}};

class ByteStream final : public IMFByteStream {
    std::atomic<ULONG> refs{1};
    const RuneMediaByteSource source;
    std::mutex lock;
    QWORD cursor = 0;
    ~ByteStream() { source.release(source.context); }
public:
    explicit ByteStream(const RuneMediaByteSource &provider) : source(provider) { source.retain(source.context); }

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (iid != IID_IUnknown && iid != __uuidof(IMFByteStream)) return E_NOINTERFACE;
        *out = static_cast<IMFByteStream *>(this);
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return refs.fetch_add(1, std::memory_order_relaxed) + 1; }
    ULONG STDMETHODCALLTYPE Release() override {
        const ULONG remaining = refs.fetch_sub(1, std::memory_order_acq_rel) - 1;
        if (!remaining) delete this;
        return remaining;
    }
    HRESULT STDMETHODCALLTYPE GetCapabilities(DWORD *flags) override {
        if (!flags) return E_POINTER;
        *flags = MFBYTESTREAM_IS_READABLE | MFBYTESTREAM_IS_SEEKABLE;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetLength(QWORD *length) override {
        if (!length) return E_POINTER;
        *length = source.length;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE SetLength(QWORD) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE GetCurrentPosition(QWORD *position) override {
        if (!position) return E_POINTER;
        std::lock_guard<std::mutex> guard(lock);
        *position = cursor;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE SetCurrentPosition(QWORD position) override {
        std::lock_guard<std::mutex> guard(lock);
        cursor = std::min<QWORD>(position, source.length);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE IsEndOfStream(BOOL *end) override {
        if (!end) return E_POINTER;
        std::lock_guard<std::mutex> guard(lock);
        *end = cursor >= source.length;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE Read(BYTE *bytes, ULONG count, ULONG *read) override {
        if (read) *read = 0;
        if (!count) return S_OK;
        if (!bytes) return E_POINTER;
        std::lock_guard<std::mutex> guard(lock);
        const size_t capacity = static_cast<size_t>(std::min<QWORD>(source.length - cursor, count));
        if (!capacity) return S_OK;
        const int64_t n = source.read_at(source.context, cursor, bytes, capacity);
        if (n < 0 || uint64_t(n) > capacity) return E_FAIL;
        cursor += n;
        if (read) *read = static_cast<ULONG>(n);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE BeginRead(BYTE *bytes, ULONG count, IMFAsyncCallback *callback, IUnknown *state) override {
        if (!callback) return E_POINTER;
        ULONG n = 0;
        HRESULT hr = Read(bytes, count, &n);
        ComPtr<IMFAttributes> object;
        ComPtr<IMFAsyncResult> result;
        if (SUCCEEDED(hr)) hr = api().attributes(&object, 1);
        if (SUCCEEDED(hr)) hr = object->SetUINT32(asyncBytes, n);
        if (SUCCEEDED(hr)) hr = api().result(object.Get(), callback, state, &result);
        // Read has released the cursor lock before any callback can re-enter.
        if (SUCCEEDED(hr)) hr = api().invoke(result.Get());
        return hr;
    }
    HRESULT STDMETHODCALLTYPE EndRead(IMFAsyncResult *result, ULONG *read) override {
        if (!result || !read) return E_POINTER;
        *read = 0;
        ComPtr<IUnknown> object;
        ComPtr<IMFAttributes> attrs;
        UINT32 count = 0;
        HRESULT hr = result->GetStatus();
        if (SUCCEEDED(hr)) hr = result->GetObject(&object);
        if (SUCCEEDED(hr)) hr = object.As(&attrs);
        if (SUCCEEDED(hr)) hr = attrs->GetUINT32(asyncBytes, &count);
        if (SUCCEEDED(hr)) *read = count;
        return hr;
    }
    HRESULT STDMETHODCALLTYPE Seek(MFBYTESTREAM_SEEK_ORIGIN origin, LONGLONG offset, DWORD, QWORD *result) override {
        if (origin != msoBegin && origin != msoCurrent) return E_INVALIDARG;
        std::lock_guard<std::mutex> guard(lock);
        const QWORD limit = std::min<QWORD>(source.length, INT64_MAX);
        const QWORD base = origin == msoBegin ? 0 : std::min(cursor, limit);
        // Unsigned subtraction handles INT64_MIN without negating a signed minimum.
        cursor = offset >= 0 ? base + std::min<QWORD>(offset, limit - base)
                             : base - std::min<QWORD>(QWORD(0) - QWORD(offset), base);
        if (result) *result = cursor;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE Write(const BYTE *, ULONG, ULONG *) override { return E_ACCESSDENIED; }
    HRESULT STDMETHODCALLTYPE BeginWrite(const BYTE *, ULONG, IMFAsyncCallback *, IUnknown *) override { return E_ACCESSDENIED; }
    HRESULT STDMETHODCALLTYPE EndWrite(IMFAsyncResult *, ULONG *) override { return E_ACCESSDENIED; }
    HRESULT STDMETHODCALLTYPE Flush() override { return S_OK; }
    HRESULT STDMETHODCALLTYPE Close() override { return S_OK; }
};

} // namespace

HRESULT Target::init(const char *uri, const char *extension, const RuneMediaByteSource *stream) {
    if (!uri || location) return E_INVALIDARG;
    int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, uri, -1, nullptr, 0);
    if (count <= 1) return E_INVALIDARG;
    location.reset(new(std::nothrow) wchar_t[count]);
    if (!location) return E_OUTOFMEMORY;
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, uri, -1, location.get(), count)) return E_INVALIDARG;
    if (extension && extension[0]) {
        const wchar_t *prefix = stream ? L"stream." : L"local.";
        size_t i = 0;
        while (*prefix) hint[i++] = *prefix++;
        for (const char *p = extension; *p; ++p) {
            if (i + 1 >= sizeof(hint) / sizeof(hint[0])) return E_INVALIDARG;
            if (*p >= 'a' && *p <= 'z') hint[i++] = *p;
            else if (*p >= '0' && *p <= '9') hint[i++] = *p;
            else return E_INVALIDARG;
        }
    }
    if (stream) {
        if (!hint[0] || !stream->read_at || !stream->retain || !stream->release) return E_INVALIDARG;
        provider = *stream;
        provider.retain(provider.context);
    }
    return S_OK;
}

HRESULT Target::resolve(IMFMediaSource **source) const {
    if (!api().resolver || !api().reader || !api().file || !api().result || !api().invoke) return E_NOINTERFACE;
    ComPtr<IMFSourceResolver> resolver;
    HRESULT hr = api().resolver(&resolver);
    if (FAILED(hr)) return hr;
    MF_OBJECT_TYPE kind = MF_OBJECT_INVALID;
    ComPtr<IUnknown> object;
    if (hint[0]) {
        ComPtr<IMFByteStream> bytes;
        if (provider.read_at) {
            bytes.Attach(new(std::nothrow) ByteStream(provider));
            if (!bytes) return E_OUTOFMEMORY;
        } else {
            hr = api().file(MF_ACCESSMODE_READ, MF_OPENMODE_FAIL_IF_NOT_EXIST, MF_FILEFLAGS_NONE, location.get(), &bytes);
            if (FAILED(hr)) return hr;
        }
        // MinGW omits the SDK's MF_RESOLUTION_DISABLE_LOCAL_PLUGINS constant.
        constexpr DWORD disableLocalPlugins = 0x40;
        const DWORD flags = MF_RESOLUTION_MEDIASOURCE | MF_RESOLUTION_READ | disableLocalPlugins;
        hr = resolver->CreateObjectFromByteStream(bytes.Get(), hint, flags, nullptr, &kind, &object);
    } else {
        const DWORD flags = MF_RESOLUTION_MEDIASOURCE | MF_RESOLUTION_CONTENT_DOES_NOT_HAVE_TO_MATCH_EXTENSION_OR_MIME_TYPE;
        hr = resolver->CreateObjectFromURL(location.get(), flags, nullptr, &kind, &object);
    }
    if (FAILED(hr)) return hr;
    if (kind != MF_OBJECT_MEDIASOURCE || !object) return MF_E_UNSUPPORTED_BYTESTREAM_TYPE;
    return object.CopyTo(source);
}

HRESULT Target::open(IMFAttributes *options, IMFSourceReader **reader) const {
    ComPtr<IMFMediaSource> source;
    HRESULT hr = resolve(&source);
    if (FAILED(hr)) return hr;
    // The default source reader shuts the source down when released.
    hr = api().reader(source.Get(), options, reader);
    if (FAILED(hr)) source->Shutdown();
    return hr;
}

} // namespace rune_mf
#endif
