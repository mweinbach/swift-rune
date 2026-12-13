#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <d3d11_4.h>
#include <d3d12.h>
#include <dxgi1_2.h>
#include <wrl/client.h>
#include "LazyGL.h"
#include <mutex>
#include <new>
#include <cstdio>
#include <cstring>
#include "include/CRuneWin32.h"
#include "D3DTextureBlit.h"
#include "SharedTextureInternal.hpp"
#include "AdapterPicker.hpp"
#include "DXGIFactory.hpp"
#include "SystemLibrary.hpp"
#include "D3D12Removal.hpp"

using Microsoft::WRL::ComPtr;

struct RuneWinSharedFrame {
    uint64_t owner = 0;
    ComPtr<ID3D11Device> device;
    ComPtr<ID3D11DeviceContext> context;
    ComPtr<ID3D11Texture2D> image;
    D3D11_TEXTURE2D_DESC desc{};
    ComPtr<ID3D11Query> done;
};

namespace {
std::mutex deviceLock;
HMONITOR windowMonitor;
LUID windowLuid{};
bool hasWindowLuid;
ComPtr<IDXGIAdapter1> adapter;
ComPtr<ID3D11Device1> device;
ComPtr<ID3D11DeviceContext> context;
ComPtr<ID3D12Device> handleOpener;
RuneD3D12Removal openerRemoval;
struct IdleCopy {
    uint64_t owner = 0;
    D3D11_TEXTURE2D_DESC desc{};
    ComPtr<ID3D11Texture2D> texture;
};
constexpr size_t copySlots = 8;
constexpr size_t copyBudget = 256u << 20;
IdleCopy idleCopies[copySlots];
size_t nextCopy = 0, idleBytes = 0;

template<typename T> T entry(const wchar_t *library, const char *name) {
    HMODULE module = RuneSystemLibrary::load(library);
    return module ? reinterpret_cast<T>(GetProcAddress(module, name)) : nullptr;
}

int fail(char *message, size_t capacity, const char *operation, HRESULT hr) {
    if (message && capacity) std::snprintf(message, capacity, "%s (HRESULT 0x%08lx)", operation, (unsigned long)hr);
    return 0;
}

template<typename T> T glProc(const char *name) {
    return reinterpret_cast<T>(rune_win_gl_proc(name));
}

bool hasGLExtension(const char *name) {
    auto getString = glProc<const GLubyte *(APIENTRY *)(GLenum, GLuint)>("glGetStringi");
    if (!getString) return false;
    GLint count = 0;
    rune_lazy_glGetIntegerv(0x821D /* NUM_EXTENSIONS */, &count);
    for (GLint i = 0; i < count; ++i) {
        const auto value = reinterpret_cast<const char *>(getString(GL_EXTENSIONS, i));
        if (value && !std::strcmp(value, name)) return true;
    }
    return false;
}

void forgetDevice() {
    for (auto &slot : idleCopies) slot.texture.Reset();
    nextCopy = 0;
    idleBytes = 0;
    context.Reset();
    device.Reset();
    openerRemoval.watch(nullptr);
    handleOpener.Reset();
    adapter.Reset();
}

// The D3D12 runtime has one device per adapter in this process. Release
// the last handle opener (and its fence) before another window or decoder
// asks for the adapter, even if the window stayed on the same monitor.
// Called with deviceLock held, outside the hot producer-fence polling path.
void releaseRemovedDevice() {
    if (device && FAILED(device->GetDeviceRemovedReason())) {
        forgetDevice();
    } else if (handleOpener && (openerRemoval.removed() || FAILED(handleOpener->GetDeviceRemovedReason()))) {
        openerRemoval.watch(nullptr);
        handleOpener.Reset();
    }
}

HRESULT selectAdapter() {
    if (adapter && device && SUCCEEDED(device->GetDeviceRemovedReason())) return S_OK;
    if (adapter && !device) {
        ComPtr<IDXGIFactory1> selected;
        if (SUCCEEDED(adapter->GetParent(IID_PPV_ARGS(&selected))) && selected && selected->IsCurrent()) return S_OK;
    }
    forgetDevice();
    ComPtr<IDXGIFactory1> factory;
    HRESULT hr = RuneDXGIFactory::current(factory);
    if (FAILED(hr)) return hr;
    bool presented = windowMonitor != nullptr;
    const char *reason = nullptr;
    return RuneAdapterPicker::choose(factory.Get(), hasWindowLuid ? &windowLuid : nullptr, presented, adapter, reason, windowMonitor);
}

HRESULT getDevice() {
    HRESULT hr = selectAdapter();
    if (FAILED(hr) || device) return hr;
    static const auto create = entry<decltype(&D3D11CreateDevice)>(L"d3d11.dll", "D3D11CreateDevice");
    if (!create) return E_NOINTERFACE;
    ComPtr<ID3D11Device> base;
    hr = create(adapter.Get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                nullptr, 0, D3D11_SDK_VERSION, &base, nullptr, &context);
    if (SUCCEEDED(hr)) {
        hr = base.As(&device);
        // In addition to Rune's queue lock the WGL driver may enter this device from its own worker.
        ComPtr<ID3D11Multithread> multithread;
        if (SUCCEEDED(base.As(&multithread))) multithread->SetMultithreadProtected(TRUE);
    }
    return hr;
}

HRESULT openFence(const uint16_t *name, RuneWinSharedHandle *shared, ID3D11Fence **result) {
    ComPtr<ID3D11Device5> dev5;
    HRESULT hr = device.As(&dev5);
    if (FAILED(hr)) return hr;
    if (shared) {
        shared->setDevice(device.Get());
        if (!shared->fence) {
            hr = shared->name ? openFence(shared->name, nullptr, &shared->fence)
                              : dev5->OpenSharedFence(shared->value, IID_PPV_ARGS(&shared->fence));
            if (FAILED(hr)) return hr;
        }
        return shared->fence.CopyTo(result);
    }
    if (!name || !*name) return E_INVALIDARG;
    if (openerRemoval.removed()) {
        openerRemoval.watch(nullptr);
        handleOpener.Reset();
    }
    if (!handleOpener) {
        static const auto create = entry<decltype(&D3D12CreateDevice)>(L"d3d12.dll", "D3D12CreateDevice");
        if (!create) return E_NOINTERFACE;
        hr = create(adapter.Get(), D3D_FEATURE_LEVEL_11_0, IID_PPV_ARGS(&handleOpener));
        if (FAILED(hr)) return hr;
        openerRemoval.watch(handleOpener.Get());
    }
    HANDLE handle = nullptr;
    hr = handleOpener->OpenSharedHandleByName(reinterpret_cast<const wchar_t *>(name), GENERIC_ALL, &handle);
    if (FAILED(hr)) return hr;
    hr = dev5->OpenSharedFence(handle, IID_PPV_ARGS(result));
    CloseHandle(handle);
    return hr;
}

HRESULT openTexture(const RuneWinTextureRequest &req, ID3D11Texture2D **result) {
    if (auto shared = req.handle) {
        shared->setDevice(device.Get());
        if (!shared->texture) {
            HRESULT hr = shared->name
                ? device->OpenSharedResourceByName(reinterpret_cast<const wchar_t *>(shared->name),
                                                   DXGI_SHARED_RESOURCE_READ, IID_PPV_ARGS(&shared->texture))
                : device->OpenSharedResource1(shared->value, IID_PPV_ARGS(&shared->texture));
            if (FAILED(hr)) return hr;
        }
        return shared->texture.CopyTo(result);
    }
    if (!req.name || !*req.name) return E_INVALIDARG;
    return device->OpenSharedResourceByName(reinterpret_cast<const wchar_t *>(req.name),
                                             DXGI_SHARED_RESOURCE_READ, IID_PPV_ARGS(result));
}

size_t rowBytes(const D3D11_TEXTURE2D_DESC &desc) {
    unsigned bytes = desc.Format == DXGI_FORMAT_R16G16B16A16_FLOAT ? 8u :
                     desc.Format == DXGI_FORMAT_NV12 ? 1u :
                     desc.Format == DXGI_FORMAT_P010 ? 2u : 4u;
    return (size_t)desc.Width * bytes;
}

size_t logicalBytes(const D3D11_TEXTURE2D_DESC &desc) {
    const size_t bytes = rowBytes(desc) * desc.Height;
    return rune_win_shared_planar(desc.Format) ? bytes + bytes / 2 : bytes;
}

HRESULT allocateCopy(const D3D11_TEXTURE2D_DESC &desc, ID3D11Texture2D **result) {
    for (auto &slot : idleCopies) {
        if (slot.texture && slot.desc.Width == desc.Width && slot.desc.Height == desc.Height &&
            slot.desc.Format == desc.Format && slot.desc.Usage == desc.Usage && slot.desc.BindFlags == desc.BindFlags) {
            idleBytes -= logicalBytes(slot.desc);
            *result = slot.texture.Detach();
            return S_OK;
        }
    }
    return device->CreateTexture2D(&desc, nullptr, result);
}

void recycleCopy(RuneWinSharedFrame &frame) {
    if (!frame.image || !device || frame.context.Get() != context.Get()) return;
    size_t bytes = logicalBytes(frame.desc);
    if (bytes > copyBudget) return;
    for (auto &slot : idleCopies) {
        if (idleBytes <= copyBudget - bytes) break;
        if (slot.texture) {
            idleBytes -= logicalBytes(slot.desc);
            slot.texture.Reset();
        }
    }
    auto &slot = idleCopies[nextCopy++ % copySlots];
    if (slot.texture) idleBytes -= logicalBytes(slot.desc);
    slot.owner = frame.owner;
    slot.texture = frame.image;
    slot.desc = frame.desc;
    idleBytes += bytes;
}

HRESULT copySource(const RuneWinTextureRequest &req, RuneWinSharedFrame &frame,
                   bool gpuCopy, const char *&operation) {
    ComPtr<ID3D11Texture2D> source;
    operation = "open shared D3D texture";
    HRESULT hr = openTexture(req, &source);
    if (FAILED(hr)) return hr;
    D3D11_TEXTURE2D_DESC desc{};
    source->GetDesc(&desc);
    if (desc.Width != req.width || desc.Height != req.height || desc.Format != (DXGI_FORMAT)req.dxgi_format ||
        req.array_slice >= desc.ArraySize || desc.MipLevels != 1 || desc.SampleDesc.Count != 1) {
        operation = "shared texture size, format, array slice, mip count or sample count does not match";
        return E_INVALIDARG;
    }
    const bool keyed = (desc.MiscFlags & D3D11_RESOURCE_MISC_SHARED_KEYEDMUTEX) != 0;
    desc.MiscFlags = 0;
    desc.ArraySize = 1;
    desc.Usage = gpuCopy ? D3D11_USAGE_DEFAULT : D3D11_USAGE_STAGING;
    desc.BindFlags = gpuCopy ? D3D11_BIND_SHADER_RESOURCE : 0;
    if (gpuCopy && !rune_win_shared_planar(desc.Format)) desc.BindFlags |= D3D11_BIND_RENDER_TARGET;
    desc.CPUAccessFlags = gpuCopy ? 0 : D3D11_CPU_ACCESS_READ;
    operation = "allocate owned D3D frame";
    hr = allocateCopy(desc, &frame.image);
    if (FAILED(hr) && gpuCopy) {
        // Video drivers need not expose shader-resource views of YUV.
        // The uploader can copy an unbound resource into a staging view.
        desc.BindFlags = 0;
        hr = allocateCopy(desc, &frame.image);
    }
    if (FAILED(hr)) return hr;
    D3D11_QUERY_DESC query{D3D11_QUERY_EVENT, 0};
    operation = "allocate D3D copy completion query";
    hr = device->CreateQuery(&query, &frame.done);
    if (FAILED(hr)) return hr;
    ComPtr<IDXGIKeyedMutex> mutex;
    if (keyed) {
        operation = "acquire shared texture at key zero";
        hr = source.As(&mutex);
        if (FAILED(hr)) return hr;
        hr = mutex->AcquireSync(0, 0);
        if (hr != S_OK) return FAILED(hr) ? hr : HRESULT_FROM_WIN32(hr);
    }
    context->CopySubresourceRegion(frame.image.Get(), 0, 0, 0, 0, source.Get(), req.array_slice, nullptr);
    context->End(frame.done.Get());
    frame.desc = desc;
    frame.context = context;
    frame.device = device;
    if (mutex) {
        operation = "release shared texture at key zero";
        hr = mutex->ReleaseSync(0);
        if (FAILED(hr)) return hr;
    }
    return S_OK;
}

struct CopyCompletion {
    ComPtr<ID3D11DeviceContext> queue;
    ComPtr<ID3D11Query> done;
    void *owner;
    RuneWinSharedRelease release;
};

bool ready(ID3D11DeviceContext *queue, ID3D11Query *done) {
    if (!queue || !done) return true;
    std::lock_guard<std::mutex> guard(deviceLock);
    return queue->GetData(done, nullptr, 0, D3D11_ASYNC_GETDATA_DONOTFLUSH) != S_FALSE;
}

DWORD WINAPI finishCopy(void *pointer) {
    auto *item = static_cast<CopyCompletion *>(pointer);
    while (!ready(item->queue.Get(), item->done.Get())) Sleep(1);
    item->release(item->owner);
    delete item;
    return 0;
}
} // namespace

