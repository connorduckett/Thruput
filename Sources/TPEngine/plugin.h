// Plugin base class and registry.
#pragma once
#include "dsp.h"
#include "include/TPEngine.h"
#include <atomic>
#include <functional>
#include <string>

namespace tp {

struct Param { std::string name, unit, group; int type = TP_P_LINEAR; float min = 0, max = 1, def = 0; std::string choices; };

constexpr int kMaxParams = 96, kMeters = 16, kTap = 16384, kDetector = 15;   // meter 15: what a dynamics plugin's detector hears, in dB

struct PluginDef;

class Plugin {
public:
    const PluginDef *def = nullptr;
    std::atomic<float> par[kMaxParams];
    std::atomic<float> meter[kMeters];
    int levelMeters = 0;                 // meters 1...levelMeters are in dB and rest at silence
    std::atomic<bool> bypass{false};
    double sr = 48000;

    virtual ~Plugin() = default;
    virtual void prepare() {}
    /// In-place. nch is 1 or 2. sc is an external key (stereo) or null.
    virtual void process(float **c, int nch, int n, const float *const *sc) = 0;
    virtual int latency() const { return 0; }
    /// Response shown in the editor, in dB. Called from the UI thread.
    virtual float response(float) const { return 0; }
    /// Control-thread hook after a parameter edit, for work too heavy for the audio thread.
    virtual void changed() {}
    virtual void loadIR(const std::vector<float> &, const std::vector<float> &) {}
    /// Settled output level for a detector level, both in dB: the curve on a compressor's screen.
    virtual float transfer(float db) const { return db; }
    /// Copies anything a second instance needs beyond its parameters, such as a loaded impulse.
    virtual void copyUser(const Plugin &) {}

    float P(int i) const { return par[i].load(std::memory_order_relaxed); }
    bool on(int i) const { return P(i) > 0.5f; }
    int choice(int i) const { return (int)(P(i) + 0.5f); }

    // Editor tap
    std::atomic<bool> tapOn{false}; std::atomic<uint32_t> tapPos{0}; std::vector<float> tap[2]; std::atomic<float> inPeak[2]{};

    void init(double rate);
    void run(float **c, int nch, int n, const float *const *sc);   // bypass handling + tap around process()
private:
    float bypassMix = 0; Delay dry[2]; std::vector<float> dryBuf[2];
};

struct PluginDef {
    std::string uid, name, category, inspired, info;
    int ui = TP_UI_KNOBS;
    bool stereoOut = false, sidechain = false;
    std::vector<Param> params;
    std::function<Plugin *()> make;
    int bandBase = 0, bandStride = 0, bandCount = 0, bandOn = -1, bandType = -1, bandFreq = -1, bandGain = -1, bandQ = -1;
};

const std::vector<PluginDef> &registry();
Plugin *makePlugin(int index, double sr);

// Parameter shorthands
inline Param lin(const char *g, const char *n, float a, float b, float d, const char *u = "") { return {n, u, g, TP_P_LINEAR, a, b, d, ""}; }
inline Param lg(const char *g, const char *n, float a, float b, float d, const char *u = "Hz") { return {n, u, g, TP_P_LOG, a, b, d, ""}; }
inline Param tog(const char *g, const char *n, bool d) { return {n, "", g, TP_P_TOGGLE, 0, 1, d ? 1.f : 0.f, ""}; }
inline Param pick(const char *g, const char *n, const char *opts, int d = 0) {
    int c = 1; for (const char *p = opts; *p; p++) c += *p == '|';
    return {n, "", g, TP_P_CHOICE, 0, (float)(c - 1), (float)d, opts};
}
template <class T> std::function<Plugin *()> make() { return [] { return new T; }; }

void registerEQ(std::vector<PluginDef> &);
void registerDynamics(std::vector<PluginDef> &);
void registerTone(std::vector<PluginDef> &);
void registerSpace(std::vector<PluginDef> &);
void registerUtility(std::vector<PluginDef> &);

} // namespace tp
