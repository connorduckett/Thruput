// Equalisers, filters and channel strips.
#include "plugin.h"

namespace tp {
namespace {

const char *kTypes = "Bell|Low Shelf|High Shelf|Low Cut|High Cut|Notch";
F typeOf(int t) { static const F m[] = {F::Bell, F::LowShelf, F::HighShelf, F::HP, F::LP, F::Notch}; return m[std::clamp(t, 0, 5)]; }

// Parameter layout shared by the parametric EQs
enum { OUT, HP_ON, HP_F, HP_S, LP_ON, LP_F, LP_S, BANDS };
enum { B_ON, B_TYPE, B_F, B_G, B_Q, B_THR, B_RNG, B_ATT, B_REL };

struct ParaEQ : Plugin {
    int nb, stride; bool dyn;
    SVF f[10], det[10]; Slope hp, lp; float env[10] = {}, last[10][4]; float sf[10], sg[10], sq[10]; float hz[4] = {}; bool first = true;
    float g0 = 1;
    ParaEQ(int n, bool d) : nb(n), stride(d ? 9 : 5), dyn(d) {}
    int I(int b, int o) const { return BANDS + b * stride + o; }
    void prepare() override { first = true; }

    void process(float **c, int nch, int n, const float *const *sc) override {
        const int step = dyn ? 16 : 64;
        for (int s = 0; s < n; s += step) {
            const int m = std::min(step, n - s);
            const float k = first ? 1.f : (dyn ? 0.12f : 0.4f);
            if (first || hz[0] != P(HP_F) || hz[1] != P(HP_S)) { hz[0] = P(HP_F); hz[1] = P(HP_S); hp.set(true, hz[0], choice(HP_S) + 1, sr); }
            if (first || hz[2] != P(LP_F) || hz[3] != P(LP_S)) { hz[2] = P(LP_F); hz[3] = P(LP_S); lp.set(false, hz[2], choice(LP_S) + 1, sr); }
            for (int b = 0; b < nb; b++) {
                const float tf = P(I(b, B_F)), tg = P(I(b, B_G)), tq = P(I(b, B_Q));
                if (first) { sf[b] = tf; sg[b] = tg; sq[b] = tq; for (float &x : last[b]) x = -1e9f; }
                sf[b] += (tf - sf[b]) * k; sg[b] += (tg - sg[b]) * k; sq[b] += (tq - sq[b]) * k;
                if (!on(I(b, B_ON))) { meter[b].store(0, std::memory_order_relaxed); continue; }
                float g = sg[b];
                if (dyn) {
                    const float range = P(I(b, B_RNG));
                    det[b].set(F::BP, sf[b], 0, std::max(0.5f, sq[b]), sr);
                    float pk = 0;
                    const float *const *src = sc; float *own[2] = {c[0], c[nch - 1]};
                    for (int ch = 0; ch < nch; ch++) {
                        const float *x = (src ? src[ch] : own[ch]) + s;
                        for (int i = 0; i < m; i++) pk = std::max(pk, std::fabs(det[b].tick(x[i], ch)));
                    }
                    const float over = std::max(0.f, linToDb(pk) - P(I(b, B_THR)));
                    const float ar = std::fabs(range), tgt = ar > 0.05f ? range * over / (over + ar) : 0;
                    const float a = std::exp(-m / (float)(sr * 0.001 * P(I(b, std::fabs(tgt) > std::fabs(env[b]) ? B_ATT : B_REL))));
                    env[b] = tgt + a * (env[b] - tgt);
                    meter[b].store(env[b], std::memory_order_relaxed);
                    g += env[b];
                }
                const float ty = P(I(b, B_TYPE)), now[4] = {sf[b], g, sq[b], ty};
                bool ch = false;
                for (int i = 0; i < 4; i++) ch |= std::fabs(now[i] - last[b][i]) > 1e-3f;
                if (ch) { f[b].set(typeOf((int)ty), sf[b], g, sq[b], sr); std::copy(now, now + 4, last[b]); }
            }
            first = false;
            for (int ch = 0; ch < nch; ch++) {
                float *x = c[ch] + s;
                if (on(HP_ON)) for (int i = 0; i < m; i++) x[i] = hp.tick(x[i], ch);
                if (on(LP_ON)) for (int i = 0; i < m; i++) x[i] = lp.tick(x[i], ch);
                for (int b = 0; b < nb; b++) if (on(I(b, B_ON))) f[b].run(x, m, ch);
            }
            const float g1 = dbToLin(P(OUT)), dg = (g1 - g0) / m;
            for (int ch = 0; ch < nch; ch++) { float g = g0; for (int i = 0; i < m; i++) c[ch][s + i] *= (g += dg); }
            g0 = g1;
        }
    }
    float response(float fr) const override {
        float d = P(OUT); Slope s;
        if (on(HP_ON)) { s.set(true, P(HP_F), choice(HP_S) + 1, sr); d += s.magDb(fr); }
        if (on(LP_ON)) { s.set(false, P(LP_F), choice(LP_S) + 1, sr); d += s.magDb(fr); }
        for (int b = 0; b < nb; b++) if (on(I(b, B_ON))) {
            SVF t; t.set(typeOf(choice(I(b, B_TYPE))), P(I(b, B_F)), P(I(b, B_G)) + (dyn ? meter[b].load() : 0), P(I(b, B_Q)), sr);
            d += t.magDb(fr);
        }
        return d;
    }
};

/// Same bands as ParaEQ, applied as one symmetric FIR so phase is untouched.
struct LinearEQ : ParaEQ {
    static constexpr int N = 4096, HOP = 512;
    Convolver cv[2]; std::unique_ptr<FFT> fft; std::vector<float> re, im, h, w, tanW; float snap[64]; int active = 0, stage = 0;
    LinearEQ() : ParaEQ(6, false) {}
    int latency() const override { return N / 2 + HOP; }
    void prepare() override {
        fft = std::make_unique<FFT>(12); re.assign(N / 2, 0); im = re; h.assign(N, 0); w = h; tanW.assign(N / 2 + 1, 0);
        for (int i = 0; i < N; i++) w[i] = 0.42f - 0.5f * std::cos(2 * kPi * i / N) + 0.08f * std::cos(4 * kPi * i / N);
        for (int i = 0; i <= N / 2; i++) tanW[i] = (float)std::tan(kPi * std::min(0.4995, (double)i / N));
        for (auto &c : cv) c.prepare(HOP, N, 2);
        active = stage = 0; design(0); design(1);
    }
    bool dirty() { for (int i = 0; i < (int)def->params.size(); i++) if (snap[i] != P(i)) return true; return false; }
    static float magSq(const SVF &s, float t) {
        float x = (float)(t / s.g), r = 1 - x * x, i = (float)s.k * x, nr = (float)s.m0 * r + (float)s.m2, ni = (float)s.m0 * i + (float)s.m1 * x;
        return (nr * nr + ni * ni) / (r * r + i * i + 1e-20f);
    }
    void design(int k) {
        for (int i = 0; i < (int)def->params.size(); i++) snap[i] = P(i);
        SVF fs[16]; int nf = 0; Slope s;
        if (on(HP_ON)) { s.set(true, P(HP_F), choice(HP_S) + 1, sr); for (int i = 0; i < s.stages; i++) fs[nf++] = s.s[i]; }
        if (on(LP_ON)) { s.set(false, P(LP_F), choice(LP_S) + 1, sr); for (int i = 0; i < s.stages; i++) fs[nf++] = s.s[i]; }
        for (int b = 0; b < nb; b++) if (on(I(b, B_ON))) fs[nf++].set(typeOf(choice(I(b, B_TYPE))), P(I(b, B_F)), P(I(b, B_G)), P(I(b, B_Q)), sr);
        const float g = dbToLin(P(OUT));
        auto mag = [&](int i) { float m = 1; for (int j = 0; j < nf; j++) m *= magSq(fs[j], tanW[i]); return g * std::sqrt(m); };
        for (int i = 1; i < N / 2; i++) { re[i] = mag(i); im[i] = 0; }
        re[0] = mag(0); im[0] = mag(N / 2);
        fft->inv(re.data(), im.data(), h.data());
        std::rotate(h.begin(), h.begin() + N / 2, h.end());
        for (int i = 0; i < N; i++) h[i] *= w[i] / N;
        for (auto &c : cv) c.setKernel(k, h.data(), N);
    }
    void process(float **c, int nch, int n, const float *const *) override {
        for (int i = 0; i < n; i++) {
            if (cv[0].fill == 0) {
                if (stage == 1) stage = 2;                               // new kernel has rendered a full block
                else if (stage == 2) { active ^= 1; stage = 0; }
                if (stage == 0 && dirty()) { design(active ^ 1); stage = 1; }
            }
            const float t = stage == 2 ? (float)cv[0].fill / HOP : 0;
            for (int ch = 0; ch < nch; ch++) { float o[2]; cv[ch].tick(c[ch][i], o); c[ch][i] = lerp(o[active], o[active ^ 1], t); }
            if (nch == 1) cv[1].fill = cv[0].fill;
        }
    }
};

/// Two-knob stage filter.
struct FilterP : Plugin {
    Slope hp, lp; float a[4] = {-1, -1, -1, -1};
    void upd(Slope &h, Slope &l) const { h.set(true, P(0), choice(1), sr); l.set(false, P(2), choice(3), sr); }
    void process(float **c, int nch, int n, const float *const *) override {
        bool ch = false; for (int i = 0; i < 4; i++) { ch |= a[i] != P(i); a[i] = P(i); }
        if (ch) upd(hp, lp);
        for (int k = 0; k < nch; k++) for (int i = 0; i < n; i++) c[k][i] = lp.tick(hp.tick(c[k][i], k), k);
    }
    float response(float f) const override { Slope h, l; upd(h, l); return h.magDb(f) + l.magDb(f); }
};

/// Fixed-frequency "console" EQ with transformer-style drive.
struct ConsoleEQ : Plugin {
    bool four; SVF f[6]; Slope hp; Tanh sat; float last[16];
    ConsoleEQ(bool v) : four(v) { std::fill(last, last + 16, -1e9f); }
    int build(SVF *o, Slope &h) const {
        static const float hpf[] = {0, 50, 80, 160, 300}, lo[] = {35, 60, 110, 220}, mid[] = {360, 700, 1600, 3200, 4800, 7200};
        static const float hp4[] = {0, 27, 47, 82, 150, 270}, lo4[] = {33, 56, 100, 180, 330}, lm[] = {220, 270, 330, 390, 470, 560, 680, 820, 1000, 1200},
                           hm[] = {1500, 1800, 2200, 2700, 3300, 3900, 4700, 5600, 6800, 8200}, hi4[] = {3300, 4700, 6800, 10000, 15000};
        const float hf = four ? hp4[choice(0)] : hpf[choice(0)];
        h.set(true, std::max(10.f, hf), hf > 0 ? (four ? 2 : 1) : 0, sr);
        if (!four) {
            o[0].set(F::LowShelf, lo[choice(1)], P(2), 0.62, sr);
            o[1].set(F::Bell, mid[choice(3)], P(4), 0.9, sr);
            o[2].set(F::HighShelf, 12000, P(5), 0.55, sr);
            return 3;
        }
        o[0].set(choice(3) ? F::Bell : F::LowShelf, lo4[choice(1)], P(2), choice(3) ? 0.8 : 0.65, sr);
        o[1].set(F::Bell, lm[choice(4)], P(5), on(6) ? 2.4 : 1.1, sr);
        o[2].set(F::Bell, hm[choice(7)], P(8), on(9) ? 2.4 : 1.1, sr);
        o[3].set(choice(12) ? F::Bell : F::HighShelf, hi4[choice(10)], P(11), choice(12) ? 0.8 : 0.6, sr);
        return 4;
    }
    void process(float **c, int nch, int n, const float *const *) override {
        const int np = (int)def->params.size(); bool ch = false;
        for (int i = 0; i < np; i++) { ch |= last[i] != P(i); last[i] = P(i); }
        if (ch) build(f, hp);
        const int nf = four ? 4 : 3; const float dr = dbToLin(P(np - 2)) * 0.5f, inv = 1 / (dbToLin(P(np - 2)) * 0.5f), out = dbToLin(P(np - 1));
        for (int k = 0; k < nch; k++) for (int i = 0; i < n; i++) {
            float x = hp.tick(c[k][i], k);
            for (int j = 0; j < nf; j++) x = f[j].tick(x, k);
            c[k][i] = sat.tick(x * dr, k) * inv * out;
        }
    }
    float response(float fr) const override { SVF t[6]; Slope h; int k = build(t, h); float d = h.magDb(fr); for (int i = 0; i < k; i++) d += t[i].magDb(fr); return d; }
};

/// Passive tube-style program EQ plus a mid-range section.
struct PassiveEQ : Plugin {
    SVF f[7]; Tanh sat; float last[16];
    PassiveEQ() { std::fill(last, last + 16, -1e9f); }
    void build(SVF *o) const {
        static const float lo[] = {20, 30, 60, 100}, hb[] = {3000, 4000, 5000, 8000, 10000, 12000, 16000}, ha[] = {5000, 10000, 20000};
        static const float ml[] = {200, 300, 500, 700, 1000}, md[] = {200, 300, 500, 700, 1000, 1500, 2000, 3000, 4000, 5000, 7000}, mh[] = {1500, 2000, 3000, 4000, 5000};
        const float L = lo[choice(0)];
        o[0].set(F::LowShelf, L * 2.2, P(1) * 1.35, 0.5, sr);
        o[1].set(F::LowShelf, L * 4.5, -P(2) * 1.6, 0.6, sr);     // boost and cut overlap into the familiar low-mid scoop
        o[2].set(F::Bell, hb[choice(3)], P(4) * 1.6, lerp(2.2f, 0.5f, P(5) / 10), sr);
        o[3].set(F::HighShelf, ha[choice(6)], -P(7) * 1.6, 0.6, sr);
        o[4].set(F::Bell, ml[choice(8)], P(9), 0.8, sr);
        o[5].set(F::Bell, md[choice(10)], -P(11), 0.7, sr);
        o[6].set(F::Bell, mh[choice(12)], P(13) * 0.8, 0.8, sr);
    }
    void process(float **c, int nch, int n, const float *const *) override {
        bool ch = false; for (int i = 0; i < 15; i++) { ch |= last[i] != P(i); last[i] = P(i); }
        if (ch) build(f);
        const float out = dbToLin(P(14));
        for (int k = 0; k < nch; k++) for (int i = 0; i < n; i++) {
            float x = c[k][i]; for (auto &s : f) x = s.tick(x, k);
            c[k][i] = sat.tick(x * 0.35f, k) / 0.35f * out;
        }
    }
    float response(float fr) const override { SVF t[7]; build(t); float d = P(14); for (auto &s : t) d += s.magDb(fr); return d; }
};

/// EQ + gate + compressor channel strip; the "heritage" version adds an output limiter and external key.
struct StripP : Plugin {
    bool lim; SVF f[4]; Slope hp, lp; float last[32]; GRSmooth cg; float env = 0, gate = 0; int hold = 0; Lookahead la; Delay ld[2];
    enum { EQON = 0, HPF, LPF, B0, COMP = B0 + 12, THR, RAT, ATT, REL, MAKE, GATE, GTHR, GRNG, GREL, ORDER, OUTG, LIM };
    StripP(bool l) : lim(l) { std::fill(last, last + 32, -1e9f); }
    int latency() const override { return lim ? 47 : 0; }
    void prepare() override { la.prepare(48); for (auto &d : ld) d.prepare(64); }
    void build(SVF *o, Slope &h, Slope &l) const {
        h.set(true, P(HPF), P(HPF) > 20.5f ? 1 : 0, sr); l.set(false, P(LPF), P(LPF) < 19900 ? 1 : 0, sr);
        for (int b = 0; b < 4; b++) o[b].set(b == 0 ? F::LowShelf : b == 3 ? F::HighShelf : F::Bell, P(B0 + b * 3), P(B0 + b * 3 + 1), P(B0 + b * 3 + 2), sr);
    }
    void process(float **c, int nch, int n, const float *const *sc) override {
        bool ch = false; for (int i = 0; i < B0 + 12; i++) { ch |= last[i] != P(i); last[i] = P(i); }
        if (ch) build(f, hp, lp);
        const float att = coef(P(ATT), sr), rel = coef(P(REL), sr), det = coef(3, sr), gr = coef(P(GREL), sr), ga = coef(0.3f, sr);
        const float mk = dbToLin(P(MAKE)), og = dbToLin(P(OUTG)), rng = P(GRNG); const bool eqFirst = choice(ORDER) == 0;
        float mnC = 0, mnG = 0, dt = -120;
        auto eq = [&](float x, int k) { if (!on(EQON)) return x; x = lp.tick(hp.tick(x, k), k); for (auto &s : f) x = s.tick(x, k); return x; };
        for (int i = 0; i < n; i++) {
            float x[2] = {c[0][i], c[nch - 1][i]};
            if (eqFirst) for (int k = 0; k < nch; k++) x[k] = eq(x[k], k);
            float key = sc ? std::max(std::fabs(sc[0][i]), std::fabs(sc[1][i])) : std::max(std::fabs(x[0]), std::fabs(x[nch - 1]));
            env = std::max(key, key + det * (env - key));
            const float db = linToDb(env); float g = 1; dt = std::max(dt, db);
            if (on(GATE)) {
                if (db > P(GTHR)) hold = (int)(0.05 * sr); else if (hold > 0) hold--;
                const float t = hold > 0 ? 0 : rng; gate = t + (t > gate ? ga : gr) * (gate - t); g *= dbToLin(std::max(gate, -99.f)); mnG = std::min(mnG, gate);
            } else gate = 0;
            if (on(COMP)) { const float r = cg.tick(compCurve(db, P(THR), P(RAT), 6), att, rel, true, 0.99995f); g *= dbToLin(r) * mk; mnC = std::min(mnC, r); }
            for (int k = 0; k < nch; k++) { x[k] *= g; if (!eqFirst) x[k] = eq(x[k], k); x[k] *= og; }
            if (lim) {
                float pk = std::max(std::fabs(x[0]), std::fabs(x[nch - 1]));
                const float lg = la.tick(on(LIM) && pk > 0.985f ? 0.985f / pk : 1, 0.9995f, true);
                for (int k = 0; k < nch; k++) { ld[k].push(x[k]); x[k] = ld[k].at(47) * lg; }
            }
            for (int k = 0; k < nch; k++) c[k][i] = x[k];
        }
        meter[0].store(mnC); meter[1].store(mnG); meter[kDetector].store(dt);
    }
    float transfer(float x) const override { const float y = x + (on(COMP) ? compCurve(x, P(THR), P(RAT), 6) + P(MAKE) : 0) + (on(GATE) && x <= P(GTHR) ? P(GRNG) : 0) + P(OUTG); return lim && on(LIM) ? std::min(y, -0.13f) : y; }
    float response(float fr) const override { if (!on(EQON)) return 0; SVF t[4]; Slope h, l; build(t, h, l); float d = h.magDb(fr) + l.magDb(fr); for (auto &s : t) d += s.magDb(fr); return d; }
};

std::vector<Param> paraParams(int nb, bool dyn) {
    std::vector<Param> p = {lin("Global", "Output", -18, 18, 0, "dB"), tog("Filters", "Low Cut", false), lg("Filters", "LC Freq", 16, 2000, 60), pick("Filters", "LC Slope", "12|24|36|48", 1),
                            tog("Filters", "High Cut", false), lg("Filters", "HC Freq", 500, 21000, 16000), pick("Filters", "HC Slope", "12|24|36|48", 0)};
    static const float f10[] = {40, 80, 160, 320, 640, 1200, 2500, 5000, 9000, 14000}, f6[] = {80, 200, 500, 1500, 4000, 10000}, f4[] = {120, 500, 2500, 8000};
    const float *fs = nb == 10 ? f10 : nb == 6 ? f6 : f4;
    for (int b = 0; b < nb; b++) {
        std::string g = "Band " + std::to_string(b + 1); const char *G = g.c_str();
        p.push_back(tog(G, "On", true)); p.push_back(pick(G, "Type", kTypes, nb < 10 && b == 0 ? 1 : nb < 10 && b == nb - 1 ? 2 : 0));
        p.push_back(lg(G, "Freq", 20, 20000, fs[b])); p.push_back(lin(G, "Gain", -18, 18, 0, "dB")); p.push_back(lg(G, "Q", 0.3f, 24, (b == 0 || b == nb - 1) && nb < 10 ? 0.7f : 1.2f, ""));
        if (dyn) { p.push_back(lin(G, "Threshold", -80, 0, -24, "dB")); p.push_back(lin(G, "Range", -18, 18, 0, "dB"));
                   p.push_back(lg(G, "Attack", 0.5f, 500, 10, "ms")); p.push_back(lg(G, "Release", 5, 5000, 120, "ms")); }
    }
    return p;
}
PluginDef para(const char *uid, const char *name, const char *insp, const char *info, int nb, bool dyn, std::function<Plugin *()> mk) {
    PluginDef d{uid, name, "EQ", insp, info, TP_UI_EQ, false, dyn, paraParams(nb, dyn), mk};
    d.bandBase = BANDS; d.bandStride = dyn ? 9 : 5; d.bandCount = nb; d.bandOn = B_ON; d.bandType = B_TYPE; d.bandFreq = B_F; d.bandGain = B_G; d.bandQ = B_Q;
    return d;
}
std::vector<Param> stripParams(bool lim) {
    std::vector<Param> p = {tog("EQ", "EQ On", true), lg("EQ", "Low Cut", 20, 1000, 20), lg("EQ", "High Cut", 1000, 20000, 20000)};
    const char *g[] = {"Low", "Low Mid", "High Mid", "High"}; const float f[] = {100, 400, 2500, 8000};
    for (int b = 0; b < 4; b++) { p.push_back(lg(g[b], "Freq", 20, 20000, f[b])); p.push_back(lin(g[b], "Gain", -18, 18, 0, "dB")); p.push_back(lg(g[b], "Q", 0.3f, 10, b % 3 ? 1.f : 0.7f, "")); }
    for (auto &x : {tog("Compressor", "Comp On", true), lin("Compressor", "Threshold", -60, 0, -18, "dB"), lg("Compressor", "Ratio", 1, 50, 3, ":1"), lg("Compressor", "Attack", 0.1f, 200, 10, "ms"),
                    lg("Compressor", "Release", 5, 2000, 120, "ms"), lin("Compressor", "Makeup", 0, 24, 0, "dB"), tog("Gate", "Gate On", false), lin("Gate", "Gate Thresh", -80, 0, -45, "dB"),
                    lin("Gate", "Range", -80, 0, -30, "dB"), lg("Gate", "Gate Release", 5, 2000, 150, "ms"), pick("Global", "Order", "EQ > Dyn|Dyn > EQ"), lin("Global", "Output", -24, 24, 0, "dB")}) p.push_back(x);
    if (lim) p.push_back(tog("Global", "Limiter", true));
    return p;
}
} // namespace

void registerEQ(std::vector<PluginDef> &v) {
    v.push_back(para("float6", "Float 6 Dynamic EQ", "F6 Floating-Band Dynamic EQ", "Six floating bands, each a full parametric EQ with its own threshold and range.", 6, true, [] { return new ParaEQ(6, true); }));
    v.push_back(para("para10", "Para 10", "Q10 Equalizer", "Ten-band parametric for detailed or surgical work.", 10, false, [] { return new ParaEQ(10, false); }));
    v.push_back(para("heritageeq", "Heritage EQ", "Renaissance Equalizer", "Six smooth bands with drag-to-shape display.", 6, false, [] { return new ParaEQ(6, false); }));
    v.push_back(para("stageeq", "Stage EQ 4", "eMo Q4 Equalizer", "Four-band paragraphic EQ with cut filters. Zero latency.", 4, false, [] { return new ParaEQ(4, false); }));
    v.push_back(para("lineareq", "Linear EQ", "Linear Phase EQ", "Six bands with no phase shift, for buses and masters.", 6, false, make<LinearEQ>()));
    v.push_back({"stagefilter", "Stage Filter", "EQ", "eMo F2 Filter", "High-pass and low-pass, up to 48 dB/oct.", TP_UI_EQ, false, false,
        {lg("Low Cut", "LC Freq", 16, 2000, 80), pick("Low Cut", "LC Slope", "Off|12|24|36|48", 2), lg("High Cut", "HC Freq", 500, 21000, 18000), pick("High Cut", "HC Slope", "Off|12|24|36|48", 0)}, make<FilterP>()});
    v.push_back({"passiveeq", "Passive Tube EQ", "EQ", "PuigTec EQs", "Program EQ with simultaneous low boost and cut, plus a mid-range section.", TP_UI_EQ, false, false,
        {pick("Low", "Low Freq", "20|30|60|100", 2), lin("Low", "Low Boost", 0, 10, 0), lin("Low", "Low Atten", 0, 10, 0), pick("High", "High Freq", "3k|4k|5k|8k|10k|12k|16k", 3), lin("High", "High Boost", 0, 10, 0),
         lin("High", "Bandwidth", 0, 10, 5), pick("High", "Atten Freq", "5k|10k|20k", 1), lin("High", "High Atten", 0, 10, 0), pick("Mid", "Lo Peak Freq", "200|300|500|700|1k", 1), lin("Mid", "Lo Peak", 0, 10, 0),
         pick("Mid", "Dip Freq", "200|300|500|700|1k|1.5k|2k|3k|4k|5k|7k", 2), lin("Mid", "Dip", 0, 10, 0), pick("Mid", "Hi Peak Freq", "1.5k|2k|3k|4k|5k", 2), lin("Mid", "Hi Peak", 0, 10, 0), lin("Global", "Output", -18, 18, 0, "dB")}, make<PassiveEQ>()});
    v.push_back({"console73", "Console EQ 73", "EQ", "V-EQ3 (1066/1073)", "Three-band British console EQ with transformer drive.", TP_UI_EQ, false, false,
        {pick("Low Cut", "Low Cut", "Off|50|80|160|300"), pick("Low", "Low Freq", "35|60|110|220", 2), lin("Low", "Low Gain", -16, 16, 0, "dB"), pick("Mid", "Mid Freq", "360|700|1.6k|3.2k|4.8k|7.2k", 2), lin("Mid", "Mid Gain", -18, 18, 0, "dB"),
         lin("High", "High Gain", -16, 16, 0, "dB"), lin("Global", "Drive", -12, 18, 0, "dB"), lin("Global", "Output", -18, 18, 0, "dB")}, [] { return new ConsoleEQ(false); }});
    v.push_back({"console81", "Console EQ 81", "EQ", "V-EQ4 (1081)", "Four-band British console EQ with Hi-Q mids and transformer drive.", TP_UI_EQ, false, false,
        {pick("Low Cut", "Low Cut", "Off|27|47|82|150|270"), pick("Low", "Low Freq", "33|56|100|180|330", 2), lin("Low", "Low Gain", -18, 18, 0, "dB"), pick("Low", "Low Shape", "Shelf|Bell"),
         pick("Low Mid", "LM Freq", "220|270|330|390|470|560|680|820|1k|1.2k", 4), lin("Low Mid", "LM Gain", -18, 18, 0, "dB"), tog("Low Mid", "LM Hi-Q", false),
         pick("High Mid", "HM Freq", "1.5k|1.8k|2.2k|2.7k|3.3k|3.9k|4.7k|5.6k|6.8k|8.2k", 4), lin("High Mid", "HM Gain", -18, 18, 0, "dB"), tog("High Mid", "HM Hi-Q", false),
         pick("High", "High Freq", "3.3k|4.7k|6.8k|10k|15k", 3), lin("High", "High Gain", -18, 18, 0, "dB"), pick("High", "High Shape", "Shelf|Bell"), lin("Global", "Drive", -12, 18, 0, "dB"), lin("Global", "Output", -18, 18, 0, "dB")}, [] { return new ConsoleEQ(true); }});
    v.push_back({"trackstrip", "Track Strip", "Channel", "AudioTrack", "Four-band EQ, compressor and gate in one window.", TP_UI_EQ, false, true, stripParams(false), [] { return new StripP(false); }});
    v.push_back({"heritagechannel", "Heritage Channel", "Channel", "Renaissance Channel", "Full channel strip with EQ, gate, compressor, limiter and external key.", TP_UI_EQ, false, true, stripParams(true), [] { return new StripP(true); }});
    for (size_t i = v.size() - 2; i < v.size(); i++) { v[i].bandBase = 3; v[i].bandStride = 3; v[i].bandCount = 4; v[i].bandFreq = 0; v[i].bandGain = 1; v[i].bandQ = 2; }
}
} // namespace tp