void rune_win_shared_release_removed_device(void) {
    std::lock_guard<std::mutex> guard(deviceLock);
    releaseRemovedDevice();
}

void rune_win_shared_note_window(void) {
    HDC dc = rune_lazy_wglGetCurrentDC();
    if (!dc) return;
    HWND window = WindowFromDC(dc);
    HMONITOR monitor = window ? MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST) : nullptr;
    LUID luid{};
    auto getID = glProc<void (APIENTRY *)(GLenum, GLubyte *)>("glGetUnsignedBytevEXT");
    bool hasLuid = getID && hasGLExtension("GL_EXT_memory_object_win32");
    if (hasLuid) {
        getID(0x9599 /* GL_DEVICE_LUID_EXT */, reinterpret_cast<GLubyte *>(&luid));
        hasLuid = luid.LowPart != 0 || luid.HighPart != 0;
    }
    std::lock_guard<std::mutex> guard(deviceLock);
    releaseRemovedDevice();
    if (windowMonitor != monitor || hasLuid != hasWindowLuid ||
        luid.LowPart != windowLuid.LowPart || luid.HighPart != windowLuid.HighPart) forgetDevice();
    windowMonitor = monitor;
    windowLuid = luid;
    hasWindowLuid = hasLuid;
}

int rune_win_shared_adapter(int32_t *high, uint32_t *low) {
    std::lock_guard<std::mutex> guard(deviceLock);
    releaseRemovedDevice();
    if ((!windowMonitor && !hasWindowLuid) || !high || !low || FAILED(selectAdapter())) return 0;
    DXGI_ADAPTER_DESC1 desc{};
    if (FAILED(adapter->GetDesc1(&desc))) return 0;
    *high = desc.AdapterLuid.HighPart;
    *low = desc.AdapterLuid.LowPart;
    return 1;
}

