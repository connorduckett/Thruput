// CoreAudio devices. Different input and output devices are joined in a private aggregate with drift correction.
#include "engine.h"
#include <CoreAudio/CoreAudio.h>
#include <mach/mach_time.h>
#include <unistd.h>

namespace tp {
namespace {
struct Dev { AudioObjectID id = 0, agg = 0; AudioDeviceIOProcID proc = nullptr; bool running = false; int inAt = 0, ins = 0, outs = 0, buffer = 0, inLat = 0, outLat = 0; std::vector<float> ib, ob; std::vector<const float *> ip; std::vector<float *> op; double ticks = 1; std::string err; } D;

AudioObjectPropertyAddress adr(AudioObjectPropertySelector s, AudioObjectPropertyScope sc = kAudioObjectPropertyScopeGlobal) { return {s, sc, kAudioObjectPropertyElementMain}; }
template <class T> bool get(AudioObjectID o, AudioObjectPropertySelector s, T &v, AudioObjectPropertyScope sc = kAudioObjectPropertyScopeGlobal) { auto a = adr(s, sc); UInt32 n = sizeof v; return AudioObjectGetPropertyData(o, &a, 0, nullptr, &n, &v) == noErr; }
template <class T> OSStatus put(AudioObjectID o, AudioObjectPropertySelector s, const T &v) { auto a = adr(s); return AudioObjectSetPropertyData(o, &a, 0, nullptr, sizeof v, &v); }
std::string str(AudioObjectID o, AudioObjectPropertySelector s) { CFStringRef c = nullptr; if (!get(o, s, c) || !c) return ""; char b[512] = ""; CFStringGetCString(c, b, sizeof b, kCFStringEncodingUTF8); CFRelease(c); return b; }
std::vector<AudioObjectID> ids() { auto a = adr(kAudioHardwarePropertyDevices); UInt32 n = 0; AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, nullptr, &n); std::vector<AudioObjectID> v(n / sizeof(AudioObjectID)); AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, nullptr, &n, v.data()); return v; }
int channels(AudioObjectID o, bool in) { auto a = adr(kAudioDevicePropertyStreamConfiguration, in ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput); UInt32 n = 0; if (AudioObjectGetPropertyDataSize(o, &a, 0, nullptr, &n) || !n) return 0; std::vector<uint8_t> b(n); auto *l = (AudioBufferList *)b.data(); if (AudioObjectGetPropertyData(o, &a, 0, nullptr, &n, l)) return 0; int c = 0; for (UInt32 i = 0; i < l->mNumberBuffers; i++) c += l->mBuffers[i].mNumberChannels; return c; }
AudioObjectID find(const std::string &uid) { for (auto i : ids()) if (str(i, kAudioDevicePropertyDeviceUID) == uid) return i; return 0; }
int latency(AudioObjectID o, bool in) { const auto sc = in ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput; UInt32 a = 0, b = 0, c = 0; get(o, kAudioDevicePropertyLatency, a, sc); get(o, kAudioDevicePropertySafetyOffset, b, sc); auto p = adr(kAudioDevicePropertyStreams, sc); UInt32 n = 0; AudioObjectGetPropertyDataSize(o, &p, 0, nullptr, &n); if (n) { std::vector<AudioObjectID> s(n / 4); AudioObjectGetPropertyData(o, &p, 0, nullptr, &n, s.data()); get(s[0], kAudioStreamPropertyLatency, c); } return a + b + c; }
bool setRate(AudioObjectID o, double r) { Float64 now = 0; get(o, kAudioDevicePropertyNominalSampleRate, now); if (now == r) return true; if (put(o, kAudioDevicePropertyNominalSampleRate, (Float64)r)) return false; for (int i = 0; i < 200; i++) { get(o, kAudioDevicePropertyNominalSampleRate, now); if (now == r) return true; usleep(10000); } return false; }

OSStatus overload(AudioObjectID, UInt32, const AudioObjectPropertyAddress *, void *) { E().overloads++; return noErr; }

