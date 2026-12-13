#ifdef _WIN32
#define NOMINMAX
#include "WindowsVideoGPU.h"
#include <algorithm>
#include <mferror.h>
#include <cstring>
#include <mutex>
#include <new>

namespace rune_video {
namespace {
struct Libraries {
    HMODULE d3d = LoadLibraryExW(L"d3d11.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    HMODULE dxgi = LoadLibraryExW(L"dxgi.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    decltype(&D3D11CreateDevice) create = rune_mf::MediaAPI::get<decltype(create)>(d3d, "D3D11CreateDevice");
    decltype(&CreateDXGIFactory1) factory = rune_mf::MediaAPI::get<decltype(factory)>(dxgi, "CreateDXGIFactory1");
    // Cached System32 handles stay loaded for the process lifetime (#2956).
};

HRESULT softwarePicture(IMFSample *sample, UINT32 width, UINT32 height, Crop crop, std::vector<uint8_t> &pixels) {
    ComPtr<IMFMediaBuffer> buffer;
    HRESULT hr = sample->ConvertToContiguousBuffer(&buffer);
    if (FAILED(hr)) return hr;
    ComPtr<IMF2DBuffer2> image;
    buffer.As(&image);
    BYTE *base = nullptr, *top = nullptr;
    DWORD size = 0;
    LONG pitch = static_cast<LONG>(width);
    const bool lockedImage = image && SUCCEEDED(image->Lock2DSize(MF2DBuffer_LockFlags_Read, &top, &pitch, &base, &size));
    if (!lockedImage) {
        hr = buffer->Lock(&base, nullptr, &size);
        top = base;
        pitch = static_cast<LONG>(width);
    }
    if (FAILED(hr)) return hr;
    // Decoder surfaces often store 1088 luma rows for a 1080-line media type.
    // Infer the chroma offset from the allocation, then validate both cropped planes.
    const uintptr_t first = reinterpret_cast<uintptr_t>(top), start = reinterpret_cast<uintptr_t>(base);
    const uint64_t offset = top && base && first >= start ? first - start : UINT64_MAX;
    const uint64_t available = offset <= size ? size - offset : 0;
    const uint64_t inferredRows = pitch > 0 ? 2 * available / (3 * uint64_t(pitch)) : 0;
    const uint64_t yEnd = uint64_t(crop.y) + crop.height;
    const uint64_t rows = std::max(inferredRows ? inferredRows : height, yEnd);
    if (pitch <= 0 || offset > size || crop.width < 2 || crop.height < 2 ||
        ((crop.x | crop.y | crop.width | crop.height) & 1) ||
        uint64_t(crop.x) + crop.width > uint64_t(pitch) ||
        rows + yEnd / 2 > available / uint64_t(pitch)) {
        hr = MF_E_BUFFERTOOSMALL;
    } else {
        try {
            const size_t luma = static_cast<size_t>(crop.width) * crop.height;
            pixels.resize(luma + luma / 2);
            auto copy = [&](BYTE *out, const BYTE *src, UINT32 rows) {
                for (UINT32 y = 0; y < rows; ++y)
                    std::memcpy(out + size_t(y) * crop.width, src + size_t(y) * pitch, crop.width);
            };
            copy(pixels.data(), top + size_t(crop.y) * pitch + crop.x, crop.height);
            copy(pixels.data() + luma, top + size_t(rows + crop.y / 2) * pitch + crop.x, crop.height / 2);
        } catch (const std::bad_alloc &) { hr = E_OUTOFMEMORY; }
    }
    if (lockedImage) image->Unlock2D(); else buffer->Unlock();
    return hr;
}
}

std::shared_ptr<Device> openDevice(const int64_t *luid) {
    static Libraries libraries;
    static std::mutex lock;
    static std::weak_ptr<Device> previous;
    static int64_t previousLuid;
    static bool specific;
    // Keep device creation and destruction out of the cache mutex. D3D
    // teardown can wait for callbacks that are themselves opening a clip.
    std::shared_ptr<Device> last;
    auto current = [&]() {
        last = previous.lock();
        return last && specific == (luid != nullptr) && (!luid || *luid == previousLuid) &&
            SUCCEEDED(last->device->GetDeviceRemovedReason());
    };
    {
        std::lock_guard<std::mutex> guard(lock);
        if (current()) return last;
        if (last && FAILED(last->device->GetDeviceRemovedReason())) previous.reset();
    }
    last.reset();
    auto manager = rune_mf::MediaAPI::get<decltype(&MFCreateDXGIDeviceManager)>(rune_mf::api().platform, "MFCreateDXGIDeviceManager");
    if (!manager || !libraries.create) return {};
    ComPtr<IDXGIAdapter> adapter;
    if (luid) {
        ComPtr<IDXGIFactory4> factory;
        LUID id;
        std::memcpy(&id, luid, sizeof(id));
        if (!libraries.factory || FAILED(libraries.factory(IID_PPV_ARGS(&factory))) ||
            FAILED(factory->EnumAdapterByLuid(id, IID_PPV_ARGS(&adapter)))) return {};
    }
    auto result = std::make_shared<Device>();
    const D3D_FEATURE_LEVEL levels[] = {D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0};
    HRESULT hr = libraries.create(adapter.Get(), adapter ? D3D_DRIVER_TYPE_UNKNOWN : D3D_DRIVER_TYPE_HARDWARE,
                                  nullptr, D3D11_CREATE_DEVICE_VIDEO_SUPPORT | D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                                  levels, 2, D3D11_SDK_VERSION, &result->device, nullptr, &result->context);
    if (FAILED(hr)) return {};
    ComPtr<ID3D11Multithread> multi;
    if (FAILED(result->context.As(&multi))) return {};
    multi->SetMultithreadProtected(TRUE);
    UINT resetToken = 0;
    if (FAILED(manager(&resetToken, &result->manager)) ||
        FAILED(result->manager->ResetDevice(result->device.Get(), resetToken))) return {};
    {
        std::lock_guard<std::mutex> guard(lock);
        if (current()) return last;
        previous = result;
        specific = luid != nullptr;
        previousLuid = luid ? *luid : 0;
    }
    return result;
}

HRESULT Ring::capture(IMFSample *sample, UINT32 width, UINT32 height, Crop crop, RuneMediaPicture **out) {
    try {
        // Some drivers align individual NV12 chroma rows to four bytes even on
        // update with an explicit tighter pitch. Give the texture that same
        // storage width, while exposing only the true picture rectangle.
        const UINT storageWidth = (crop.width + 3u) & ~3u;
        auto result = std::make_unique<RuneMediaPicture>();
        if (gpu) {
            const HRESULT status = gpu->device->GetDeviceRemovedReason();
            if (FAILED(status)) return status;
        }
        std::shared_ptr<Slot> *free = nullptr;
        if (gpu) {
            for (auto &slot : slots) if (!slot || slot.use_count() == 1) { free = &slot; break; }
            if (!free) return S_FALSE;
            if (!*free || (*free)->width != storageWidth || (*free)->height != crop.height) {
                D3D11_TEXTURE2D_DESC desc{};
                desc.Width = storageWidth; desc.Height = crop.height;
                desc.MipLevels = desc.ArraySize = desc.SampleDesc.Count = 1;
                desc.Format = DXGI_FORMAT_NV12;
                desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
                auto slot = std::make_shared<Slot>();
                slot->width = storageWidth; slot->height = crop.height;
                if (FAILED(gpu->device->CreateTexture2D(&desc, nullptr, &slot->texture))) {
                    desc.BindFlags = 0;
                    if (FAILED(gpu->device->CreateTexture2D(&desc, nullptr, &slot->texture))) gpu.reset();
                }
                if (gpu) *free = std::move(slot);
            }
        }
        ComPtr<IMFMediaBuffer> buffer;
        ComPtr<IMFDXGIBuffer> dxgi;
        ComPtr<ID3D11Texture2D> texture;
        UINT index = 0;
        if (gpu && SUCCEEDED(sample->GetBufferByIndex(0, &buffer)) && SUCCEEDED(buffer.As(&dxgi)) &&
            SUCCEEDED(dxgi->GetResource(IID_PPV_ARGS(&texture))) && SUCCEEDED(dxgi->GetSubresourceIndex(&index))) {
            D3D11_TEXTURE2D_DESC desc{}; texture->GetDesc(&desc);
            ComPtr<ID3D11Device> owner; texture->GetDevice(&owner);
            if (desc.Format != DXGI_FORMAT_NV12 ||
                index >= desc.MipLevels * desc.ArraySize || desc.Width < crop.x + crop.width || desc.Height < crop.y + crop.height)
                return MF_E_INVALIDMEDIATYPE;
            if (owner.Get() == gpu->device.Get()) {
                result->dxgiSource = true;
                D3D11_BOX box{crop.x, crop.y, 0, crop.x + crop.width, crop.y + crop.height, 1};
                gpu->context->CopySubresourceRegion((*free)->texture.Get(), 0, 0, 0, 0, texture.Get(), index, &box);
            }
        }
        if (!result->dxgiSource) {
            HRESULT hr = softwarePicture(sample, width, height, crop, result->bytes);
            if (FAILED(hr)) return hr;
            if (gpu) {
                const uint8_t *upload = result->bytes.data();
                if (storageWidth != crop.width) {
                    const UINT rows = crop.height + crop.height / 2;
                    uploadRows.resize(size_t(storageWidth) * rows);
                    for (UINT row = 0; row < rows; ++row) {
                        auto *destination = uploadRows.data() + size_t(row) * storageWidth;
                        std::memcpy(destination, upload + size_t(row) * crop.width, crop.width);
                        // Extend the final luma texel or interleaved chroma pair into the padding.
                        destination[crop.width] = destination[crop.width - (row < crop.height ? 1 : 2)];
                        destination[crop.width + 1] = destination[crop.width - 1];
                    }
                    upload = uploadRows.data();
                }
                gpu->context->UpdateSubresource((*free)->texture.Get(), 0, nullptr, upload, storageWidth, 0);
            }
        }
        // The compositor, GL import and readback all submit on this immediate
        // context. Their commands follow the copy without a per-picture flush.
        if (gpu) result->slot = *free;
        *out = result.release();
        return S_OK;
    } catch (const std::bad_alloc &) { return E_OUTOFMEMORY; }
}
}

void *rune_media_picture_texture(const RuneMediaPicture *p) { return p && p->slot ? p->slot->texture.Get() : nullptr; }
RunePictureInfo rune_media_picture_info(const RuneMediaPicture *p) { return p ? p->info : RunePictureInfo{}; }
const uint8_t *rune_media_picture_bytes(const RuneMediaPicture *p) { return p && !p->bytes.empty() ? p->bytes.data() : nullptr; }
int rune_media_picture_dxgi_source(const RuneMediaPicture *p) { return p && p->dxgiSource; }
void rune_media_picture_release(RuneMediaPicture *p) { delete p; }
#endif
