// DSP building blocks shared by the plugins.
#pragma once
#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <memory>
#include <vector>

namespace tp {

constexpr double kPi = 3.14159265358979323846;
inline float dbToLin(float db) { return db <= -100.f ? 0.f : std::exp(db * 0.11512925464970229f); }
inline float linToDb(float x) { return 8.685889638065037f * std::log(std::max(x, 1e-9f)); }
inline float clampf(float x, float a, float b) { return x < a ? a : (x > b ? b : x); }
inline float lerp(float a, float b, float t) { return a + (b - a) * t; }
/// One-pole coefficient reaching ~63% in `ms`.
inline float coef(float ms, double sr) { return ms <= 0.f ? 0.f : (float)std::exp(-1.0 / (ms * 0.001 * sr)); }

// ---------------------------------------------------------------- filters
enum class F { LP, HP, BP, Bell, LowShelf, HighShelf, Notch, AllPass };

/// Zero-delay state-variable filter; stays stable while its parameters move.
struct SVF {
    double a1 = 0, a2 = 0, a3 = 0, m0 = 1, m1 = 0, m2 = 0, g = 0, k = 1;
    double z1[2] = {}, z2[2] = {};
    double sr = 48000;

    void set(F t, double f, double gainDb, double q, double rate) {
        sr = rate;
        f = std::clamp(f, 5.0, rate * 0.49);
        q = std::max(q, 0.05);
        double A = std::pow(10.0, gainDb / 40.0);
        g = std::tan(kPi * f / rate);
        k = 1 / q;
        switch (t) {
        case F::LP: m0 = 0; m1 = 0; m2 = 1; break;
        case F::HP: m0 = 1; m1 = -k; m2 = -1; break;
        case F::BP: m0 = 0; m1 = k; m2 = 0; break;
        case F::Notch: m0 = 1; m1 = -k; m2 = 0; break;
        case F::AllPass: m0 = 1; m1 = -2 * k; m2 = 0; break;
        case F::Bell: k = 1 / (q * A); m0 = 1; m1 = k * (A * A - 1); m2 = 0; break;
        case F::LowShelf: g /= std::sqrt(A); m0 = 1; m1 = k * (A - 1); m2 = A * A - 1; break;
        case F::HighShelf: g *= std::sqrt(A); m0 = A * A; m1 = k * (1 - A) * A; m2 = 1 - A * A; break;
        }
        a1 = 1 / (1 + g * (g + k)); a2 = g * a1; a3 = g * a2;
    }
    inline float tick(float x, int c) {
        double v3 = x - z2[c];
        double v1 = a1 * z1[c] + a2 * v3;
        double v2 = z2[c] + a2 * z1[c] + a3 * v3;
        z1[c] = 2 * v1 - z1[c]; z2[c] = 2 * v2 - z2[c];
        return (float)(m0 * x + m1 * v1 + m2 * v2);
    }
    void run(float *x, int n, int c) { for (int i = 0; i < n; i++) x[i] = tick(x[i], c); }
    void reset() { z1[0] = z1[1] = z2[0] = z2[1] = 0; }
    /// Magnitude at f, in dB.
    float magDb(double f) const {
        double w = std::tan(kPi * std::min(f, sr * 0.499) / sr) / g;   // s = jw
        double re = 1 - w * w, im = k * w, den = re * re + im * im;
        double nr = m0 * re + m2, ni = m0 * im + m1 * w;
        return (float)(10 * std::log10(std::max((nr * nr + ni * ni) / den, 1e-20)));
    }
};

/// Butterworth high/low-pass with selectable slope: 12, 24, 36 or 48 dB/oct.
struct Slope {
    SVF s[4]; int stages = 0;
    void set(bool hp, double f, int nStages, double sr) {
        stages = std::clamp(nStages, 0, 4);
        for (int i = 0; i < stages; i++) {
            double q = 1 / (2 * std::cos(kPi * (2 * i + 1) / (4.0 * stages)));
            s[i].set(hp ? F::HP : F::LP, f, 0, q, sr);
        }
    }
    inline float tick(float x, int c) { for (int i = 0; i < stages; i++) x = s[i].tick(x, c); return x; }
    float magDb(double f) const { float d = 0; for (int i = 0; i < stages; i++) d += s[i].magDb(f); return d; }
    void reset() { for (auto &x : s) x.reset(); }
};

struct OnePole {   // simple 6 dB/oct
    float a = 0, z[2] = {};
    void lp(double f, double sr) { a = (float)std::exp(-2 * kPi * std::min(f, sr * 0.49) / sr); }
    inline float low(float x, int c) { return z[c] = x + a * (z[c] - x) + 1e-20f; }
    inline float high(float x, int c) { return x - low(x, c); }
};

struct DCBlock {
    float x1[2] = {}, y1[2] = {};
    inline float tick(float x, int c) { float y = x - x1[c] + 0.9993f * y1[c]; x1[c] = x; return y1[c] = y; }
};

/// Phase-coherent Linkwitz-Riley band splitter: the bands sum back to flat magnitude.
template <int MAXB> struct Splitter {
    SVF lp[MAXB][2], hp[MAXB][2], ap[MAXB][MAXB];
    int bands = 1;
    void set(const float *xo, int nBands, double sr) {
        bands = nBands;
        for (int i = 0; i < bands - 1; i++) {
            for (int s = 0; s < 2; s++) { lp[i][s].set(F::LP, xo[i], 0, M_SQRT1_2, sr); hp[i][s].set(F::HP, xo[i], 0, M_SQRT1_2, sr); }
            for (int b = 0; b < i; b++) ap[b][i].set(F::AllPass, xo[i], 0, M_SQRT1_2, sr);
        }
    }
    inline void tick(float x, int c, float *out) {
        for (int i = 0; i < bands - 1; i++) {
            float l = lp[i][1].tick(lp[i][0].tick(x, c), c);
            x = hp[i][1].tick(hp[i][0].tick(x, c), c);
            for (int j = i + 1; j < bands - 1; j++) l = ap[i][j].tick(l, c);
            out[i] = l;
        }
        out[bands - 1] = x;
    }
};

// ---------------------------------------------------------------- dynamics
/// Smooths a gain-reduction signal in dB (values <= 0) with attack/release and optional program-dependent release.
struct GRSmooth {
    float gr = 0, slow = 0;
    inline float tick(float target, float att, float rel, bool autoRel = false, float slowRel = 0) {
        if (autoRel) {   // fast release rides on top of a slow average, so sustained material recovers gently
            slow = target + (target < slow ? 0.9997f : slowRel) * (slow - target);
            float floor_ = std::min(target, slow * 0.6f);
            gr = floor_ + (floor_ < gr ? att : rel) * (gr - floor_);
        } else gr = target + (target < gr ? att : rel) * (gr - target);
        return gr;
    }
};
/// Static curve: gain change in dB for a level in dB.
inline float compCurve(float level, float thr, float ratio, float knee) {
    float over = level - thr, slope = 1 / ratio - 1;
    if (knee > 0 && std::fabs(over) * 2 < knee) { float t = over + knee * 0.5f; return slope * t * t / (2 * knee); }
    return over > 0 ? slope * over : 0;
}

/// Brick-wall look-ahead gain computer. Output never exceeds the ceiling given the matching delay.
struct Lookahead {
    int W = 64, pos = 0; std::vector<float> win, box; double sum = 0;
    float hold = 1, slowEnv = 1;
    void prepare(int w) { W = std::max(2, w); win.assign(W, 1); box.assign(W, 1); sum = W; pos = 0; hold = slowEnv = 1; minV = 1; minAge = 0; }
    float minV = 1; int minAge = 0;
    inline float tick(float need, float rel, bool arc) {
        win[pos] = need;
        if (need <= minV) { minV = need; minAge = 0; }
        else if (++minAge >= W) {   // the previous minimum left the window
            minV = 1e9f;
            for (int i = 0; i < W; i++) { int age = (pos - i + W) % W; if (win[i] < minV || (win[i] == minV && age < minAge)) { minV = win[i]; minAge = age; } }
        }
        float r = rel;
        if (arc) { slowEnv += (minV - slowEnv) * 0.00005f; r = lerp(rel, 0.99997f, clampf((1 - slowEnv) * 1.6f, 0, 0.9f)); }
        hold = std::min(minV, minV + r * (hold - minV));
        sum += hold - box[pos]; box[pos] = hold;
        if (++pos == W) { pos = 0; sum = 0; for (float b : box) sum += b; }
        return std::min(1.f, (float)(sum / W));
    }
};

// ---------------------------------------------------------------- saturation
/// tanh with first-order antiderivative anti-aliasing.
struct Tanh {
    float x1[2] = {};
    static inline double lc(double x) { x = std::fabs(x); return x + std::log1p(std::exp(-2 * x)) - 0.6931471805599453; }
    inline float tick(float x, int c) {
        double d = (double)x - x1[c], y;
        if (std::fabs(d) < 1e-3) y = std::tanh(0.5 * ((double)x + x1[c]));
        else y = (lc(x) - lc(x1[c])) / d;
        x1[c] = x;
        return (float)y;
    }
};

// ---------------------------------------------------------------- delay / modulation
struct Delay {
    std::vector<float> b; int mask = 0, w = 0;
    void prepare(int maxN) { int s = 1; while (s < maxN + 8) s <<= 1; b.assign(s, 0); mask = s - 1; w = 0; }
    inline void push(float x) { w = (w + 1) & mask; b[w] = x; }
    inline float at(int d) const { return b[(w - d) & mask]; }
    inline float read(float d) const {   // cubic interpolation, d >= 1
        d = clampf(d, 1, (float)mask - 4);
        int i = (int)d; float f = d - i;
        float a = at(i - 1), y0 = at(i), y1 = at(i + 1), y2 = at(i + 2);
        float c1 = 0.5f * (y1 - a), c2 = a - 2.5f * y0 + 2 * y1 - 0.5f * y2, c3 = 0.5f * (y2 - a) + 1.5f * (y0 - y1);
        return ((c3 * f + c2) * f + c1) * f + y0;
    }
    void clear() { std::fill(b.begin(), b.end(), 0.f); }
};

struct LFO {
    double ph = 0;
    inline void step(double hz, double sr) { ph += hz / sr; ph -= std::floor(ph); }
    inline float sine(double off = 0) const { return (float)std::sin(2 * kPi * (ph + off)); }
    float shape(int s, double off = 0) const {   // sine, triangle, saw, square
        double p = ph + off; p -= std::floor(p);
        switch (s) { case 1: return (float)(4 * std::fabs(p - 0.5) - 1); case 2: return (float)(2 * p - 1);
                     case 3: return p < 0.5 ? 1.f : -1.f; default: return (float)std::sin(2 * kPi * p); }
    }
};

struct Noise {
    uint32_t s = 0x1234567; float b0 = 0, b1 = 0, b2 = 0;
    inline float white() { s ^= s << 13; s ^= s >> 17; s ^= s << 5; return (float)(int32_t)s * 4.656613e-10f; }
    inline float pink() {
        float w = white();
        b0 = 0.99765f * b0 + w * 0.0990460f; b1 = 0.963f * b1 + w * 0.2965164f; b2 = 0.57f * b2 + w * 1.0526913f;
        return (b0 + b1 + b2 + w * 0.1848f) * 0.2f;
    }
};

/// Two-tap crossfading pitch shifter. With a detected period it splices pitch-synchronously.
struct Shifter {
    Delay d; double ph = 0; float win = 2048;
    void prepare(double sr) { d.prepare((int)(sr * 0.12)); win = (float)(sr * 0.045); }
    inline float tick(float x, double ratio, float period = 0) {
        d.push(x);
        float w = win;
        if (period > 8) w = period * std::max(1.f, std::floor(win * 0.5f / period)) * 2;
        ph += (1 - ratio) / w; ph -= std::floor(ph);
        float p = (float)ph, p2 = p + 0.5f; if (p2 >= 1) p2 -= 1;
        float g = 0.5f - 0.5f * std::cos(2 * (float)kPi * p);
        return d.read(p * w + 2) * g + d.read(p2 * w + 2) * (1 - g);
    }
};

/// Pitch correction for one voice. A single read head moves through a short delay, and when it has drifted half a cycle it
/// steps back exactly one cycle with a short crossfade. With no correction it is a plain fixed delay, so breaths and
/// consonants pass untouched. `center` is the average delay in samples.
struct Retune {
    static constexpr int TAPS = 16, PH = 256;
    static const float *kernel() {   // windowed-sinc fractional delay, unity at DC in every phase
        static const std::vector<float> t = [] { std::vector<float> v((PH + 1) * TAPS); for (int p = 0; p <= PH; p++) { double sum = 0; for (int i = 0; i < TAPS; i++) { const double x = i - (TAPS / 2 - 1) - (double)p / PH, y = kPi * x, w = 0.5 + 0.5 * std::cos(kPi * x / (TAPS / 2)); sum += v[p * TAPS + i] = (float)((std::fabs(x) < 1e-9 ? 1 : std::sin(y) / y) * std::max(0.0, w)); } for (int i = 0; i < TAPS; i++) v[p * TAPS + i] /= (float)sum; } return v; }();
        return t.data();
    }
    Delay d; const float *k = nullptr; double pos = 0, from = 0; int center = 0, fade = 0, len = 1, wait = 0;
    void prepare(int c) { center = c; d.prepare(c * 3); k = kernel(); pos = from = c; fade = wait = 0; len = 1; }
    float read(double x) const { const int i = (int)x; const float *c = k + (int)((x - i) * PH + .5) * TAPS; float y = 0; for (int j = 0; j < TAPS; j++) y += c[j] * d.at(i + j - (TAPS / 2 - 1)); return y; }
    /// How alike the signal is at two delays, -1 to 1.
    float match(int a, int b, int n) const { float xy = 0, xx = 1e-12f, yy = 1e-12f; for (int i = 0; i < n; i += 2) { const float x = d.at(a + i), y = d.at(b + i); xy += x * y; xx += x * x; yy += y * y; } return xy / std::sqrt(xx * yy); }
    void splice(float period) {
        const double off = pos - center; const int dir = off > 0 ? -1 : 1, a = (int)pos, n = clampi((int)period, 64, 512), P = (int)(period + .5f), r = std::max(2, P / 40); float best = -2; int at = P;
        for (int s = P - r; s <= P + r; s++) { const int b = a + dir * s; if (b < TAPS) continue; const float m = match(a, b, n); if (m > best) { best = m; at = s; } }
        if (best < .8f && std::fabs(off) < period) { wait = 64; return; }   // a consonant or a bend: try again shortly
        from = pos; pos += dir * at; len = fade = clampi(P, 96, 480);
    }
    static int clampi(int v, int a, int b) { return v < a ? a : v > b ? b : v; }
    float tick(float x, double ratio, float period) {
        d.push(x); const double lo = TAPS, hi = center * 2.0; pos = std::min(hi, std::max(lo, pos + 1 - ratio)); if (wait > 0) wait--;
        if (fade <= 0 && wait <= 0 && period > 8 && std::fabs(pos - center) > period * .52) splice(std::min(period, center * .9f));
        float y = read(pos); if (fade > 0) { from = std::min(hi, std::max(lo, from + 1 - ratio)); const float g = .5f - .5f * std::cos((float)kPi * fade / len); y = lerp(y, read(from), g); fade--; } return y;
    }
};

/// Fundamental detector (normalised difference on a decimated signal).
struct PitchDetect {
    static constexpr int DEC = 4, WIN = 640, MAXLAG = 240;
    std::vector<float> buf; int w = 0, dc = 0, hop = 0; float acc = 0; double sr = 48000;
    float hz = 0, conf = 0; SVF lp;
    void prepare(double rate) { sr = rate; buf.assign(2048, 0); w = dc = hop = 0; hz = conf = 0; lp.set(F::LP, 1500, 0, 0.7, rate); lp.reset(); }
    void push(float x) {
        x = lp.tick(x, 0);
        if (++dc < DEC) return;
        dc = 0; buf[w = (w + 1) & 2047] = x;
        if (++hop >= 128) { hop = 0; analyse(); }
    }
    void analyse() {
        float t[WIN + MAXLAG];
        for (int i = 0; i < WIN + MAXLAG; i++) t[i] = buf[(w - (WIN + MAXLAG) + 1 + i) & 2047];
        float e = 0; vDSP_svesq(t, 1, &e, WIN);
        if (e / WIN < 1e-7f) { conf *= 0.5f; return; }
        double fs = sr / DEC; int minLag = (int)(fs / 1100), maxLag = std::min(MAXLAG - 1, (int)(fs / 55));
        float dn[MAXLAG]; float run = 0; dn[0] = 1; int best = 0;
        for (int L = 1; L <= maxLag; L++) {
            float s; vDSP_distancesq(t, 1, t + L, 1, &s, WIN);
            run += s; dn[L] = run > 0 ? s * L / run : 1;
        }
        for (int L = std::max(2, minLag); L < maxLag; L++) if (dn[L] < 0.15f && dn[L] <= dn[L + 1]) { best = L; break; }
        if (!best) { conf *= 0.6f; return; }
        float a = dn[best - 1], b = dn[best], c = dn[best + 1], den = a - 2 * b + c;
        float frac = std::fabs(den) > 1e-9f ? 0.5f * (a - c) / den : 0;
        hz = (float)(fs / (best + frac)); conf = 1 - b;
    }
};

// ---------------------------------------------------------------- FFT convolution
struct FFT {
    int log2n, n; FFTSetup s;
    explicit FFT(int l) : log2n(l), n(1 << l), s(vDSP_create_fftsetup(l, kFFTRadix2)) {}
    ~FFT() { vDSP_destroy_fftsetup(s); }
    FFT(const FFT &) = delete;
    void fwd(const float *x, float *re, float *im) const {
        DSPSplitComplex z{re, im}; vDSP_ctoz((const DSPComplex *)x, 2, &z, 1, n / 2); vDSP_fft_zrip(s, &z, 1, log2n, FFT_FORWARD);
    }
    void inv(float *re, float *im, float *x) const {   // unscaled: multiply by 1/(2n) after fwd+inv, 1/(4n) after a product
        DSPSplitComplex z{re, im}; vDSP_fft_zrip(s, &z, 1, log2n, FFT_INVERSE); vDSP_ztoc(&z, 1, (DSPComplex *)x, 2, n / 2);
    }
};

/// Uniformly partitioned overlap-save convolution, several kernels sharing one input. Latency = B samples.
struct Convolver {
    int B = 512, parts = 0, kernels = 0, idx = 0, fill = 0;
    std::unique_ptr<FFT> fft;
    std::vector<float> xr, xi, hr, hi, in, tmp, yr, yi; std::vector<std::vector<float>> out;
    void prepare(int block, int maxLen, int nk) {
        B = block; parts = (maxLen + B - 1) / B; kernels = nk; idx = fill = 0;
        int l = 0; while ((1 << l) < 2 * B) l++;
        fft = std::make_unique<FFT>(l);
        xr.assign(parts * B, 0); xi = xr; hr.assign((size_t)parts * B * nk, 0); hi = hr;
        in.assign(2 * B, 0); tmp = in; yr.assign(B, 0); yi = yr; out.assign(nk, std::vector<float>(B, 0));
    }
    void setKernel(int k, const float *h, int len) {
        std::vector<float> t(2 * B);
        for (int p = 0; p < parts; p++) {
            std::fill(t.begin(), t.end(), 0.f);
            for (int i = 0; i < B && p * B + i < len; i++) t[i] = h[p * B + i];
            size_t o = ((size_t)k * parts + p) * B; fft->fwd(t.data(), &hr[o], &hi[o]);
        }
    }
    void block() {
        fft->fwd(in.data(), &xr[idx * B], &xi[idx * B]);
        std::memcpy(in.data(), in.data() + B, B * sizeof(float));
        float scale = 1.f / (8.f * B);
        for (int k = 0; k < kernels; k++) {
            std::fill(yr.begin(), yr.end(), 0.f); std::fill(yi.begin(), yi.end(), 0.f);
            float dc = 0, ny = 0;
            for (int p = 0; p < parts; p++) {
                int x = idx - p; if (x < 0) x += parts;
                size_t h = ((size_t)k * parts + p) * B;
                DSPSplitComplex X{&xr[x * B], &xi[x * B]}, H{&hr[h], &hi[h]}, Y{yr.data(), yi.data()};
                dc += X.realp[0] * H.realp[0]; ny += X.imagp[0] * H.imagp[0];
                vDSP_zvma(&X, 1, &H, 1, &Y, 1, &Y, 1, B);
            }
            yr[0] = dc; yi[0] = ny;
            fft->inv(yr.data(), yi.data(), tmp.data());
            vDSP_vsmul(tmp.data() + B, 1, &scale, out[k].data(), 1, B);
        }
        idx = (idx + 1) % parts;
    }
    /// Push one sample; o[k] receives each kernel's output, B samples late.
    inline void tick(float x, float *o) {
        for (int k = 0; k < kernels; k++) o[k] = out[k][fill];
        in[B + fill] = x;
        if (++fill == B) { fill = 0; block(); }
    }
};

// ---------------------------------------------------------------- reverb
/// 8-line feedback delay network with modulated, damped lines and input diffusion.
struct FDN {
    Delay line[8], pre[2], ap[4], er[2]; float lpz[8] = {}, lsz[8] = {}; LFO lfo; double sr = 48000;
    float len[8] = {}, g[8] = {}, damp = 0.3f, lowG = 1, diff = 0.6f, preN[2] = {1, 1}, lowA = 0; float erAmt = 0.3f, tail = 1, modN = 6;
    float erT[2][7] = {}, erG[7] = {};
    void prepare(double r) {
        sr = r;
        for (auto &l : line) l.prepare((int)(sr * 0.30));
        for (auto &p : pre) p.prepare((int)(sr * 0.5));
        for (auto &a : ap) a.prepare((int)(sr * 0.03));
        for (auto &e : er) e.prepare((int)(sr * 0.40));
        for (int i = 0; i < 8; i++) lpz[i] = lsz[i] = 0;
    }
    /// size 0.2..2, time in seconds, dampHz high-frequency corner, lowRatio scales low-frequency decay.
    void set(float size, float time, float dampHz, float lowRatio, float diffusion, float preMs, float erLevel, float tailLevel, float modMs) {
        static const float ms[8] = {31.7f, 37.3f, 41.9f, 47.1f, 53.9f, 61.3f, 67.1f, 73.7f};
        static const float e[2][7] = {{7.1f, 13.7f, 19.3f, 29.1f, 37.9f, 49.3f, 61.1f}, {8.3f, 11.9f, 22.7f, 26.3f, 41.3f, 46.1f, 66.7f}};
        for (int i = 0; i < 8; i++) {
            len[i] = clampf(ms[i] * size * 0.001f * (float)sr, 16, (float)sr * 0.28f);
            g[i] = std::pow(10.f, -3 * len[i] / ((float)sr * std::max(time, 0.05f)));
        }
        for (int c = 0; c < 2; c++) for (int i = 0; i < 7; i++) erT[c][i] = clampf(e[c][i] * size * 0.001f * (float)sr, 1, (float)sr * 0.38f);
        for (int i = 0; i < 7; i++) erG[i] = 0.75f * std::pow(0.8f, (float)i);
        damp = (float)std::exp(-2 * kPi * clampf(dampHz, 200, (float)sr * 0.45f) / sr);
        lowA = (float)std::exp(-2 * kPi * 250 / sr);
        lowG = clampf(lowRatio, 0.2f, 1.6f); diff = diffusion * 0.7f; preN[0] = preN[1] = std::max(1.f, preMs * 0.001f * (float)sr);
        erAmt = erLevel; tail = tailLevel; modN = modMs * 0.001f * (float)sr;
    }
    inline void tick(float inL, float inR, float &oL, float &oR) {
        pre[0].push(inL); pre[1].push(inR);
        float xl = pre[0].read(preN[0]), xr = pre[1].read(preN[1]);
        er[0].push(xl); er[1].push(xr);
        float eL = 0, eR = 0;
        for (int i = 0; i < 7; i++) { eL += er[i & 1].read(erT[0][i]) * erG[i]; eR += er[(i + 1) & 1].read(erT[1][i]) * erG[i]; }
        static const float apMs[4] = {4.77f, 3.59f, 12.73f, 9.31f};
        float d[2] = {xl, xr};
        for (int c = 0; c < 2; c++) for (int s = 0; s < 2; s++) {
            Delay &a = ap[c * 2 + s]; float z = a.at((int)((apMs[s * 2] + c * 0.7f) * 0.001f * sr));
            float v = d[c] - diff * z; a.push(v); d[c] = z + diff * v;
        }
        lfo.step(0.37, sr);
        float o[8], sum = 0;
        for (int i = 0; i < 8; i++) {
            float y = line[i].read(len[i] + modN * (1 + lfo.sine(i * 0.125)));
            lpz[i] = y + damp * (lpz[i] - y) + 1e-20f; y = lpz[i];
            lsz[i] = y + lowA * (lsz[i] - y) + 1e-20f;
            // Shift the low band's per-pass gain so its decay time scales by lowRatio; never above unity.
            float low = std::min(0.9995f, std::pow(g[i], 1 / lowG)) , hi = g[i];
            o[i] = lsz[i] * low + (y - lsz[i]) * hi; sum += o[i];
        }
        sum *= 0.25f;
        for (int i = 0; i < 8; i++) line[i].push(((i & 1) ? d[1] : d[0]) * 0.5f + o[i] - sum);
        oL = erAmt * eL + tail * (o[0] - o[2] + o[4] - o[6]) * 0.7f;
        oR = erAmt * eR + tail * (o[1] - o[3] + o[5] - o[7]) * 0.7f;
    }
};

} // namespace tp
