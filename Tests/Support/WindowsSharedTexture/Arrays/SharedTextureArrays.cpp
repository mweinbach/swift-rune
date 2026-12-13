#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d3d11_4.h>
#include <d3d12.h>
#include <dxgi1_2.h>
#include <wrl/client.h>
#include <cstring>
#include <cstdio>
#include <cstdlib>
#include <new>
#include "include/SharedTextureArrays.h"

using Microsoft::WRL::ComPtr;
namespace {
constexpr UINT width = 8, height = 4, slices = 2;

void check(HRESULT hr, const char *label) {
    if (FAILED(hr)) {
        std::fprintf(stderr, "%s failed (0x%08lx)\n", label, (unsigned long)hr);
        std::exit(1);
    }
}

bool planar(DXGI_FORMAT format) { return format == DXGI_FORMAT_NV12 || format == DXGI_FORMAT_P010; }

UINT stride(DXGI_FORMAT format) {
    switch (format) {
    case DXGI_FORMAT_R16G16B16A16_FLOAT: return width * 8;
    case DXGI_FORMAT_B8G8R8A8_UNORM: return width * 4;
    case DXGI_FORMAT_NV12: return width;
    case DXGI_FORMAT_P010: return width * 2;
    default: std::exit(2);
    }
}

void row(uint8_t *out, DXGI_FORMAT format, UINT slice, bool chroma) {
    // Slice zero is green (black for YUV) and slice one red (white for YUV).
    if (format == DXGI_FORMAT_NV12) {
        std::memset(out, chroma ? 128 : slice ? 235 : 16, width);
    } else if (format == DXGI_FORMAT_P010) {
        const uint16_t word = (uint16_t)((chroma ? 512 : slice ? 940 : 64) << 6);
        for (UINT i = 0; i < width; ++i) std::memcpy(out + 2 * i, &word, sizeof(word));
    } else if (format == DXGI_FORMAT_R16G16B16A16_FLOAT) {
        const uint16_t one = 0x3c00;
        std::memset(out, 0, width * 8);
        for (UINT i = 0; i < width; ++i) {
            std::memcpy(out + i * 8 + (slice ? 0 : 2), &one, 2);
            std::memcpy(out + i * 8 + 6, &one, 2);
        }
    } else {
        const uint32_t pixel = slice ? 0xffff0000u : 0xff00ff00u;
        for (UINT i = 0; i < width; ++i) std::memcpy(out + i * 4, &pixel, sizeof(pixel));
    }
}

struct Event {
    HANDLE handle = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    ~Event() { if (handle) CloseHandle(handle); }
    void wait() {
        if (!handle || WaitForSingleObject(handle, 5000) != WAIT_OBJECT_0) std::exit(3);
    }
};
} // namespace

struct SharedArrayProbe {
    ComPtr<ID3D11Device> device;
    ComPtr<ID3D11DeviceContext> context;
    ComPtr<ID3D12Device> copy;
    ComPtr<ID3D11Texture2D> texture;
    ComPtr<ID3D12Resource> resource;
};

SharedArrayProbe *shared_probe_create(int32_t high, uint32_t low) {
    ComPtr<IDXGIFactory1> factory;
    check(CreateDXGIFactory1(IID_PPV_ARGS(&factory)), "create DXGI factory");
    for (UINT i = 0; ; ++i) {
        ComPtr<IDXGIAdapter1> adapter;
        auto hr = factory->EnumAdapters1(i, &adapter);
        if (hr == DXGI_ERROR_NOT_FOUND) return nullptr;
        check(hr, "enumerate adapters");
        DXGI_ADAPTER_DESC1 desc{};
        check(adapter->GetDesc1(&desc), "adapter description");
        if (desc.AdapterLuid.LowPart != low || desc.AdapterLuid.HighPart != high) continue;
        auto probe = new SharedArrayProbe();
        check(D3D11CreateDevice(adapter.Get(), D3D_DRIVER_TYPE_UNKNOWN, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                                nullptr, 0, D3D11_SDK_VERSION, &probe->device, nullptr, &probe->context),
              "create D3D11 producer");
        check(D3D12CreateDevice(adapter.Get(), D3D_FEATURE_LEVEL_11_0, IID_PPV_ARGS(&probe->copy)),
              "create D3D12 producer");
        return probe;
    }
}

