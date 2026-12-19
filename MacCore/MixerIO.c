#include "MixerIO.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

static inline float boundedGain(float gain) {
    return isfinite(gain) ? fminf(2.0f, fmaxf(0.0f, gain)) : 0.0f;
}

// Only the audio thread touches current. The UI publishes a target without a lock.
struct MixerGain {
    _Atomic float target;
    float current;
};

MixerGain *MixerGainCreate(float gain) {
    MixerGain *state = calloc(1, sizeof(*state));
    if (state) {
        state->current = boundedGain(gain);
        atomic_init(&state->target, state->current);
    }
    return state;
}
void MixerGainSet(MixerGain *state, float gain) {
    atomic_store_explicit(&state->target, boundedGain(gain), memory_order_relaxed);
}
void MixerGainFree(MixerGain *state) { free(state); }

// The private aggregate has only the stereo tap as input. No allocation, Swift
// object access, logging or Core Audio property calls in this callback.
static OSStatus render(AudioDeviceID device, const AudioTimeStamp *now,
                       const AudioBufferList *input, const AudioTimeStamp *inputTime,
                       AudioBufferList *output, const AudioTimeStamp *outputTime, void *context) {
    MixerGain *state = context;
    for (UInt32 b = 0; b < output->mNumberBuffers; b++) {
        AudioBuffer *buffer = &output->mBuffers[b];
        if (buffer->mData) memset(buffer->mData, 0, buffer->mDataByteSize);
    }
    if (!input || !input->mNumberBuffers || !output->mNumberBuffers) return noErr;
    const float target = atomic_load_explicit(&state->target, memory_order_relaxed);
    if (target == 0 && state->current == 0) return noErr;
    for (UInt32 channel = 0; channel < 2; channel++) {
        UInt32 ib = input->mBuffers[0].mNumberChannels == 1 ? channel : 0;
        UInt32 ob = output->mBuffers[0].mNumberChannels == 1 ? channel : 0;
        if (ib >= input->mNumberBuffers || ob >= output->mNumberBuffers) break;
        const AudioBuffer *src = &input->mBuffers[ib];
        AudioBuffer *dst = &output->mBuffers[ob];
        UInt32 si = src->mNumberChannels, so = dst->mNumberChannels;
        if (!src->mData || !dst->mData || !si || !so || si > 2 || so > 2) continue;
        UInt32 frames = src->mDataByteSize / sizeof(float) / si;
        UInt32 room = dst->mDataByteSize / sizeof(float) / so;
        if (frames > room) frames = room;
        const float *in = src->mData;
        float *out = dst->mData;
        const UInt32 ramp = frames < 128 ? frames : 128;
        const float step = ramp ? (target - state->current) / ramp : 0;
        for (UInt32 i = 0; i < frames; i++) {
            float scale = i < ramp ? state->current + step * (i + 1) : target;
            const float sample = in[i * si + channel - ib] * scale;
            out[i * so + channel - ob] = isfinite(sample) ? fminf(1.f, fmaxf(-1.f, sample)) : 0.f;
        }
    }
    state->current = target;
    return noErr;
}

OSStatus MixerAttach(AudioDeviceID device, MixerGain *state, AudioDeviceIOProcID *proc) {
    return AudioDeviceCreateIOProcID(device, render, state, proc);
}