uint64_t rune_win_shared_idle_bytes(uint32_t *planes) {
    std::lock_guard<std::mutex> guard(deviceLock);
    uint32_t count = 0;
    for (const auto &slot : idleCopies) {
        if (slot.texture) count += rune_win_shared_planar(slot.desc.Format) ? 2 : 1;
    }
    if (planes) *planes = count;
    return idleBytes;
}

void rune_win_shared_trim_owner(uint64_t owner, int keep_one) {
    if (!owner) return;
    std::lock_guard<std::mutex> guard(deviceLock);
    // Live snapshots are detached from the idle ring until their final read.
    // Walk newest first to leave the last compatible allocation warm.
    for (size_t i = 0; i < copySlots; ++i) {
        auto &slot = idleCopies[(nextCopy + copySlots - 1 - i) % copySlots];
        if (!slot.texture || slot.owner != owner) continue;
        if (keep_one) { keep_one = 0; continue; }
        idleBytes -= logicalBytes(slot.desc);
        slot.texture.Reset();
    }
}

void rune_win_shared_trim(void) {
    std::lock_guard<std::mutex> guard(deviceLock);
    for (auto &slot : idleCopies) slot.texture.Reset();
    nextCopy = 0;
    idleBytes = 0;
}

int rune_win_handle_poll_fence(const uint16_t *name, RuneWinSharedHandle *handle, uint64_t value,
                               char *error, size_t capacity) {
    std::lock_guard<std::mutex> guard(deviceLock);
    HRESULT hr = getDevice();
    ComPtr<ID3D11Fence> fence;
    if (SUCCEEDED(hr)) hr = openFence(name, handle, &fence);
    if (FAILED(hr)) { fail(error, capacity, "open D3D producer fence", hr); return -1; }
    const auto completed = fence->GetCompletedValue();
    if (completed == UINT64_MAX) {
        fail(error, capacity, "producer fence device removed", DXGI_ERROR_DEVICE_REMOVED);
        return -1;
    }
    return completed >= value ? 1 : 0;
}