OSStatus io(AudioObjectID, const AudioTimeStamp *, const AudioBufferList *in, const AudioTimeStamp *, AudioBufferList *out, const AudioTimeStamp *, void *) {
    flushDenormals(); const uint64_t t0 = mach_absolute_time(); int n = 0;
    if (out && out->mNumberBuffers) n = out->mBuffers[0].mDataByteSize / 4 / std::max(1u, out->mBuffers[0].mNumberChannels); else if (in && in->mNumberBuffers) n = in->mBuffers[0].mDataByteSize / 4 / std::max(1u, in->mBuffers[0].mNumberChannels);
    n = std::min(n, TP_MAX_BLOCK); if (n <= 0) return noErr;
    int ch = -D.inAt; if (in) for (UInt32 b = 0; b < in->mNumberBuffers; b++) { const auto &x = in->mBuffers[b]; const float *p = (const float *)x.mData; for (UInt32 c = 0; c < x.mNumberChannels; c++, ch++) if (ch >= 0 && ch < D.ins) { float *d = &D.ib[(size_t)ch * TP_MAX_BLOCK]; if (p) for (int i = 0; i < n; i++) d[i] = p[i * x.mNumberChannels + c]; else std::fill(d, d + n, 0.f); } }
    E().process(D.ip.data(), D.ins, D.op.data(), D.outs, n);
    ch = 0; if (out) for (UInt32 b = 0; b < out->mNumberBuffers; b++) { auto &x = out->mBuffers[b]; float *p = (float *)x.mData; if (!p) { ch += x.mNumberChannels; continue; } for (UInt32 c = 0; c < x.mNumberChannels; c++, ch++) { const float *s = ch < D.outs ? D.op[ch] : nullptr; for (int i = 0; i < n; i++) p[i * x.mNumberChannels + c] = s ? s[i] : 0; } }
    const float l = (float)((mach_absolute_time() - t0) * D.ticks / (n / E().rate)), o = E().load; E().load.store(l > o ? l : o + (l - o) * 0.03f, std::memory_order_relaxed); return noErr;
}
void destroyAggregate() { if (D.agg) { AudioHardwareDestroyAggregateDevice(D.agg); D.agg = 0; } }
AudioObjectID aggregate(const std::string &in, const std::string &out) {
    auto S = [](const std::string &s) { return CFStringCreateWithCString(nullptr, s.c_str(), kCFStringEncodingUTF8); }; int one = 1, zero = 0; CFNumberRef y = CFNumberCreate(nullptr, kCFNumberIntType, &one), no = CFNumberCreate(nullptr, kCFNumberIntType, &zero); CFMutableArrayRef subs = CFArrayCreateMutable(nullptr, 0, &kCFTypeArrayCallBacks);
    for (int i = 0; i < 2; i++) {   // output first so its channels start at 0; the input device is the clock
        auto d = CFDictionaryCreateMutable(nullptr, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks); CFStringRef u = S(i ? in : out); CFDictionarySetValue(d, CFSTR(kAudioSubDeviceUIDKey), u); CFDictionarySetValue(d, CFSTR(kAudioSubDeviceDriftCompensationKey), i ? no : y); CFArrayAppendValue(subs, d); CFRelease(d); CFRelease(u);
    }
    auto d = CFDictionaryCreateMutable(nullptr, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks); CFStringRef u = S("app.thruput.aggregate." + std::to_string(getpid()) + "." + std::to_string(mach_absolute_time())), m = S(in);
    CFDictionarySetValue(d, CFSTR(kAudioAggregateDeviceUIDKey), u); CFDictionarySetValue(d, CFSTR(kAudioAggregateDeviceNameKey), CFSTR("Thruput I/O")); CFDictionarySetValue(d, CFSTR(kAudioAggregateDeviceIsPrivateKey), y); CFDictionarySetValue(d, CFSTR(kAudioAggregateDeviceMainSubDeviceKey), m); CFDictionarySetValue(d, CFSTR(kAudioAggregateDeviceSubDeviceListKey), subs);
    AudioObjectID a = 0; const OSStatus e = AudioHardwareCreateAggregateDevice(d, &a); for (CFTypeRef r : {(CFTypeRef)d, (CFTypeRef)u, (CFTypeRef)m, (CFTypeRef)subs, (CFTypeRef)y, (CFTypeRef)no}) CFRelease(r); return e ? 0 : a;
}
} // namespace
} // namespace tp

