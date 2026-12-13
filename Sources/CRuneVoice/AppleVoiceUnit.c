#include "CRuneVoice.h"

#if defined(__APPLE__) && (TARGET_OS_OSX || (TARGET_OS_IOS && !TARGET_OS_MACCATALYST))
#include <AudioToolbox/AudioToolbox.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { OUTPUT_BUS = 0, INPUT_BUS = 1, INPUT_LIMIT = 8192 };

struct RuneVoiceUnit {
    AudioUnit audio;
    RuneVoiceStreams *streams;
    uint16_t channels;
    int initialized, started;
    _Atomic(int) stopping, capturing;
    float scratch[];
};

static AudioComponent voice_component(void) {
    AudioComponentDescription desc = {
        .componentType = kAudioUnitType_Output,
        .componentSubType = kAudioUnitSubType_VoiceProcessingIO,
        .componentManufacturer = kAudioUnitManufacturer_Apple,
    };
    return AudioComponentFindNext(NULL, &desc);
}

int rune_voice_unit_available(void) {
    return voice_component() != NULL;
}

/* CoreAudio runs these on real-time threads. No Objective-C, Swift, heap or locks. */
static OSStatus render(void *context, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                       UInt32 bus, UInt32 frames, AudioBufferList *output) {
    (void)time;
    (void)bus;
    RuneVoiceUnit *unit = context;
    if (!unit || !output || !output->mNumberBuffers) return noErr;
    size_t played = 0;
    AudioBuffer *primary = &output->mBuffers[0];
    if (primary->mData) {
        size_t capacity = primary->mDataByteSize / sizeof(float);
        size_t samples = (size_t)frames * unit->channels;
        if (samples > capacity) samples = capacity;
        if (atomic_load_explicit(&unit->stopping, memory_order_acquire)
            || (uintptr_t)primary->mData % _Alignof(float)) {
            memset(primary->mData, 0, samples * sizeof(float));
        } else {
            played = rune_voice_render(unit->streams, primary->mData, samples);
        }
    }
    for (UInt32 i = 1; i < output->mNumberBuffers; ++i) {
        AudioBuffer *extra = &output->mBuffers[i];
        if (extra->mData) memset(extra->mData, 0, extra->mDataByteSize);
    }
    if (!played && flags) *flags |= kAudioUnitRenderAction_OutputIsSilence;
    return noErr;
}

static OSStatus capture(void *context, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                        UInt32 bus, UInt32 frames, AudioBufferList *output) {
    (void)bus;
    (void)output;
    RuneVoiceUnit *unit = context;
    if (!unit || !frames || frames > INPUT_LIMIT || atomic_load_explicit(&unit->stopping, memory_order_acquire)
        || atomic_exchange_explicit(&unit->capturing, 1, memory_order_acquire)) return noErr;
    UInt32 bytes = frames * unit->channels * sizeof(float);
    AudioBufferList input = { .mNumberBuffers = 1, .mBuffers = {{unit->channels, bytes, unit->scratch}} };
    OSStatus status = AudioUnitRender(unit->audio, flags, time, INPUT_BUS, frames, &input);
    if (status == noErr && !atomic_load_explicit(&unit->stopping, memory_order_acquire)
        && input.mBuffers[0].mData == unit->scratch && input.mBuffers[0].mDataByteSize <= bytes) {
        rune_voice_capture(unit->streams, unit->scratch, input.mBuffers[0].mDataByteSize / sizeof(float));
    }
    atomic_store_explicit(&unit->capturing, 0, memory_order_release);
    return status;
}

void rune_voice_unit_update(RuneVoiceUnit *unit) {
    if (!unit) return;
    UInt32 bypass = !rune_voice_echo(unit->streams);
    UInt32 muted = rune_voice_muted(unit->streams);
    AudioUnitSetProperty(unit->audio, kAUVoiceIOProperty_BypassVoiceProcessing, kAudioUnitScope_Global,
                         0, &bypass, sizeof(bypass));
    AudioUnitSetProperty(unit->audio, kAUVoiceIOProperty_MuteOutput, kAudioUnitScope_Global, 0, &muted, sizeof(muted));
}