RuneWinSharedFrame *rune_win_shared_capture_ex(const RuneWinTextureRequest *req, int gpuCopy,
                                               char *error, size_t capacity) {
    return rune_win_shared_capture_owned(req, 0, gpuCopy, error, capacity);
}

RuneWinSharedFrame *rune_win_shared_capture_owned(const RuneWinTextureRequest *req, uint64_t owner,
                                                  int gpuCopy, char *error, size_t capacity) {
    if (!req || !rune_win_shared_size(req->width, req->height, (DXGI_FORMAT)req->dxgi_format) ||
        (!req->handle && (!req->name || !*req->name))) {
        fail(error, capacity, "invalid shared texture description", E_INVALIDARG);
        return nullptr;
    }
    std::unique_lock<std::mutex> guard(deviceLock);
    HRESULT hr = getDevice();
    if (FAILED(hr)) { fail(error, capacity, "open Direct3D adapter", hr); return nullptr; }
    ComPtr<ID3D11Fence> acquire, release;
    ComPtr<ID3D11DeviceContext4> queue;
    if (req->acquire_name || req->acquire_handle || req->release_name) {
        hr = context.As(&queue);
        if (FAILED(hr)) { fail(error, capacity, "D3D shared fences require ID3D11DeviceContext4", hr); return nullptr; }
    }
    if (req->acquire_name || req->acquire_handle) {
        hr = openFence(req->acquire_name, req->acquire_handle, &acquire);
        if (FAILED(hr)) { fail(error, capacity, "open shared acquire fence", hr); return nullptr; }
        const auto completed = acquire->GetCompletedValue();
        if (completed == UINT64_MAX) {
            fail(error, capacity, "acquire fence device removed", DXGI_ERROR_DEVICE_REMOVED);
            return nullptr;
        }
        if (completed < req->acquire_value) {
            hr = gpuCopy ? queue->Wait(acquire.Get(), req->acquire_value) : DXGI_ERROR_WAS_STILL_DRAWING;
            if (FAILED(hr)) { fail(error, capacity, "wait for shared acquire fence", hr); return nullptr; }
        }
    }
    if (req->release_name) {
        hr = openFence(req->release_name, nullptr, &release);
        if (FAILED(hr)) { fail(error, capacity, "open shared release fence", hr); return nullptr; }
    }
    const char *operation = "allocate owned D3D frame";
    auto frame = new(std::nothrow) RuneWinSharedFrame();
    if (frame) frame->owner = owner;
    hr = frame ? copySource(*req, *frame, gpuCopy != 0, operation) : E_OUTOFMEMORY;
    if (release) {
        // An attempted import releases its producer slot even on a descriptor mismatch.
        HRESULT signal = queue->Signal(release.Get(), req->release_value);
        if (FAILED(signal)) { hr = signal; operation = "signal shared release fence"; }
    }
    context->Flush();
    if (FAILED(hr)) {
        guard.unlock();
        if (frame) {
            while (!ready(frame->context.Get(), frame->done.Get())) Sleep(1);
            delete frame;
        }
        fail(error, capacity, operation, hr);
        return nullptr;
    }
    return frame;
}

