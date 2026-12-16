/* SPDX-License-Identifier: LGPL-2.1-or-later
 * The sound clock as a video player sees it: plays a 440 Hz tone, reads the clock about every millisecond, and prints
 * how it moves on, and how far apart the frames of a 60 fps video come when frame N is shown once the clock passes
 * N/60 s. The thread that reads the clock runs at time critical priority, so that it measures the clock and not its
 * own waits. wine-speed/build.sh builds it (AVCLOCK_EXE=...), avclock.sh runs it with each runner.
 *   avclock mme [BUFFERS] [MS] [SECONDS]   waveOut, as Premiere plays through MME (default: 3 buffers of 10 ms, 10 s)
 *   avclock wasapi [SECONDS]               an IAudioClient in shared mode, event driven, and its IAudioClock */
#define COBJMACROS
#define _USE_MATH_DEFINES
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <windef.h>
#include <winbase.h>
#include <mmsystem.h>
#include <initguid.h>
#include <mmdeviceapi.h>
#include <audioclient.h>

#define RATE 48000

static LARGE_INTEGER freq;

static double now_ms(void)
{
    LARGE_INTEGER t;

    QueryPerformanceCounter(&t);
    return (double)t.QuadPart * 1000.0 / (double)freq.QuadPart;
}

static double phase;

static void tone(short *out, int frames)
{
    int i;

    for (i = 0; i < frames; i++)
    {
        short v = (short)(6000 * sin(phase));
        out[2 * i] = out[2 * i + 1] = v;
        phase += 2 * M_PI * 440 / RATE;
        if (phase > 2 * M_PI) phase -= 2 * M_PI;
    }
}

static int cmp(const void *a, const void *b)
{
    double x = *(const double *)a, y = *(const double *)b;
    return x < y ? -1 : x > y;
}

/* the P quantile of N values (sorts them) */
static double pct(double *v, int n, double p)
{
    if (!n) return 0;
    qsort(v, n, sizeof(*v), cmp);
    return v[(int)(p * (n - 1) + 0.5)];
}

/* t[i]: when the clock was read (ms), c[i]: what it said (ms of sound) */
static void analyze(const char *name, const double *t, const double *c, int n)
{
    double *steps = calloc(n, sizeof(double)), *apart = calloc(n, sizeof(double));
    double *frames = calloc(n, sizeof(double)), *off = calloc(n, sizeof(double));
    double last_t = -1, last_frame = -1, rate, most = 0;
    int i, ns = 0, na = 0, nf = 0, shown = 0, skipped = 0;

    for (i = 1; i < n; i++)
    {
        if (c[i] == c[i - 1]) continue;
        steps[ns++] = c[i] - c[i - 1];
        if (last_t >= 0) apart[na++] = t[i] - last_t;
        last_t = t[i];
    }
    last_t = -1;
    for (i = 0; i < n; i++)
    {
        double frame = floor(c[i] * 60 / 1000);

        if (last_frame >= 0 && frame > last_frame)
        {
            skipped += (int)(frame - last_frame - 1);
            if (last_t >= 0) frames[nf++] = t[i] - last_t;
            last_t = t[i];
            shown++;
        }
        last_frame = frame;
    }
    /* how far the clock strays from a straight line from its first reading to its last */
    rate = (c[n - 1] - c[0]) / (t[n - 1] - t[0]);
    for (i = 0; i < n; i++)
    {
        off[i] = fabs(c[i] - (c[0] + rate * (t[i] - t[0])));
        if (off[i] > most) most = off[i];
    }
    printf("%s (%d readings, rate %.4f)\n", name, n, rate);
    printf("  steps          %.2f ms of sound (p50), %.2f ms apart (p50), p95 %.2f, longest %.2f\n",
           pct(steps, ns, .5), pct(apart, na, .5), pct(apart, na, .95), pct(apart, na, 1));
    printf("  from even      p50 %.2f ms, p95 %.2f, most %.2f\n", pct(off, n, .5), pct(off, n, .95), most);
    printf("  60 fps video   %d frames, %d skipped; %.2f ms apart (p50), p95 %.2f, longest %.2f\n",
           shown, skipped, pct(frames, nf, .5), pct(frames, nf, .95), pct(frames, nf, 1));
    fflush(stdout);
    free(steps);
    free(apart);
    free(frames);
    free(off);
}