void shared_probe_destroy(SharedArrayProbe *probe) { delete probe; }
void *shared_probe_device(SharedArrayProbe *probe) { return probe->device.Get(); }
void *shared_probe_context(SharedArrayProbe *probe) { return probe->context.Get(); }

void *shared_probe_d3d11(SharedArrayProbe *probe, int32_t dxgi, int shared) {
    D3D11_TEXTURE2D_DESC desc{};
    desc.Width = width;
    desc.Height = height;
    desc.MipLevels = desc.SampleDesc.Count = 1;
    desc.ArraySize = slices;
    desc.Format = (DXGI_FORMAT)dxgi;
    desc.Usage = D3D11_USAGE_DEFAULT;
    if (shared) {
        desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
        desc.MiscFlags = D3D11_RESOURCE_MISC_SHARED | D3D11_RESOURCE_MISC_SHARED_NTHANDLE;
    }
    probe->texture.Reset();
    HRESULT hr = probe->device->CreateTexture2D(&desc, nullptr, &probe->texture);
    if (FAILED(hr) && planar(desc.Format)) return nullptr;
    check(hr, "create D3D11 producer array");
    const auto pitch = stride(desc.Format);
    for (UINT i = 0; i < slices; ++i) {
        uint8_t data[width * height * 8] = {};
        const UINT rows = height + (planar(desc.Format) ? height / 2 : 0);
        for (UINT y = 0; y < rows; ++y) row(data + y * pitch, desc.Format, i, y >= height);
        probe->context->UpdateSubresource(probe->texture.Get(), i, nullptr, data, pitch, 0);
    }
    ComPtr<ID3D11Device5> device;
    ComPtr<ID3D11DeviceContext4> context;
    ComPtr<ID3D11Fence> done;
    check(probe->device.As(&device), "query D3D11 producer fence support");
    check(probe->context.As(&context), "query D3D11 producer context");
    check(device->CreateFence(0, D3D11_FENCE_FLAG_NONE, IID_PPV_ARGS(&done)), "create D3D11 producer fence");
    check(context->Signal(done.Get(), 1), "signal D3D11 producer fence");
    context->Flush();
    Event event;
    check(done->SetEventOnCompletion(1, event.handle), "watch D3D11 producer fence");
    event.wait();
    return probe->texture.Get();
}

void *shared_probe_handle(SharedArrayProbe *probe) {
    ComPtr<IDXGIResource1> resource;
    check(probe->texture.As(&resource), "query NT texture resource");
    HANDLE handle = nullptr;
    check(resource->CreateSharedHandle(nullptr, DXGI_SHARED_RESOURCE_READ, nullptr, &handle), "share NT texture");
    return handle;
}

void shared_probe_close(void *handle) { CloseHandle(handle); }