using namespace tp;
extern "C" {
int tp_devices(TPDevice *o, int max) {
    int n = 0; for (auto i : ids()) { if (n >= max) break; TPDevice d{}; d.inputs = channels(i, true); d.outputs = channels(i, false); if (!d.inputs && !d.outputs) continue; const auto u = str(i, kAudioDevicePropertyDeviceUID); if (u.rfind("app.thruput.aggregate", 0) == 0) continue; strlcpy(d.uid, u.c_str(), 256); strlcpy(d.name, str(i, kAudioObjectPropertyName).c_str(), 256); get(i, kAudioDevicePropertyNominalSampleRate, d.rate); o[n++] = d; } return n;
}
int tp_device_rates(const char *uid, double *o, int max) {
    const auto id = find(uid); if (!id) return 0; auto a = adr(kAudioDevicePropertyAvailableNominalSampleRates); UInt32 n = 0; AudioObjectGetPropertyDataSize(id, &a, 0, nullptr, &n); std::vector<AudioValueRange> v(n / sizeof(AudioValueRange)); AudioObjectGetPropertyData(id, &a, 0, nullptr, &n, v.data()); int k = 0;
    for (double r : {44100., 48000., 88200., 96000., 176400., 192000.}) for (auto &x : v) if (r >= x.mMinimum && r <= x.mMaximum) { if (k < max) o[k++] = r; break; } return k;
}
bool tp_default_output(char *u, int max) { AudioObjectID i = 0; if (!get(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice, i) || !i) return false; strlcpy(u, str(i, kAudioDevicePropertyDeviceUID).c_str(), max); return *u; }
void tp_audio_stop(void) {
    if (D.proc) { AudioDeviceStop(D.id, D.proc); AudioDeviceDestroyIOProcID(D.id, D.proc); D.proc = nullptr; auto a = adr(kAudioDeviceProcessorOverload); AudioObjectRemovePropertyListener(D.id, &a, overload, nullptr); } D.running = false; E().waitAudio(); E().stopWorkers(); destroyAggregate(); D.id = 0; E().load = 0;
}
const char *tp_audio_start(const char *inU, const char *outU, double rate, int buffer) {
    tp_stop(); tp_audio_stop(); auto fail = [](std::string s) { D.err = std::move(s); destroyAggregate(); D.id = 0; return D.err.c_str(); };
    const std::string in = inU ? inU : "", out = outU ? outU : ""; if (in.empty() && out.empty()) return fail("Choose an audio device in Settings.");
    const auto a = in.empty() ? 0 : find(in), b = out.empty() ? 0 : find(out); if (!in.empty() && !a) return fail("The input device isn't connected."); if (!out.empty() && !b) return fail("The output device isn't connected.");
    for (auto x : {a, b}) if (x && !setRate(x, rate)) return fail(str(x, kAudioObjectPropertyName) + " can't run at " + std::to_string((int)rate) + " Hz.");
    D.inAt = 0;
    if (a && b && a != b) { D.agg = aggregate(in, out); if (!D.agg) return fail("Couldn't combine the input and output devices."); D.id = D.agg; for (int i = 0; i < 150 && (channels(D.id, true) < channels(a, true) + channels(b, true) || channels(D.id, false) < channels(b, false)); i++) usleep(10000); setRate(D.id, rate); D.inAt = channels(b, true); D.ins = channels(a, true); D.outs = channels(b, false); }
    else { D.id = a ? a : b; D.ins = a ? channels(D.id, true) : 0; D.outs = b ? channels(D.id, false) : 0; }
    D.ins = std::min(D.ins, TP_MAX_IO); D.outs = std::min(D.outs, TP_MAX_IO);
    put(D.id, kAudioDevicePropertyBufferFrameSize, (UInt32)buffer); UInt32 bf = 0; get(D.id, kAudioDevicePropertyBufferFrameSize, bf); if (bf > TP_MAX_BLOCK) return fail("The device won't accept that buffer size."); D.buffer = (int)bf;
    D.inLat = D.ins ? latency(a ? a : D.id, true) + D.buffer : 0; D.outLat = D.outs ? latency(b ? b : D.id, false) + D.buffer : 0;
    D.ib.assign((size_t)std::max(1, D.ins) * TP_MAX_BLOCK, 0); D.ob.assign((size_t)std::max(1, D.outs) * TP_MAX_BLOCK, 0); D.ip.clear(); D.op.clear(); for (int i = 0; i < D.ins; i++) D.ip.push_back(&D.ib[(size_t)i * TP_MAX_BLOCK]); for (int i = 0; i < D.outs; i++) D.op.push_back(&D.ob[(size_t)i * TP_MAX_BLOCK]);
    mach_timebase_info_data_t tb; mach_timebase_info(&tb); D.ticks = 1e-9 * tb.numer / tb.denom; tp_offline_rate(rate);
    if (AudioDeviceCreateIOProcID(D.id, io, nullptr, &D.proc)) { D.proc = nullptr; return fail("Couldn't open the audio device."); }
    void *wg = nullptr; get(D.id, kAudioDevicePropertyIOThreadOSWorkgroup, wg); E().startWorkers(wg); auto p = adr(kAudioDeviceProcessorOverload); AudioObjectAddPropertyListener(D.id, &p, overload, nullptr);
    if (AudioDeviceStart(D.id, D.proc)) { tp_audio_stop(); return fail("The audio device didn't start."); } D.running = true; return nullptr;
}
void tp_status(TPStatus *o) {
    auto &e = E(); if (D.running) { UInt32 alive = 1; get(D.id, kAudioDevicePropertyDeviceIsAlive, alive); Float64 r = e.rate; get(D.id, kAudioDevicePropertyNominalSampleRate, r); if (!alive || std::fabs(r - e.rate) > 1) { tp_stop(); tp_audio_stop(); } }
    int ml = 0; for (auto *s : e.strips) if (s && s->kind == TP_MASTER) { ml = s->outLatency; break; } *o = {D.running, e.rate, D.buffer, D.ins, D.outs, D.inLat, D.outLat, ml, e.load, e.overloads, e.underruns, e.recOverflow, e.writeErrors};
}
}