/* MME: the buffers go back to waveOutWrite from a thread of their own as soon as they are done */
static HWAVEOUT wo;
static HANDLE done_event;
static WAVEHDR hdr[16];
static int nbuf, buf_frames;
static volatile LONG done_frames, running = 1;

static DWORD WINAPI mme_feeder(void *arg)
{
    int i;

    SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_TIME_CRITICAL);
    while (running)
    {
        WaitForSingleObject(done_event, 50);
        for (i = 0; i < nbuf; i++)
        {
            if (!(hdr[i].dwFlags & WHDR_DONE)) continue;
            done_frames += buf_frames;
            tone((short *)hdr[i].lpData, buf_frames);
            hdr[i].dwFlags &= ~WHDR_DONE;
            if (running) waveOutWrite(wo, &hdr[i], sizeof(hdr[i]));
        }
    }
    return 0;
}

static int run_mme(int bufs, int ms, int secs)
{
    WAVEFORMATEX fmt = {WAVE_FORMAT_PCM, 2, RATE, RATE * 4, 4, 16, 0};
    int i, n = 0, cap = secs * 1500;
    double *t = calloc(cap, sizeof(double)), *pos = calloc(cap, sizeof(double)), *done = calloc(cap, sizeof(double));
    double start, ahead = 0;
    MMRESULT mr;

    nbuf = bufs < 1 ? 1 : bufs > 16 ? 16 : bufs;
    buf_frames = RATE * ms / 1000;
    done_event = CreateEventW(NULL, FALSE, FALSE, NULL);
    if ((mr = waveOutOpen(&wo, WAVE_MAPPER, &fmt, (DWORD_PTR)done_event, 0, CALLBACK_EVENT)))
    {
        printf("waveOutOpen failed: %u\n", mr);
        return 1;
    }
    for (i = 0; i < nbuf; i++)
    {
        hdr[i].lpData = calloc(buf_frames, 4);
        hdr[i].dwBufferLength = buf_frames * 4;
        waveOutPrepareHeader(wo, &hdr[i], sizeof(hdr[i]));
        tone((short *)hdr[i].lpData, buf_frames);
        waveOutWrite(wo, &hdr[i], sizeof(hdr[i]));
    }
    CreateThread(NULL, 0, mme_feeder, NULL, 0, NULL);
    for (start = now_ms(); now_ms() - start < 500;) Sleep(1);
    for (start = now_ms(); n < cap && now_ms() - start < secs * 1000.0; n++)
    {
        MMTIME mt = {TIME_SAMPLES};
        double d = done_frames;

        waveOutGetPosition(wo, &mt, sizeof(mt));
        t[n] = now_ms();
        pos[n] = mt.u.sample * 1000.0 / RATE;
        done[n] = d * 1000.0 / RATE;
        ahead += pos[n] - done[n];
        Sleep(1);
    }
    running = 0;
    printf("MME, %d buffers of %d ms\n", nbuf, ms);
    analyze("waveOutGetPosition", t, pos, n);
    analyze("WOM_DONE (buffers done)", t, done, n);
    printf("waveOutGetPosition is %.1f ms ahead of the buffers done (average)\n", ahead / n);
    waveOutReset(wo);
    waveOutClose(wo);
    return 0;
}

