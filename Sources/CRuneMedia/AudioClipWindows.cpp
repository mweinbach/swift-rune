#ifdef _WIN32
#define NOMINMAX
#include "CRuneMedia.h"
#include "WindowsMediaFoundation.h"
#include <mferror.h>
#include <wrl/client.h>

using Microsoft::WRL::ComPtr;
using rune_mf::api;
using rune_mf::failure;

namespace {
struct ShutdownMedia {
    ~ShutdownMedia() { api().shutdown(); }
};
}

extern "C" int rune_clip_decode(const uint8_t *bytes, size_t length, int raw,
                                RuneClipSamples emit, void *context, char *error, size_t capacity) {
    (void)raw;
    if (!bytes || length == 0 || length > ULONG_MAX || !emit) return 0;
    rune_mf::Apartment apartment;
    auto &mf = api();
    using MakeByteStream = HRESULT (WINAPI *)(IStream *, IMFByteStream **);
    auto makeBytes = rune_mf::MediaAPI::get<MakeByteStream>(
        mf.platform, "MFCreateMFByteStreamOnStream");
    auto makeReader = rune_mf::MediaAPI::get<decltype(&MFCreateSourceReaderFromByteStream)>(
        mf.readwrite, "MFCreateSourceReaderFromByteStream");
    if (!apartment.ready() || !mf.available() || !makeBytes || !makeReader) {
        failure(error, capacity, "audio decoder unavailable", E_NOTIMPL);
        return -1;
    }
    HRESULT hr = mf.startup(MF_VERSION, MFSTARTUP_FULL);
    if (FAILED(hr)) return failure(error, capacity, "startup", hr);
    ShutdownMedia shutdown;

    ComPtr<IStream> stream;
    ComPtr<IMFByteStream> byteStream;
    ComPtr<IMFSourceReader> reader;
    ComPtr<IMFMediaType> output;
    hr = CreateStreamOnHGlobal(nullptr, TRUE, &stream);
    ULONG written = 0;
    if (SUCCEEDED(hr)) hr = stream->Write(bytes, static_cast<ULONG>(length), &written);
    if (SUCCEEDED(hr) && written != length) hr = STG_E_MEDIUMFULL;
    if (SUCCEEDED(hr)) hr = stream->Seek(LARGE_INTEGER{}, STREAM_SEEK_SET, nullptr);
    if (SUCCEEDED(hr)) hr = makeBytes(stream.Get(), &byteStream);
    if (SUCCEEDED(hr)) hr = makeReader(byteStream.Get(), nullptr, &reader);
    const DWORD audio = MF_SOURCE_READER_FIRST_AUDIO_STREAM;
    if (SUCCEEDED(hr)) hr = reader->SetStreamSelection(MF_SOURCE_READER_ALL_STREAMS, FALSE);
    if (SUCCEEDED(hr)) hr = reader->SetStreamSelection(audio, TRUE);
    if (SUCCEEDED(hr)) hr = mf.mediaType(&output);
    if (SUCCEEDED(hr)) hr = output->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio);
    if (SUCCEEDED(hr)) hr = output->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_Float);
    if (SUCCEEDED(hr)) hr = reader->SetCurrentMediaType(audio, nullptr, output.Get());
    if (FAILED(hr)) return failure(error, capacity, "opening audio clip", hr);

    UINT32 rate = 0, channels = 0;
    for (;;) {
        ComPtr<IMFSample> sample;
        DWORD flags = 0;
        hr = reader->ReadSample(audio, 0, nullptr, &flags, nullptr, &sample);
        if (FAILED(hr) || (flags & MF_SOURCE_READERF_ERROR))
            return failure(error, capacity, "reading audio clip", FAILED(hr) ? hr : E_FAIL);
        if (!rate || (flags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED)) {
            ComPtr<IMFMediaType> current;
            hr = reader->GetCurrentMediaType(audio, &current);
            if (SUCCEEDED(hr)) hr = current->GetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, &rate);
            if (SUCCEEDED(hr)) hr = current->GetUINT32(MF_MT_AUDIO_NUM_CHANNELS, &channels);
            if (FAILED(hr)) return failure(error, capacity, "reading audio format", hr);
        }
        if (sample) {
            ComPtr<IMFMediaBuffer> buffer;
            BYTE *pcm = nullptr;
            DWORD size = 0;
            hr = sample->ConvertToContiguousBuffer(&buffer);
            if (SUCCEEDED(hr)) hr = buffer->Lock(&pcm, nullptr, &size);
            if (FAILED(hr)) return failure(error, capacity, "reading PCM", hr);
            int keep = !size || emit(context, rate, channels, pcm, size);
            buffer->Unlock();
            if (!keep) return 0;
        }
        if (flags & MF_SOURCE_READERF_ENDOFSTREAM) return 1;
    }
}
#endif