void rune_voice_unit_dispose(RuneVoiceUnit *unit) {
    if (!unit) return;
    atomic_store_explicit(&unit->stopping, 1, memory_order_release);
    if (unit->started) AudioOutputUnitStop(unit->audio);
    if (unit->initialized) AudioUnitUninitialize(unit->audio);
    if (unit->audio) AudioComponentInstanceDispose(unit->audio);
    free(unit);
}

static RuneVoiceUnit *failed(RuneVoiceUnit *unit, char *error, size_t capacity,
                             const char *operation, OSStatus status) {
    if (error && capacity) snprintf(error, capacity, "%s failed (OSStatus %d)", operation, (int)status);
    rune_voice_unit_dispose(unit);
    return NULL;
}

RuneVoiceUnit *rune_voice_unit_start(RuneVoiceStreams *streams, uint32_t rate, uint16_t channels,
                                     char *error, size_t capacity) {
    if (!streams || !rate || !channels || channels > 2) return NULL;
    AudioComponent component = voice_component();
    if (!component) {
        if (error && capacity) snprintf(error, capacity, "VoiceProcessingIO component is unavailable");
        return NULL;
    }
    RuneVoiceUnit *unit = calloc(1, sizeof(*unit) + INPUT_LIMIT * channels * sizeof(float));
    if (!unit) {
        if (error && capacity) snprintf(error, capacity, "Unable to allocate voice scratch buffer");
        return NULL;
    }
    atomic_init(&unit->stopping, 0);
    atomic_init(&unit->capturing, 0);
    unit->channels = channels;
    unit->streams = streams;
    OSStatus status = AudioComponentInstanceNew(component, &unit->audio);
    if (status || !unit->audio) return failed(unit, error, capacity, "AudioComponentInstanceNew", status);

    UInt32 enable = 1, limit = INPUT_LIMIT;
    AudioStreamBasicDescription format = {
        .mSampleRate = rate, .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        .mBytesPerPacket = sizeof(float) * channels, .mFramesPerPacket = 1,
        .mBytesPerFrame = sizeof(float) * channels, .mChannelsPerFrame = channels, .mBitsPerChannel = 32,
    };
    AURenderCallbackStruct on_render = {render, unit};
    AURenderCallbackStruct on_capture = {capture, unit};
    status = AudioUnitSetProperty(unit->audio, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input,
                                  INPUT_BUS, &enable, sizeof(enable));
    if (status) return failed(unit, error, capacity, "Enable mic IO", status);
    status = AudioUnitSetProperty(unit->audio, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output,
                                  OUTPUT_BUS, &enable, sizeof(enable));
    if (status) return failed(unit, error, capacity, "Enable speaker IO", status);
    status = AudioUnitSetProperty(unit->audio, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input,
                                  OUTPUT_BUS, &format, sizeof(format));
    if (status) return failed(unit, error, capacity, "Set speaker stream format", status);
    status = AudioUnitSetProperty(unit->audio, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output,
                                  INPUT_BUS, &format, sizeof(format));
    if (status) return failed(unit, error, capacity, "Set mic stream format", status);
    AudioUnitSetProperty(unit->audio, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global,
                         0, &limit, sizeof(limit));
    status = AudioUnitSetProperty(unit->audio, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input,
                                  OUTPUT_BUS, &on_render, sizeof(on_render));
    if (status) return failed(unit, error, capacity, "Set render callback", status);
    status = AudioUnitSetProperty(unit->audio, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global,
                                  INPUT_BUS, &on_capture, sizeof(on_capture));
    if (status) return failed(unit, error, capacity, "Set input callback", status);

    rune_voice_unit_update(unit);
    status = AudioUnitInitialize(unit->audio);
    if (status) return failed(unit, error, capacity, "AudioUnitInitialize", status);
    unit->initialized = 1;
    rune_voice_unit_update(unit);
    status = AudioOutputUnitStart(unit->audio);
    if (status) return failed(unit, error, capacity, "AudioOutputUnitStart", status);
    unit->started = 1;
    return unit;
}
#endif
