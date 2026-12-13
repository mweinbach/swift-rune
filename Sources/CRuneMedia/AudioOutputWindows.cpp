#ifdef _WIN32
#define NOMINMAX
#include "RuneAudioOutput.h"
#include "WindowsAudioFormat.h"
#include <audioclient.h>
#include <mmdeviceapi.h>
#include <wrl/client.h>
#include <algorithm>
#include <climits>
#include <cstdio>
#include <cwchar>
#include <cstring>
#include <memory>
#include <new>

using Microsoft::WRL::ComPtr;

namespace {
class DefaultOutputChange final : public IMMNotificationClient {
    LONG references = 1;
    LONG invalidated = 0;
    HANDLE wake = nullptr;
    bool multimedia;
    bool monitor;
    void notify() {
        InterlockedExchange(&invalidated, 1);
        if (wake) SetEvent(wake);
    }
    ~DefaultOutputChange() { if (wake) CloseHandle(wake); }
public:
    DefaultOutputChange(HANDLE event, bool video, bool trackAvailable = false) : multimedia(video), monitor(trackAvailable) {
        // A COM callback may finish after its endpoint has shut down.
        DuplicateHandle(GetCurrentProcess(), event, GetCurrentProcess(), &wake, EVENT_MODIFY_STATE, FALSE, 0);
    }
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void **out) override {
        if (!out) return E_POINTER;
        if (id != __uuidof(IUnknown) && id != __uuidof(IMMNotificationClient)) {
            *out = nullptr;
            return E_NOINTERFACE;
        }
        *out = static_cast<IMMNotificationClient *>(this);
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return InterlockedIncrement(&references); }
    ULONG STDMETHODCALLTYPE Release() override {
        ULONG left = InterlockedDecrement(&references);
        if (!left) delete this;
        return left;
    }
    HRESULT STDMETHODCALLTYPE OnDeviceStateChanged(LPCWSTR, DWORD state) override {
        if (monitor && state == DEVICE_STATE_ACTIVE) notify();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE OnDeviceAdded(LPCWSTR) override {
        if (monitor) notify();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE OnDeviceRemoved(LPCWSTR) override { return S_OK; }
    HRESULT STDMETHODCALLTYPE OnPropertyValueChanged(LPCWSTR, const PROPERTYKEY) override { return S_OK; }
    HRESULT STDMETHODCALLTYPE OnDefaultDeviceChanged(EDataFlow flow, ERole role, LPCWSTR) override {
        if (flow == eRender && (role == eConsole || (multimedia && role == eMultimedia))) {
            notify();
        }
        return S_OK;
    }
    bool takeChange() { return InterlockedExchange(&invalidated, 0) != 0; }
};
} // namespace

struct RuneWasapi {
    ComPtr<IMMDeviceEnumerator> devices;
    ComPtr<IAudioClient> client;
    ComPtr<IAudioRenderClient> render;
    ComPtr<IAudioClock> clock;
    ComPtr<IAudioStreamVolume> streamVolume;
    LPWSTR endpointId = nullptr;
    bool multimedia = false;
    bool needsRebind = false;
    UINT64 frequency = 0;
    REFERENCE_TIME latency = 0;
    DefaultOutputChange *notifier = nullptr;
    HANDLE event = nullptr;
    UINT32 capacity = 0;
    UINT32 stride = 0;
    bool release_apartment = false;
    bool started = false;
    bool full = false;
    char message[160] = {};
    HRESULT lastStatus = S_OK;

    ~RuneWasapi() {
        if (notifier) {
            devices->UnregisterEndpointNotificationCallback(notifier);
            notifier->Release();
        }
        if (started) client->Stop();
        streamVolume.Reset();
        clock.Reset();
        CoTaskMemFree(endpointId);
        render.Reset();
        client.Reset();
        devices.Reset();
        if (event) CloseHandle(event);
        if (release_apartment) CoUninitialize();
    }

    HRESULT endpoint(IMMDevice **device) {
        if (multimedia && SUCCEEDED(devices->GetDefaultAudioEndpoint(eRender, eMultimedia, device)))
            return S_OK;
        return devices->GetDefaultAudioEndpoint(eRender, eConsole, device);
    }

