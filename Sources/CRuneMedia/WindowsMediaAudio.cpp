#ifdef _WIN32
#define NOMINMAX
#include "WindowsMediaSource.h"
#include "RuneWindowsMedia.h"
#include <mferror.h>
#include <wrl/client.h>
#include <cmath>
#include <memory>
#include <new>

using Microsoft::WRL::ComPtr;
using rune_mf::api;
using rune_mf::failure;

struct RuneMediaAudioReader {
    static constexpr DWORD audio = MF_SOURCE_READER_FIRST_AUDIO_STREAM;
    rune_mf::Apartment apartment;
    rune_mf::Target target;
    ComPtr<IMFSourceReader> reader;
    UINT32 rate = 0, channels = 0;
    bool started = false;
    bool eos = false;

    ~RuneMediaAudioReader() {
        reader.Reset();
        if (started) api().shutdown();
    }

    HRESULT format() {
        ComPtr<IMFMediaType> current;
        UINT32 hz = 0, count = 0;
        GUID type{};
        HRESULT hr = reader->GetCurrentMediaType(audio, &current);
        if (SUCCEEDED(hr)) hr = current->GetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, &hz);
        if (SUCCEEDED(hr)) hr = current->GetUINT32(MF_MT_AUDIO_NUM_CHANNELS, &count);
        if (SUCCEEDED(hr)) hr = current->GetGUID(MF_MT_SUBTYPE, &type);
        if (FAILED(hr)) return hr;
        if (type != MFAudioFormat_Float || hz < 8000 || hz > 192000 || count < 1 || count > 8)
            return MF_E_INVALIDMEDIATYPE;
        if (rate && (rate != hz || channels != count)) return MF_E_INVALIDMEDIATYPE;
        rate = hz;
        channels = count;
        return S_OK;
    }

    HRESULT open(const char *uri, const char *extension, const RuneMediaByteSource *stream) {
        if (!apartment.ready() || !api().available()) return E_NOINTERFACE;
        HRESULT hr = target.init(uri, extension, stream);
        if (SUCCEEDED(hr)) hr = api().startup(MF_VERSION, MFSTARTUP_FULL);
        if (FAILED(hr)) return hr;
        started = true;
        hr = target.open(nullptr, &reader);
        ComPtr<IMFMediaType> output;
        if (SUCCEEDED(hr)) hr = reader->SetStreamSelection(MF_SOURCE_READER_ALL_STREAMS, FALSE);
        if (SUCCEEDED(hr)) hr = reader->SetStreamSelection(audio, TRUE);
        if (SUCCEEDED(hr)) hr = api().mediaType(&output);
        if (SUCCEEDED(hr)) hr = output->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio);
        if (SUCCEEDED(hr)) hr = output->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_Float);
        if (SUCCEEDED(hr)) hr = reader->SetCurrentMediaType(audio, nullptr, output.Get());
        if (SUCCEEDED(hr)) hr = format();
        return hr;
    }

    HRESULT read(RuneMediaSamples emit, void *context) {
        for (int empty = 0; empty < 64; ++empty) {
            if (eos) return S_FALSE;
            DWORD flags = 0;
            LONGLONG time = 0;
            ComPtr<IMFSample> sample;
            HRESULT hr = reader->ReadSample(audio, 0, nullptr, &flags, &time, &sample);
            if (FAILED(hr)) return hr;
            if (flags & MF_SOURCE_READERF_ERROR) return E_FAIL;
            eos = (flags & MF_SOURCE_READERF_ENDOFSTREAM) != 0;
            if (flags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED) {
                hr = format();
                if (FAILED(hr)) return hr;
            }
            if (!sample) continue;
            ComPtr<IMFMediaBuffer> buffer;
            BYTE *pcm = nullptr;
            DWORD bytes = 0;
            hr = sample->ConvertToContiguousBuffer(&buffer);
            if (SUCCEEDED(hr)) hr = buffer->Lock(&pcm, nullptr, &bytes);
            if (FAILED(hr)) return hr;
            if (bytes && (!pcm || bytes % (channels * sizeof(float)) != 0 ||
                          bytes > 64 * 1024 * 1024 ||
                          !emit(context, time / 10000000.0, pcm, bytes))) hr = E_FAIL;
            buffer->Unlock();
            if (FAILED(hr) || bytes) return hr;
        }
        return eos ? S_FALSE : MF_E_INVALID_STREAM_DATA;
    }
};

RuneMediaAudioReader *rune_mf_audio_open(const char *uri, const char *extension,
                                         const RuneMediaByteSource *stream, uint32_t *rate,
                                         uint16_t *channels, char *error, size_t capacity) {
    if (!uri || !rate || !channels) return nullptr;
    std::unique_ptr<RuneMediaAudioReader> value(new(std::nothrow) RuneMediaAudioReader);
    HRESULT hr = value ? value->open(uri, extension, stream) : E_OUTOFMEMORY;
    if (FAILED(hr)) {
        failure(error, capacity, "opening audio track", hr);
        return nullptr;
    }
    *rate = value->rate;
    *channels = static_cast<uint16_t>(value->channels);
    return value.release();
}

int rune_mf_audio_seek(RuneMediaAudioReader *reader, double seconds, char *error, size_t capacity) {
    if (!reader || !std::isfinite(seconds) || seconds < 0 || seconds >= 922337203685.0)
        return failure(error, capacity, "invalid audio seek", E_INVALIDARG);
    PROPVARIANT time{};
    time.vt = VT_I8;
    time.hVal.QuadPart = static_cast<LONGLONG>(seconds * 10000000.0);
    HRESULT hr = reader->reader->SetCurrentPosition(GUID_NULL, time);
    if (FAILED(hr)) return failure(error, capacity, "audio seek", hr);
    reader->eos = false;
    return 1;
}

int rune_mf_audio_read(RuneMediaAudioReader *reader, RuneMediaSamples emit, void *context,
                       char *error, size_t capacity) {
    HRESULT hr = reader && emit ? reader->read(emit, context) : E_INVALIDARG;
    if (FAILED(hr)) {
        failure(error, capacity, "reading audio sample", hr);
        return -1;
    }
    return hr == S_FALSE ? 0 : 1;
}

void rune_mf_audio_close(RuneMediaAudioReader *reader) { delete reader; }
#endif
