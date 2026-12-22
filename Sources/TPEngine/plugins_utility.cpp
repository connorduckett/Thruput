// Meters, analysers, tuner and signal generator. Audio passes through unchanged except in the generator.
#include "plugin.h"

namespace tp {
namespace {
struct Tuner : Plugin {
    PitchDetect p; void prepare() override { p.prepare(sr); }
    void process(float **c, int nch, int n, const float *const *) override {
        for (int i = 0; i < n; i++) p.push(c[0][i] + (nch > 1 ? c[1][i] : 0));
        const bool v = p.conf > .7f && p.hz > 25; meter[1].store(v ? p.hz : 0); if (v) meter[2].store(69 + 12 * std::log2(p.hz / P(0)));
        if (on(1)) for (int k = 0; k < nch; k++) std::fill(c[k], c[k] + n, 0.f);
    }
};
struct SignalGen : Plugin {
    double ph = 0, sw = 0; Noise nz; float g = 0;
    void process(float **c, int nch, int n, const float *const *) override {
        const float tg = on(0) ? dbToLin(P(3)) : 0, s = coef(10, sr); const int t = choice(1);
        for (int i = 0; i < n; i++) {
            g = tg + s * (g - tg); double f = P(2); if (t == 3) { sw += 1 / (sr * P(4)); if (sw >= 1) sw -= 1; f = 20 * std::pow(1000.0, sw); } ph += f / sr; ph -= std::floor(ph);
            const float x = (t == 1 ? nz.pink() * 1.4f : t == 2 ? nz.white() : (float)std::sin(2 * kPi * ph)) * g; for (int k = 0; k < nch; k++) c[k][i] = on(5) ? c[k][i] + x : x;
        }
    }
};
/// Chromagram matched against major and minor key profiles.
struct KeyFinder : Plugin {
    std::unique_ptr<FFT> f; std::vector<float> b, w, re, im, x; int pos = 0; double ch[12] = {};
    void prepare() override { f = std::make_unique<FFT>(13); b.assign(8192, 0); w = b; x = b; re.assign(4096, 0); im = re; for (int i = 0; i < 8192; i++) w[i] = .5f - .5f * std::cos(2 * (float)kPi * i / 8192); }
    bool was = false;
    void process(float **c, int nch, int n, const float *const *) override {
        if (on(0) && !was) std::fill(ch, ch + 12, 0.0); was = on(0);
        for (int i = 0; i < n; i++) { b[pos] = c[0][i] + (nch > 1 ? c[1][i] : 0); if (++pos == 8192) { analyse(); std::memmove(b.data(), b.data() + 4096, 4096 * 4); pos = 4096; } }
    }
    void analyse() {
        vDSP_vmul(b.data(), 1, w.data(), 1, x.data(), 1, 8192); f->fwd(x.data(), re.data(), im.data()); double fr[12] = {}, tot = 0;
        for (int i = 14; i < 700; i++) { const double hz = i * sr / 8192, m = std::sqrt(re[i] * re[i] + im[i] * im[i]); if (hz < 80 || hz > 3500) continue; const int pc = ((int)std::lround(12 * std::log2(hz / 440) + 69) % 12 + 12) % 12; fr[pc] += m * m / hz; tot += m * m / hz; }
        if (tot < 1e-6) return; for (int i = 0; i < 12; i++) ch[i] = ch[i] * .985 + std::sqrt(fr[i] / tot);
        static const double mj[] = {6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88}, mn[] = {6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17}; double best = -2, second = -2; int bi = 0;
        for (int k = 0; k < 24; k++) { const double *p = k < 12 ? mj : mn; double mx = 0, my = 0, xy = 0, xx = 0, yy = 0; for (int i = 0; i < 12; i++) { mx += ch[i] / 12; my += p[i] / 12; } for (int i = 0; i < 12; i++) { const double a = ch[(i + k) % 12] - mx, q = p[i] - my; xy += a * q; xx += a * a; yy += q * q; } const double r = xy / std::sqrt(xx * yy + 1e-12); if (r > best) { second = best; best = r; bi = k; } else second = std::max(second, r); }
        meter[1].store(bi + 1); meter[2].store((float)std::clamp((best - second) * 6 + best * .4, 0.0, 1.0)); double m = *std::max_element(ch, ch + 12); for (int i = 0; i < 12; i++) meter[3 + i].store((float)(ch[i] / (m + 1e-9)));
    }
};
/// Peak, RMS and correlation; the editor draws spectrum and stereo position from the tap.
struct Analyzer : Plugin {
    float pk[2] = {}, ms[2] = {}, xy = 0;
    Analyzer() { levelMeters = 4; }
    void process(float **c, int nch, int n, const float *const *) override {
        const float r = coef(300, sr), d = coef(600, sr);
        for (int i = 0; i < n; i++) { const float a = c[0][i], b = c[nch - 1][i]; ms[0] = a * a + r * (ms[0] - a * a); ms[1] = b * b + r * (ms[1] - b * b); xy = a * b + r * (xy - a * b); pk[0] = std::max(std::fabs(a), pk[0] * d); pk[1] = std::max(std::fabs(b), pk[1] * d); }
        for (int k = 0; k < 2; k++) { meter[1 + k].store(linToDb(pk[k])); meter[3 + k].store(.5f * linToDb(ms[k]) ); } meter[5].store(xy / (std::sqrt(ms[0] * ms[1]) + 1e-9f));
    }
};
struct VU : Plugin {
    float v[2] = {};
    VU() { levelMeters = 2; }
    void process(float **c, int nch, int n, const float *const *) override {   // 300 ms average-responding ballistics
        const float r = coef(65, sr); for (int k = 0; k < 2; k++) { const float *x = c[k < nch ? k : 0]; for (int i = 0; i < n; i++) v[k] = std::fabs(x[i]) + r * (v[k] - std::fabs(x[i])); meter[1 + k].store(linToDb(v[k] * 1.5708f / 1.41421f) - P(0) + P(1)); }
    }
};
} // namespace
void registerUtility(std::vector<PluginDef> &v) {
    const char *U = "Utility";
    v.push_back({"analyzer", "Stereo Analyzer", U, "PAZ Analyzer", "Spectrum, stereo position, peak, RMS and correlation.", TP_UI_ANALYZER, false, false, {pick("Display", "Response", "Fast|Medium|Slow", 1)}, make<Analyzer>()});
    v.push_back({"vu", "VU", U, "VU Meter", "Average level meter with adjustable headroom.", TP_UI_VU, false, false, {lin("Meter", "Headroom", -24, 0, -18, "dB"), lin("Meter", "Calibration", -6, 6, 0, "dB")}, make<VU>()});
    v.push_back({"tuner", "Tuner", U, "GTR3 Tuner", "Chromatic tuner.", TP_UI_TUNER, false, false, {lin("Tuner", "Reference", 415, 465, 440, "Hz"), tog("Tuner", "Mute", false)}, make<Tuner>()});
    v.push_back({"keyfinder", "Key Finder", U, "Key Detector", "Estimates the musical key of whatever is playing.", TP_UI_KEY, false, false, {tog("Detect", "Restart", false)}, make<KeyFinder>()});
    v.push_back({"signalgen", "Signal Generator", U, "eMo Generator", "Sine, pink noise, white noise and sweep for system checks.", TP_UI_KNOBS, false, false, {tog("Generator", "Generate", false), pick("Generator", "Signal", "Sine|Pink|White|Sweep", 1), lg("Generator", "Freq", 20, 20000, 1000), lin("Generator", "Level", -80, 0, -20, "dB"), lg("Generator", "Sweep Time", 1, 60, 10, "s"), tog("Generator", "Add to Input", false)}, make<SignalGen>()});
}
} // namespace tp