RuneWinSharedFrame *rune_win_shared_capture(const uint16_t *name, uint32_t width, uint32_t height,
                                            const uint16_t *fenceName, uint64_t value, int gpuCopy,
                                            char *error, size_t capacity) {
    RuneWinTextureRequest req{};
    req.name = name;
    req.width = width;
    req.height = height;
    req.dxgi_format = DXGI_FORMAT_B8G8R8A8_UNORM;
    req.release_name = fenceName;
    req.release_value = value;
    return rune_win_shared_capture_ex(&req, gpuCopy, error, capacity);
}

void rune_win_shared_when_ready(RuneWinSharedFrame *frame, void *owner, RuneWinSharedRelease release) {
    if (!release) return;
    if (!frame || ready(frame->context.Get(), frame->done.Get())) { release(owner); return; }
    auto item = new(std::nothrow) CopyCompletion{frame->context, frame->done, owner, release};
    if (item) {
        if (QueueUserWorkItem(finishCopy, item, WT_EXECUTEDEFAULT)) return;
        delete item;
    }
    while (!ready(frame->context.Get(), frame->done.Get())) Sleep(1);
    release(owner);
}

void *rune_win_shared_texture(RuneWinSharedFrame *frame) { return frame ? frame->image.Get() : nullptr; }