static int run_wasapi(int secs)
{
    WAVEFORMATEX fmt = {WAVE_FORMAT_PCM, 2, RATE, RATE * 4, 4, 16, 0};
    HANDLE event = CreateEventW(NULL, FALSE, FALSE, NULL);
    int n = 0, cap = secs * 1500;
    double *t = calloc(cap, sizeof(double)), *pos = calloc(cap, sizeof(double)), *qpc = calloc(cap, sizeof(double));
    double start, last_fill = 0;
    IMMDeviceEnumerator *devices;
    IMMDevice *device;
    IAudioClient *client;
    IAudioRenderClient *render;
    IAudioClock *clock;
    REFERENCE_TIME period, min_period;
    UINT64 clock_freq, p, stamp;
    UINT32 size, padding;
    BYTE *data;
    HRESULT hr;

    CoInitializeEx(NULL, COINIT_MULTITHREADED);
    if (FAILED(hr = CoCreateInstance(&CLSID_MMDeviceEnumerator, NULL, CLSCTX_ALL, &IID_IMMDeviceEnumerator,
                                     (void **)&devices)) ||
        FAILED(hr = IMMDeviceEnumerator_GetDefaultAudioEndpoint(devices, eRender, eConsole, &device)) ||
        FAILED(hr = IMMDevice_Activate(device, &IID_IAudioClient, CLSCTX_ALL, NULL, (void **)&client)) ||
        FAILED(hr = IAudioClient_GetDevicePeriod(client, &period, &min_period)) ||
        FAILED(hr = IAudioClient_Initialize(client, AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_EVENTCALLBACK |
                                            AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM, 300000, 0, &fmt, NULL)) ||
        FAILED(hr = IAudioClient_SetEventHandle(client, event)) ||
        FAILED(hr = IAudioClient_GetBufferSize(client, &size)) ||
        FAILED(hr = IAudioClient_GetService(client, &IID_IAudioRenderClient, (void **)&render)) ||
        FAILED(hr = IAudioClient_GetService(client, &IID_IAudioClock, (void **)&clock)) ||
        FAILED(hr = IAudioClock_GetFrequency(clock, &clock_freq)))
    {
        printf("WASAPI failed: %#lx\n", hr);
        return 1;
    }
    printf("WASAPI shared, device period %.2f ms, buffer of %u frames\n", period / 1e4, size);
    IAudioRenderClient_GetBuffer(render, size, &data);
    tone((short *)data, size);
    IAudioRenderClient_ReleaseBuffer(render, size, 0);
    IAudioClient_Start(client);
    for (start = now_ms(); n < cap && now_ms() - start < (secs + 0.5) * 1000.0;)
    {
        if (WaitForSingleObject(event, 0) == WAIT_OBJECT_0 || now_ms() - last_fill > 5)
        {
            IAudioClient_GetCurrentPadding(client, &padding);
            if (size > padding && SUCCEEDED(IAudioRenderClient_GetBuffer(render, size - padding, &data)))
            {
                tone((short *)data, size - padding);
                IAudioRenderClient_ReleaseBuffer(render, size - padding, 0);
            }
            last_fill = now_ms();
        }
        IAudioClock_GetPosition(clock, &p, &stamp);
        if (now_ms() - start >= 500)
        {
            t[n] = now_ms();
            pos[n] = p * 1000.0 / clock_freq;
            /* a player that moves the position on by the time since its time stamp (100 ns units of the counter) */
            qpc[n] = pos[n] + (t[n] - stamp / 1e4);
            n++;
        }
        Sleep(1);
    }
    analyze("IAudioClock position", t, pos, n);
    analyze("position + time since its time stamp", t, qpc, n);
    IAudioClient_Stop(client);
    return 0;
}

int main(int argc, char **argv)
{
    QueryPerformanceFrequency(&freq);
    timeBeginPeriod(1);
    SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_TIME_CRITICAL);
    if (argc > 1 && !strcmp(argv[1], "wasapi"))
        return run_wasapi(argc > 2 ? atoi(argv[2]) : 10);
    if (argc > 1 && strcmp(argv[1], "mme"))
    {
        printf("usage: avclock mme [BUFFERS] [MS] [SECONDS] | avclock wasapi [SECONDS]\n");
        return 2;
    }
    return run_mme(argc > 2 ? atoi(argv[2]) : 3, argc > 3 ? atoi(argv[3]) : 10, argc > 4 ? atoi(argv[4]) : 10);
}
