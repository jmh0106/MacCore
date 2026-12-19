#ifndef MACCORE_MIXER_IO_H
#define MACCORE_MIXER_IO_H
#include <CoreAudio/CoreAudio.h>

typedef struct MixerGain MixerGain;
MixerGain * _Nullable MixerGainCreate(float gain);
void MixerGainSet(MixerGain * _Nonnull state, float gain);
void MixerGainFree(MixerGain * _Nonnull state);
OSStatus MixerAttach(AudioDeviceID device, MixerGain * _Nonnull state, AudioDeviceIOProcID _Nullable * _Nonnull proc);
#endif