void rune_win_shared_destroy(RuneWinSharedFrame *frame) {
    if (frame) {
        std::lock_guard<std::mutex> guard(deviceLock);
        recycleCopy(*frame);
    }
    delete frame;
}

namespace {
// A staging-only driver copies the producer directly into this publication's readable texture.
template<typename F> int mappedRows(RuneWinSharedFrame &frame, F consume, char *error, size_t capacity) {
    D3D11_TEXTURE2D_DESC desc = frame.desc;
    ComPtr<ID3D11Texture2D> staging = frame.image;
    std::lock_guard<std::mutex> guard(deviceLock);
    if (desc.Usage != D3D11_USAGE_STAGING) {
        desc.Usage = D3D11_USAGE_STAGING;
        desc.BindFlags = 0;
        desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
        staging.Reset();
        HRESULT hr = frame.device->CreateTexture2D(&desc, nullptr, &staging);
        if (FAILED(hr)) return fail(error, capacity, "allocate D3D readback texture", hr);
        frame.context->CopyResource(staging.Get(), frame.image.Get());
    }
    D3D11_MAPPED_SUBRESOURCE mapped{};
    HRESULT hr = frame.context->Map(staging.Get(), 0, D3D11_MAP_READ, 0, &mapped);
    if (FAILED(hr)) return fail(error, capacity, "map D3D readback texture", hr);
    int result = mapped.pData && mapped.RowPitch >= rowBytes(desc) && mapped.RowPitch % (rowBytes(desc) / desc.Width) == 0
        ? consume(static_cast<const uint8_t *>(mapped.pData), mapped.RowPitch)
        : fail(error, capacity, "invalid D3D readback stride", E_UNEXPECTED);
    frame.context->Unmap(staging.Get(), 0);
    return result;
}
} // namespace

int rune_win_shared_read_planes(RuneWinSharedFrame *frame, uint8_t *first, size_t firstSize,
                                uint8_t *second, size_t secondSize, char *error, size_t capacity) {
    if (!frame || !first) return fail(error, capacity, "invalid shared texture destination", E_INVALIDARG);
    const size_t row = rowBytes(frame->desc);
    const size_t height = frame->desc.Height;
    const bool planar = rune_win_shared_planar(frame->desc.Format);
    if (firstSize != row * height || secondSize != (planar ? firstSize / 2 : 0) || (planar && !second))
        return fail(error, capacity, "invalid shared plane byte counts", E_INVALIDARG);
    return mappedRows(*frame, [&](const uint8_t *pixels, size_t stride) {
        for (size_t y = 0; y < height; ++y)
            std::memcpy(first + y * row, pixels + y * stride, row);
        if (planar) {
            pixels += height * stride;
            for (size_t y = 0; y < height / 2; ++y)
                std::memcpy(second + y * row, pixels + y * stride, row);
        }
        return 1;
    }, error, capacity);
}