    bool changed() {
        if (needsRebind) return true;
        if (!notifier || !notifier->takeChange()) return false;
        ComPtr<IMMDevice> current;
        LPWSTR id = nullptr;
        needsRebind = !endpointId || FAILED(endpoint(&current)) || FAILED(current->GetId(&id)) ||
            !id || std::wcscmp(endpointId, id) != 0;
        CoTaskMemFree(id);
        return needsRebind;
    }

    HRESULT open(uint32_t &rate, uint16_t &channels, bool floating, bool negotiate, uint32_t target_ms) {
        HRESULT status = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
        release_apartment = SUCCEEDED(status);
        if (FAILED(status) && status != RPC_E_CHANGED_MODE) return status;
        ComPtr<IMMDevice> endpoint;
        status = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, IID_PPV_ARGS(&devices));
        if (SUCCEEDED(status)) status = this->endpoint(&endpoint);
        if (SUCCEEDED(status)) endpoint->GetId(&endpointId);
        if (SUCCEEDED(status)) status = endpoint->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                                                            reinterpret_cast<void **>(client.GetAddressOf()));
        if (FAILED(status)) return status;
        if (negotiate) {
            WAVEFORMATEX *mix = nullptr;
            if (SUCCEEDED(client->GetMixFormat(&mix)) && mix) {
                if (mix->nSamplesPerSec >= 8000 && mix->nSamplesPerSec <= 192000) rate = mix->nSamplesPerSec;
                if (mix->nChannels) channels = std::min<uint16_t>(mix->nChannels, 8);
            }
            CoTaskMemFree(mix);
        }
        auto format = rune_audio::format(rate, channels, floating);
        stride = format.Format.nBlockAlign;
        DWORD flags = AUDCLNT_STREAMFLAGS_EVENTCALLBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM |
                      AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;
        REFERENCE_TIME duration = static_cast<REFERENCE_TIME>(target_ms) * 10000;
        status = client->Initialize(AUDCLNT_SHAREMODE_SHARED, flags, duration, 0, &format.Format, nullptr);
        if (FAILED(status)) return status;
        event = CreateEventW(nullptr, FALSE, FALSE, nullptr);
        if (!event) return HRESULT_FROM_WIN32(GetLastError());
        status = client->SetEventHandle(event);
        if (SUCCEEDED(status)) status = client->GetService(IID_PPV_ARGS(&render));
        if (SUCCEEDED(status)) status = client->GetBufferSize(&capacity);
        if (FAILED(status)) return status;
        if (!capacity || capacity > INT_MAX || !stride) return E_UNEXPECTED;
        client->GetStreamLatency(&latency);
        if (SUCCEEDED(client->GetService(IID_PPV_ARGS(&clock)))) clock->GetFrequency(&frequency);
        if (multimedia) client->GetService(IID_PPV_ARGS(&streamVolume));
        notifier = new(std::nothrow) DefaultOutputChange(event, multimedia);
        if (notifier && FAILED(devices->RegisterEndpointNotificationCallback(notifier))) {
            notifier->Release();
            notifier = nullptr;
        }
        return S_OK;
    }

    int fail(HRESULT status, const char *operation) {
        std::snprintf(message, sizeof(message), "WASAPI %s (HRESULT 0x%08lx)",
                      operation, static_cast<unsigned long>(status));
        lastStatus = status;
        return rune_wasapi_classify(static_cast<uint32_t>(status)) ? -2 : -1;
    }

    int padding() {
        if (changed()) return fail(AUDCLNT_E_DEVICE_INVALIDATED, "default output changed");
        UINT32 used = 0;
        HRESULT hr = client->GetCurrentPadding(&used);
        if (FAILED(hr)) return fail(hr, "querying padding");
        return static_cast<int>(std::min(used, capacity));
    }
};

RuneWasapi *rune_wasapi_open(uint32_t *rate, uint16_t *channels, int floating, int negotiate,
                             uint32_t target_ms, char *error, size_t size) {
    if (!rate || !channels || *rate < 8000 || *rate > 192000 || !*channels || *channels > 8) return nullptr;
    std::unique_ptr<RuneWasapi> output(new(std::nothrow) RuneWasapi());
    HRESULT hr = output ? output->open(*rate, *channels, floating != 0, negotiate != 0, target_ms) : E_OUTOFMEMORY;
    if (FAILED(hr)) {
        if (error && size) std::snprintf(error, size, "WASAPI open (HRESULT 0x%08lx)", static_cast<unsigned long>(hr));
        return nullptr;
    }
    return output.release();
}

