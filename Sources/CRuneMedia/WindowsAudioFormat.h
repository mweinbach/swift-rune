#pragma once
#ifdef _WIN32
#include <windows.h>
#include <mmreg.h>
#include <cstdint>

namespace rune_audio {
inline WAVEFORMATEXTENSIBLE format(uint32_t rate, uint16_t channels, bool floating) {
    WAVEFORMATEXTENSIBLE value{};
    const WORD tag = floating ? WAVE_FORMAT_IEEE_FLOAT : WAVE_FORMAT_PCM;
    WAVEFORMATEX &base = value.Format;
    base.wFormatTag = channels > 2 ? WAVE_FORMAT_EXTENSIBLE : tag;
    base.nChannels = channels;
    base.nSamplesPerSec = rate;
    base.wBitsPerSample = floating ? 32 : 16;
    base.nBlockAlign = static_cast<WORD>(channels * (base.wBitsPerSample / 8));
    base.nAvgBytesPerSec = rate * base.nBlockAlign;
    if (channels > 2) {
        static const DWORD masks[] = {0, 0x0004, 0x0003, 0x0007, 0x0033, 0x0037, 0x003f, 0x013f, 0x063f};
        base.cbSize = 22;
        value.Samples.wValidBitsPerSample = base.wBitsPerSample;
        value.dwChannelMask = channels <= 8 ? masks[channels] : 0;
        value.SubFormat = GUID{tag, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};
    }
    return value;
}
} // namespace rune_audio
#endif