int rune_win_shared_read(RuneWinSharedFrame *frame, uint8_t *destination, size_t count, char *error, size_t capacity) {
    if (!frame || frame->desc.Format != DXGI_FORMAT_B8G8R8A8_UNORM)
        return fail(error, capacity, "expected a packed BGRA8 shared texture", E_INVALIDARG);
    return rune_win_shared_read_planes(frame, destination, count, nullptr, 0, error, capacity);
}

int rune_win_shared_upload_gl(void *opaque, uint32_t texture) {
    auto frame = static_cast<RuneWinSharedFrame *>(opaque);
    if (!frame || !texture || frame->desc.Format != DXGI_FORMAT_B8G8R8A8_UNORM) return 0;
    return mappedRows(*frame, [&](const uint8_t *pixels, size_t stride) {
        // Rune has unbound the unpack buffer and reset skip/alignment for this upload.
        constexpr GLenum bgra = 0x80E1, rowLength = 0x0CF2;
        rune_lazy_glBindTexture(GL_TEXTURE_2D, texture);
        rune_lazy_glPixelStorei(rowLength, (GLint)(stride / 4));
        rune_lazy_glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, frame->desc.Width, frame->desc.Height, bgra, GL_UNSIGNED_BYTE, pixels);
        rune_lazy_glPixelStorei(rowLength, 0);
        return rune_lazy_glGetError() == GL_NO_ERROR ? 1 : 0;
    }, nullptr, 0);
}

int rune_win_shared_gl_available(void) {
    auto extensions = glProc<const char *(WINAPI *)(HDC)>("wglGetExtensionsStringARB");
    if (!extensions) return 0;
    const char *list = extensions(rune_lazy_wglGetCurrentDC());
    if (!list) return 0;
    const char *name = "WGL_NV_DX_interop2";
    size_t size = std::strlen(name);
    for (const char *p = list; (p = std::strstr(p, name)); p += size) {
        if ((p == list || p[-1] == ' ') && (p[size] == ' ' || p[size] == 0)) return 1;
    }
    return 0;
}

int rune_win_shared_copy_gl(void *opaque, uint32_t destination) {
    auto frame = static_cast<RuneWinSharedFrame *>(opaque);
    return frame && frame->desc.Usage == D3D11_USAGE_DEFAULT
        && rune_win_blit_d3d_texture(frame->device.Get(), frame->image.Get(),
                                    frame->desc.Width, frame->desc.Height, destination);
}

namespace {
struct BlitGLProcs {
    HGLRC context = nullptr;
    HANDLE (WINAPI *open)(void *) = nullptr;
    BOOL (WINAPI *close)(HANDLE) = nullptr;
    HANDLE (WINAPI *reg)(HANDLE, void *, GLuint, GLenum, GLenum) = nullptr;
    BOOL (WINAPI *unreg)(HANDLE, HANDLE) = nullptr;
    BOOL (WINAPI *lock)(HANDLE, GLint, HANDLE *) = nullptr;
    BOOL (WINAPI *unlock)(HANDLE, GLint, HANDLE *) = nullptr;
    void (APIENTRY *genFb)(GLsizei, GLuint *) = nullptr;
    void (APIENTRY *bindFb)(GLenum, GLuint) = nullptr;
    void (APIENTRY *attach)(GLenum, GLenum, GLenum, GLuint, GLint) = nullptr;
    GLenum (APIENTRY *status)(GLenum) = nullptr;
    void (APIENTRY *deleteFb)(GLsizei, const GLuint *) = nullptr;