RuneWasapi *rune_wasapi_open_video(uint32_t rate, uint16_t channels, char *error, size_t size) {
    return rune_wasapi_open_video_checked(rate, channels, error, size, nullptr);
}

RuneWasapi *rune_wasapi_open_video_checked(uint32_t rate, uint16_t channels, char *error, size_t size,
                                          uint32_t *status) {
    if (status) *status = static_cast<uint32_t>(E_INVALIDARG);
    if (rate < 8000 || rate > 192000 || !channels || channels > 8) return nullptr;
    std::unique_ptr<RuneWasapi> output(new(std::nothrow) RuneWasapi());
    if (output) output->multimedia = true;
    HRESULT hr = output ? output->open(rate, channels, true, false, 100) : E_OUTOFMEMORY;
    if (status) *status = static_cast<uint32_t>(hr);
    if (FAILED(hr)) {
        if (error && size) std::snprintf(error, size, "WASAPI video (HRESULT 0x%08lx)", static_cast<unsigned long>(hr));
        return nullptr;
    }
    return output.release();
}

uint32_t rune_wasapi_last_status(const RuneWasapi *output) {
    return output ? static_cast<uint32_t>(output->lastStatus) : 0;
}

int rune_wasapi_output_changed(RuneWasapi *output) { return output && output->changed(); }

// Unlike an individual IAudioClient the notification registration remains
// alive while no endpoint is available. Its COM callback owns its own handle.
struct RuneWasapiWake {
    HANDLE event = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    ComPtr<IMMDeviceEnumerator> devices;
    DefaultOutputChange *observer = nullptr;
    bool releaseApartment = false;
    ~RuneWasapiWake() { if (event) CloseHandle(event); }
};

RuneWasapiWake *rune_wasapi_wake_create(void) {
    std::unique_ptr<RuneWasapiWake> wake(new(std::nothrow) RuneWasapiWake);
    return wake && wake->event ? wake.release() : nullptr;
}

void rune_wasapi_watch(RuneWasapiWake *wake) {
    if (!wake || wake->observer || wake->devices || wake->releaseApartment) return;
    HRESULT hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    wake->releaseApartment = SUCCEEDED(hr);
    if (FAILED(hr) && hr != RPC_E_CHANGED_MODE) return;
    hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, IID_PPV_ARGS(&wake->devices));
    if (FAILED(hr)) return;
    auto *observer = new(std::nothrow) DefaultOutputChange(wake->event, true, true);
    if (!observer) return;
    if (SUCCEEDED(wake->devices->RegisterEndpointNotificationCallback(observer))) wake->observer = observer;
    else observer->Release();
}

void rune_wasapi_unwatch(RuneWasapiWake *wake) {
    if (!wake) return;
    if (wake->observer) {
        wake->devices->UnregisterEndpointNotificationCallback(wake->observer);
        wake->observer->Release();
        wake->observer = nullptr;
    }
    wake->devices.Reset();
    if (wake->releaseApartment) CoUninitialize();
    wake->releaseApartment = false;
}

void rune_wasapi_wake_destroy(RuneWasapiWake *wake) { delete wake; }
void rune_wasapi_signal(RuneWasapiWake *wake) { if (wake) SetEvent(wake->event); }
int rune_wasapi_take_available(RuneWasapiWake *wake) {
    return wake && wake->observer && wake->observer->takeChange();
}

int rune_wasapi_wait(RuneWasapiWake *wake, RuneWasapi *output, uint32_t timeout_ms) {
    if (!wake) return -1;
    HANDLE handles[2] = {wake->event, output ? output->event : nullptr};
    const DWORD result = WaitForMultipleObjects(output ? 2 : 1, handles, FALSE, timeout_ms);
    if (result == WAIT_OBJECT_0) return 1;
    if (result == WAIT_OBJECT_0 + 1) return 2;
    if (result == WAIT_TIMEOUT) return 0;
    return -1;
}

