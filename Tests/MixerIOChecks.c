// Exercise the production render callback with memory buffers, without opening audio devices.
#include <assert.h>
#include <stdio.h>
#include "../MacCore/MixerIO.c"

int main(void) {
    float samples[512], output[512];
    for (int i = 0; i < 512; i++) samples[i] = i % 2 ? -0.25f : 0.25f;
    AudioBufferList in = { 1, {{ 2, sizeof(samples), samples }} };
    AudioBufferList out = { 1, {{ 2, sizeof(output), output }} };
    MixerGain *state = MixerGainCreate(1.f);
    assert(state);
    render(0, NULL, &in, NULL, &out, NULL, state);
    assert(output[0] == 0.25f && output[1] == -0.25f);
    MixerGainSet(state, 2.f);
    render(0, NULL, &in, NULL, &out, NULL, state);
    assert(output[0] > 0.25f && output[0] < 0.26f);
    assert(output[254] == 0.5f && output[255] == -0.5f);
    samples[0] = 0.95f; samples[1] = -0.95f; samples[2] = NAN;
    render(0, NULL, &in, NULL, &out, NULL, state);
    assert(output[0] == 1.f && output[1] == -1.f && output[2] == 0.f);
    for (int i = 0; i < 100000; i++) {
        MixerGainSet(state, (i % 251) / 100.f);
        render(0, NULL, &in, NULL, &out, NULL, state);
        assert(output[510] >= 0 && output[510] <= 0.5f && output[510] == -output[511]);
    }
    MixerGainSet(state, 0);
    render(0, NULL, &in, NULL, &out, NULL, state);
    render(0, NULL, &in, NULL, &out, NULL, state);
    for (int i = 0; i < 512; i++) assert(output[i] == 0);
    MixerGainFree(state);
    puts("PASS: 100,000 buffers, 2x amplification, ramp, output bounds and mute");
}