    bool resolveForCurrent() {
        HGLRC current = rune_lazy_wglGetCurrentContext();
        if (!current) return false;
        if (current != context) {
            context = current;
            open = glProc<HANDLE (WINAPI *)(void *)>("wglDXOpenDeviceNV");
            close = glProc<BOOL (WINAPI *)(HANDLE)>("wglDXCloseDeviceNV");
            reg = glProc<HANDLE (WINAPI *)(HANDLE, void *, GLuint, GLenum, GLenum)>("wglDXRegisterObjectNV");
            unreg = glProc<BOOL (WINAPI *)(HANDLE, HANDLE)>("wglDXUnregisterObjectNV");
            lock = glProc<BOOL (WINAPI *)(HANDLE, GLint, HANDLE *)>("wglDXLockObjectsNV");
            unlock = glProc<BOOL (WINAPI *)(HANDLE, GLint, HANDLE *)>("wglDXUnlockObjectsNV");
            genFb = glProc<void (APIENTRY *)(GLsizei, GLuint *)>("glGenFramebuffers");
            bindFb = glProc<void (APIENTRY *)(GLenum, GLuint)>("glBindFramebuffer");
            attach = glProc<void (APIENTRY *)(GLenum, GLenum, GLenum, GLuint, GLint)>("glFramebufferTexture2D");
            status = glProc<GLenum (APIENTRY *)(GLenum)>("glCheckFramebufferStatus");
            deleteFb = glProc<void (APIENTRY *)(GLsizei, const GLuint *)>("glDeleteFramebuffers");
        }
        return open && close && reg && unreg && lock && unlock && genFb && bindFb && attach && status && deleteFb;
    }
};
} // namespace

bool rune_win_blit_d3d_textures(ID3D11Device *device, const RuneWinD3DBlit *blits, size_t count) {
    constexpr size_t maxBatch = 4;
    if (!device || !blits || count == 0 || count > maxBatch) return false;
    for (size_t i = 0; i < count; ++i) {
        if (!blits[i].texture || !blits[i].destination || !blits[i].width || !blits[i].height) return false;
    }
    thread_local BlitGLProcs procs;
    if (!procs.resolveForCurrent()) return false;
    HANDLE interop = procs.open(device);
    if (!interop) return false;

    GLuint sources[maxBatch]{};
    HANDLE objects[maxBatch]{};
    rune_lazy_glGenTextures(static_cast<GLsizei>(count), sources);
    size_t registered = 0;
    for (; registered < count; ++registered) {
        objects[registered] = procs.reg(interop, blits[registered].texture, sources[registered],
                                        GL_TEXTURE_2D, 0 /* WGL_ACCESS_READ_ONLY_NV */);
        if (!objects[registered]) break;
    }

    bool copied = false;
    if (registered == count && procs.lock(interop, static_cast<GLint>(count), objects)) {
        constexpr GLenum readFB = 0x8CA8, readBinding = 0x8CAA, color0 = 0x8CE0, complete = 0x8CD5;
        GLint previousFB = 0, previousTexture = 0;
        rune_lazy_glGetIntegerv(readBinding, &previousFB);
        rune_lazy_glGetIntegerv(GL_TEXTURE_BINDING_2D, &previousTexture);
        GLuint fb = 0;
        procs.genFb(1, &fb);
        procs.bindFb(readFB, fb);
        if (fb) {
            copied = true;
            for (size_t i = 0; i < count; ++i) {
                procs.attach(readFB, color0, GL_TEXTURE_2D, sources[i], 0);
                if (procs.status(readFB) != complete) {
                    copied = false;
                    break;
                }
                rune_lazy_glReadBuffer(color0);
                rune_lazy_glBindTexture(GL_TEXTURE_2D, blits[i].destination);
                rune_lazy_glCopyTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 0, 0, blits[i].width, blits[i].height);
            }
            if (copied) copied = rune_lazy_glGetError() == GL_NO_ERROR;
        }
        rune_lazy_glBindTexture(GL_TEXTURE_2D, previousTexture);
        procs.bindFb(readFB, previousFB);
        procs.deleteFb(1, &fb);
        if (!procs.unlock(interop, static_cast<GLint>(count), objects)) copied = false;
    }
    for (size_t i = 0; i < registered; ++i) {
        if (!procs.unreg(interop, objects[i])) copied = false;
    }
    rune_lazy_glDeleteTextures(static_cast<GLsizei>(count), sources);
    procs.close(interop);
    return copied;
}

bool rune_win_blit_d3d_texture(ID3D11Device *device, ID3D11Texture2D *texture,
                               UINT width, UINT height, GLuint destination) {
    RuneWinD3DBlit blit{texture, width, height, destination};
    return rune_win_blit_d3d_textures(device, &blit, 1);
}
#endif