void rune_wasapi_fade_and_stop(RuneWasapi *output) {
    if (!output || !output->started || output->changed() || FAILED(output->lastStatus)) return;
    UINT32 channels = 0;
    float levels[32]{};
    const bool ramp = output->streamVolume && SUCCEEDED(output->streamVolume->GetChannelCount(&channels)) &&
        channels > 0 && channels <= 32;
    if (ramp) {
        // Four samples of a raised cosine over the last eight milliseconds.
        for (float level : {0.85355339f, 0.5f, 0.14644661f, 0.0f}) {
            std::fill_n(levels, channels, level);
            if (output->changed() || FAILED(output->streamVolume->SetAllVolumes(channels, levels))) break;
            Sleep(level > 0.0f ? 2 : 10);
        }
    }
    output->client->Stop();
    output->client->Reset();
    output->started = false;
    if (ramp) {
        std::fill_n(levels, channels, 1.0f);
        output->streamVolume->SetAllVolumes(channels, levels);
    }
}

int rune_wasapi_available(RuneWasapi *output) {
    int used = output->padding();
    if (used < 0) return used;
    if (!output->multimedia && static_cast<UINT32>(used) == output->capacity) {
        if (WaitForSingleObject(output->event, 5) == WAIT_FAILED)
            return output->fail(HRESULT_FROM_WIN32(GetLastError()), "waiting for space");
        used = output->padding();
        if (used < 0) return used;
    }
    const int available = static_cast<int>(output->capacity) - used;
    output->full = available == 0;
    return available;
}

int rune_wasapi_write(RuneWasapi *output, const uint8_t *pcm, size_t bytes) {
    if (!pcm || !output->stride || bytes % output->stride) return output->fail(E_INVALIDARG, "invalid PCM");
    int available = rune_wasapi_available(output);
    if (available <= 0) return available;
    size_t frames = std::min<size_t>(bytes / output->stride, available);
    if (!frames) return 0;
    output->full = frames == static_cast<size_t>(available);
    BYTE *dst = nullptr;
    HRESULT hr = output->render->GetBuffer(static_cast<UINT32>(frames), &dst);
    if (FAILED(hr)) return output->fail(hr, "obtaining render buffer");
    if (!rune_pcm_copy_frames(dst, frames * output->stride, pcm, frames * output->stride, frames, output->stride)) {
        output->render->ReleaseBuffer(0, 0);
        return output->fail(E_POINTER, "null render buffer");
    }
    hr = output->render->ReleaseBuffer(static_cast<UINT32>(frames), 0);
    if (FAILED(hr)) return output->fail(hr, "submitting PCM");
    if (!output->started) {
        hr = output->client->Start();
        if (FAILED(hr)) return output->fail(hr, "starting output");
        output->started = true;
    }
    output->lastStatus = S_OK;
    return static_cast<int>(frames);
}

int rune_wasapi_latency(RuneWasapi *output) { return output->padding(); }
int rune_wasapi_timing(RuneWasapi *output, RuneWasapiTiming *timing) {
    if (!output || !timing) return 0;
    *timing = {};
    timing->latency = std::max(0.0, output->latency / 10000000.0);
    LARGE_INTEGER qpc{}, frequency{};
    if (!output->started || !output->clock || !output->frequency ||
        FAILED(output->clock->GetPosition(&timing->position, &timing->qpc100ns)) ||
        !QueryPerformanceCounter(&qpc) || !QueryPerformanceFrequency(&frequency)) return 0;
    timing->frequency = output->frequency;
    timing->now = qpc.QuadPart;
    timing->qpc_frequency = frequency.QuadPart;
    return 1;
}
int rune_wasapi_full(RuneWasapi *output) { return output->full; }
const char *rune_wasapi_error(RuneWasapi *output) { return output->message; }

int rune_wasapi_flush(RuneWasapi *output) {
    if (output->changed())
        return output->fail(AUDCLNT_E_DEVICE_INVALIDATED, "default output changed");
    if (output->started) {
        HRESULT hr = output->client->Stop();
        if (FAILED(hr)) return output->fail(hr, "stopping output");
        output->started = false;
    }
    HRESULT hr = output->client->Reset();
    if (FAILED(hr)) return output->fail(hr, "resetting output");
    output->full = false;
    return 0;
}

void rune_wasapi_close(RuneWasapi *output) { delete output; }
#endif