void *shared_probe_d3d12(SharedArrayProbe *probe, int32_t dxgi) {
    auto device = probe->copy.Get();
    D3D12_HEAP_PROPERTIES heap{};
    heap.Type = D3D12_HEAP_TYPE_DEFAULT;
    heap.CreationNodeMask = heap.VisibleNodeMask = 1;
    D3D12_RESOURCE_DESC desc{};
    desc.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
    desc.Width = width;
    desc.Height = height;
    desc.DepthOrArraySize = slices;
    desc.MipLevels = desc.SampleDesc.Count = 1;
    desc.Format = (DXGI_FORMAT)dxgi;
    desc.Flags = D3D12_RESOURCE_FLAG_ALLOW_SIMULTANEOUS_ACCESS;
    probe->resource.Reset();
    HRESULT hr = device->CreateCommittedResource(&heap, D3D12_HEAP_FLAG_SHARED, &desc,
                                                 D3D12_RESOURCE_STATE_COMMON, nullptr, IID_PPV_ARGS(&probe->resource));
    if (FAILED(hr) && planar(desc.Format)) return nullptr;
    check(hr, "allocate D3D12 producer array");
    const UINT count = slices * (planar(desc.Format) ? 2 : 1);
    D3D12_PLACED_SUBRESOURCE_FOOTPRINT layouts[4]{};
    UINT rows[4]{};
    UINT64 rowBytes[4]{}, required = 0;
    device->GetCopyableFootprints(&desc, 0, count, 0, layouts, rows, rowBytes, &required);
    heap.Type = D3D12_HEAP_TYPE_UPLOAD;
    D3D12_RESOURCE_DESC buffer{};
    buffer.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    buffer.Width = required;
    buffer.Height = buffer.DepthOrArraySize = buffer.MipLevels = buffer.SampleDesc.Count = 1;
    buffer.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    ComPtr<ID3D12Resource> upload;
    check(device->CreateCommittedResource(&heap, D3D12_HEAP_FLAG_NONE, &buffer,
                                          D3D12_RESOURCE_STATE_GENERIC_READ, nullptr, IID_PPV_ARGS(&upload)),
          "allocate D3D12 upload");
    uint8_t *raw = nullptr;
    D3D12_RANGE noRead{};
    check(upload->Map(0, &noRead, reinterpret_cast<void **>(&raw)), "map D3D12 upload");
    for (UINT i = 0; i < count; ++i) {
        if (stride(desc.Format) != rowBytes[i] || rows[i] != (i >= slices ? height / 2 : height)) std::exit(4);
        for (UINT y = 0; y < rows[i]; ++y) {
            row(raw + layouts[i].Offset + y * layouts[i].Footprint.RowPitch, desc.Format, i % slices, i >= slices);
        }
    }
    upload->Unmap(0, nullptr);
    D3D12_COMMAND_QUEUE_DESC queueDesc{};
    queueDesc.Type = D3D12_COMMAND_LIST_TYPE_COPY;
    ComPtr<ID3D12CommandQueue> queue;
    ComPtr<ID3D12CommandAllocator> allocator;
    ComPtr<ID3D12GraphicsCommandList> list;
    check(device->CreateCommandQueue(&queueDesc, IID_PPV_ARGS(&queue)), "create D3D12 copy queue");
    check(device->CreateCommandAllocator(queueDesc.Type, IID_PPV_ARGS(&allocator)), "create D3D12 allocator");
    check(device->CreateCommandList(0, queueDesc.Type, allocator.Get(), nullptr, IID_PPV_ARGS(&list)), "open D3D12 list");
    for (UINT i = 0; i < count; ++i) {
        D3D12_TEXTURE_COPY_LOCATION from{}, to{};
        from.pResource = upload.Get();
        from.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
        from.PlacedFootprint = layouts[i];
        to.pResource = probe->resource.Get();
        to.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
        to.SubresourceIndex = i;
        list->CopyTextureRegion(&to, 0, 0, 0, &from, nullptr);
    }
    check(list->Close(), "close D3D12 list");
    ID3D12CommandList *batch[] = {list.Get()};
    queue->ExecuteCommandLists(1, batch);
    ComPtr<ID3D12Fence> done;
    check(device->CreateFence(0, D3D12_FENCE_FLAG_NONE, IID_PPV_ARGS(&done)), "create D3D12 completion fence");
    check(queue->Signal(done.Get(), 1), "signal D3D12 completion");
    Event event;
    check(done->SetEventOnCompletion(1, event.handle), "watch D3D12 completion");
    event.wait();
    return probe->resource.Get();
}
#endif
