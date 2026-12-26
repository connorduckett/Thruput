// Saturation, bass enhancement, guitar and one-window "suite" processors.
#include "plugin.h"

namespace tp {
namespace {

/// Adds harmonics of the low band so bass reads on small speakers.
struct PsychoBass : Plugin {
    bool simple; SVF lp[2], hp[2], b1, b2; float f0 = -1, env = 0; DCBlock dc; Tanh sat;
    explicit PsychoBass(bool s) : simple(s) {}
    void process(float **c, int nch, int n, const float *const *) override {
        if (f0 != P(0)) { f0 = P(0); for (int i = 0; i < 2; i++) { lp[i].set(F::LP, f0, 0, M_SQRT1_2, sr); hp[i].set(F::HP, f0, 0, M_SQRT1_2, sr); } b1.set(F::HP, f0 * 1.1, 0, 0.8, sr); b2.set(F::LP, f0 * 4.5, 0, 0.6, sr); }
        const float amt = dbToLin(P(1)), orig = simple ? (on(3) ? 1.f : 0.f) : dbToLin(P(3)), out = dbToLin(P(2)), rel = coef(40, sr); float mx = 0;
        for (int i = 0; i < n; i++) {
            float l[2], h[2], m = 0;
            for (int k = 0; k < nch; k++) { const float x = c[k][i]; l[k] = lp[1].tick(lp[0].tick(x, k), k); h[k] = hp[1].tick(hp[0].tick(x, k), k); m += l[k] / nch; }
            env = std::max(std::fabs(m), std::fabs(m) + rel * (env - std::fabs(m)));
            const float u = m / (env + 1e-4f);                                      // normalise, shape, restore level
            float y = (std::fabs(u) - 0.5f) * 1.2f + u * u * u * 0.8f;
            y = b2.tick(b1.tick(dc.tick(y * env, 0), 0), 0) * amt; mx = std::max(mx, std::fabs(y));
            for (int k = 0; k < nch; k++) c[k][i] = (h[k] + l[k] * orig + y) * out;
        }
        meter[1].store(linToDb(mx));
    }
};

/// Octave-down generator tracking the fundamental.
struct SubGen : Plugin {
    bool two; SVF in[2], o1[2], o2[2]; float f0 = -1, env = 0, last = 0; int s1 = 1, s2 = 1, cnt = 0; Tanh sat;
    explicit SubGen(bool t) : two(t) {}
    void process(float **c, int nch, int n, const float *const *) override {
        if (f0 != P(0)) { f0 = P(0); for (int i = 0; i < 2; i++) { in[i].set(F::LP, f0, 0, 0.707, sr); o1[i].set(F::LP, f0 * 0.6, 0, 0.8, sr); o2[i].set(F::LP, f0 * 0.32, 0, 0.8, sr); } }
        const float a1 = dbToLin(P(1)), a2 = two ? dbToLin(P(2)) : 0, low = two ? 1 : dbToLin(P(2)), rel = coef(50, sr), dr = 1 + P(3) / 25, dry = dbToLin(P(4)), out = dbToLin(P(5));
        for (int i = 0; i < n; i++) {
            float m = 0; for (int k = 0; k < nch; k++) m += c[k][i] / nch;
            const float l = in[1].tick(in[0].tick(m, 0), 0); env = std::max(std::fabs(l), std::fabs(l) + rel * (env - std::fabs(l)));
            if (l > 0 && last <= 0 && env > 1e-4f) { s1 = -s1; if (s1 > 0) s2 = -s2; } last = l;
            const float x1 = o1[1].tick(o1[0].tick(s1 * env, 0), 0) * a1, x2 = o2[1].tick(o2[0].tick(s2 * env, 0), 0) * a2;
            const float sub = sat.tick((x1 + x2 + (two ? 0 : l * (low - 1))) * dr, 0) / dr;
            for (int k = 0; k < nch; k++) c[k][i] = (c[k][i] * dry + sub) * out;
        }
    }
};

/// Five-band harmonic exciter with per-band width.
struct BandExciter : Plugin {
    Splitter<5> sp; float x0[4] = {}; Tanh sat[5];
    void process(float **c, int nch, int n, const float *const *) override {
        float xo[4]; bool ch = false; for (int i = 0; i < 4; i++) { xo[i] = P(2 + i); ch |= xo[i] != x0[i]; x0[i] = xo[i]; }
        if (ch) { std::sort(xo, xo + 4); sp.set(xo, 5, sr); }
        const float dir = dbToLin(P(0)), out = dbToLin(P(1)); float a[5], w[5]; for (int b = 0; b < 5; b++) { a[b] = P(6 + b * 2) / 10; w[b] = P(7 + b * 2) / 100; }
        for (int i = 0; i < n; i++) {
            float b[2][5], x[2] = {}; for (int k = 0; k < nch; k++) sp.tick(c[k][i], k, b[k]);
            for (int j = 0; j < 5; j++) {
                float e[2]; for (int k = 0; k < nch; k++) { const float y = b[k][j]; e[k] = sat[j].tick(y * 4 + 0.25f, k) * 0.45f; e[k] = y * dir + (e[k] - 0.1102f) * a[j]; }
                if (nch == 2) { const float m = (e[0] + e[1]) * 0.5f, s = (e[0] - e[1]) * 0.5f * w[j]; e[0] = m + s; e[1] = m - s; }
                for (int k = 0; k < nch; k++) x[k] += e[k];
            }
            for (int k = 0; k < nch; k++) c[k][i] = dc.tick(x[k], k) * out;
        }
    }
    DCBlock dc;
};

/// Drive with tone and mix; used by One Drive and Tone Warmth.
struct Driver : Plugin {
    bool warm; Tanh s1, s2; DCBlock dc; OnePole t; SVF lo, hi; float last[3] = {-99, -99, -99};
    explicit Driver(bool w) : warm(w) {}
    void process(float **c, int nch, int n, const float *const *) override {
        if (!warm) {
            const float d = P(0) / 10, g = dbToLin(d * d * 42), nrm = 1 / std::pow(g, 0.72f); t.lp(lerp(20000, 6500, d), sr);
            for (int k = 0; k < nch; k++) for (int i = 0; i < n; i++) { const float x = c[k][i], w = s2.tick(s1.tick(x * g + 0.12f * d, k) * 1.4f, k) * nrm * 1.1f; c[k][i] = lerp(x, t.low(dc.tick(w, k), k), std::min(1.f, d * 4)); }
            return;
        }
        if (last[0] != P(1) || last[1] != P(2)) { last[0] = P(1); last[1] = P(2); lo.set(F::LowShelf, 180, P(1), 0.6, sr); hi.set(F::HighShelf, 4500, P(2), 0.6, sr); }
        const float g = dbToLin(P(0) * 2.2f), mix = P(3) / 100, out = dbToLin(P(4)), bias = 0.18f;
        for (int k = 0; k < nch; k++) for (int i = 0; i < n; i++) { const float x = c[k][i], w = dc.tick(s1.tick(hi.tick(lo.tick(x, k), k) * g * 0.6f + bias, k), k) / (0.6f * std::pow(g, 0.8f)); c[k][i] = lerp(x, w, mix) * out; }
    }
};

struct Crusher { float h[2] = {}, ph[2] = {}; inline float tick(float x, int c, float rate, float bits) { ph[c] += rate; if (ph[c] >= 1) { ph[c] -= 1; const float q = std::exp2(bits - 1); h[c] = std::round(x * q) / q; } return h[c]; } };

struct RetroLoFi : Plugin {
    Delay d[2]; LFO wow, fl; Noise nz; Tanh s; Slope hp, lp; Crusher cr; float a = -1, crackle = 0, gate = 0;
    void prepare() override { for (auto &x : d) x.prepare((int)(sr * 0.05)); }
    void process(float **c, int nch, int n, const float *const *) override {
        if (a != P(3)) { a = P(3); const float t = a / 10; hp.set(true, lerp(20, 380, t), 1, sr); lp.set(false, lerp(20000, 3200, std::sqrt(t)), 1, sr); }
        const float g = dbToLin(P(0) * 2.4f), nl = P(1) > 0 ? dbToLin(-72 + P(1) * 4) : 0, w = P(2) / 10, mix = P(5) / 100, out = dbToLin(P(6)), rate = std::min(1.f, (float)(lerp(48000, 5000, P(4) / 10) / sr)), bits = lerp(16, 6, P(4) / 10); const bool cg = P(4) > 0.05f;
        for (int i = 0; i < n; i++) {
            wow.step(0.55, sr); fl.step(6.3, sr); const float dl = (float)sr * (0.012f + w * (0.0035f * wow.sine() + 0.00025f * fl.sine()));
            if (nz.white() > 0.99995f) crackle = nz.white(); crackle *= 0.82f; const float ns = nz.pink() * nl + crackle * nl * 9;
            for (int k = 0; k < nch; k++) { const float x = c[k][i]; d[k].push(x); float y = s.tick(d[k].read(dl) * g * 0.7f, k) / (0.7f * std::sqrt(g)); if (cg) y = cr.tick(y, k, rate, bits); c[k][i] = lerp(x, lp.tick(hp.tick(y + ns, k), k), mix) * out; }
        }
    }
};

// ---------------------------------------------------------------- guitar
/// Two-stage preamp, passive tone stack approximation, power stage and speaker.
struct AmpCore {
    Tanh a, b, p; SVF tight, bass, mid, treb, pres, cHP, cPk, cDip, cLP[2]; DCBlock d1, d2; float last[8]; double sr = 48000; float g1 = 1, g2 = 1, sag = 0;
    AmpCore() { std::fill(last, last + 8, -1e9f); }
    void set(int model, float gain, float ba, float mi, float tr, float pr, int cab, double r) {
        const float now[8] = {(float)model, gain, ba, mi, tr, pr, (float)cab, (float)r}; if (std::equal(now, now + 8, last)) return; std::copy(now, now + 8, last); sr = r;
        struct M { float drive, tight, midF, midG, asym; }; static const M ms[] = {{6, 60, 500, -4, .05f}, {16, 90, 650, 0, .12f}, {26, 110, 750, 3, .2f}, {36, 130, 800, 2, .25f}, {48, 160, 600, -5, .3f}, {10, 30, 400, 0, .1f}, {24, 35, 700, 2, .2f}};
        const M &m = ms[std::clamp(model, 0, 6)]; g1 = dbToLin(m.drive * (0.25f + gain * 0.085f)); g2 = dbToLin(m.drive * 0.22f); asym = m.asym;
        tight.set(F::HP, m.tight, 0, 0.6, sr); bass.set(F::LowShelf, 130, (ba - 5) * 2.6, 0.6, sr); mid.set(F::Bell, m.midF, (mi - 5) * 2.2 + m.midG, 0.7, sr); treb.set(F::HighShelf, 2300, (tr - 5) * 2.6, 0.6, sr); pres.set(F::Bell, 3800, (pr - 5) * 1.6, 0.8, sr);
        struct C { float hp, pk, pg, dip, lp; }; static const C cs[] = {{20, 1000, 0, 400, 20000}, {95, 2600, 5, 420, 4700}, {80, 3000, 4, 500, 5200}, {70, 2300, 5, 380, 4300}, {42, 1600, 3, 500, 3400}, {35, 900, 2, 350, 2600}};
        const C &c = cs[std::clamp(cab, 0, 5)]; cHP.set(F::HP, c.hp, 0, 1.1, sr); cPk.set(F::Bell, c.pk, c.pg, 0.9, sr); cDip.set(F::Bell, c.dip, cab ? -3 : 0, 0.9, sr); for (auto &x : cLP) x.set(F::LP, c.lp, 0, cab ? 0.85 : 0.6, sr);
    }
    float asym = 0;
    inline float tick(float x, int c) {
        x = tight.tick(x, c); x = d1.tick(a.tick(x * g1 + asym, c), c); x = treb.tick(mid.tick(bass.tick(x, c), c), c); x = d2.tick(b.tick(x * g2 - asym * 0.5f, c), c); x = p.tick(pres.tick(x, c) * 1.2f, c) * 0.7f;
        return cLP[1].tick(cLP[0].tick(cDip.tick(cPk.tick(cHP.tick(x, c), c), c), c), c);
    }
};
struct AmpRoom : Plugin {
    bool quick; AmpCore a; float gate = 0, env = 0; FDN room;
    explicit AmpRoom(bool q) : quick(q) {}
    void prepare() override { room.prepare(sr); room.set(0.45f, 0.35f, 5000, 1, 0.5f, 2, 0.7f, 0.4f, 0.2f); }
    void process(float **c, int nch, int n, const float *const *) override {
        if (quick) { static const int mo[] = {0, 1, 2, 3, 4, 5, 6}, cb[] = {1, 1, 2, 3, 3, 4, 5}; const int m = choice(0); a.set(mo[m], P(1), 5, 5 , P(2), 5, cb[m], sr); }
        else a.set(choice(0), P(1), P(2), P(3), P(4), P(5), choice(6), sr);
        const float thr = quick ? -100 : P(7), rm = (quick ? P(3) : P(8)) / 100, out = dbToLin(quick ? P(4) : P(9)), r = coef(30, sr), ga = coef(1, sr), gr = coef(120, sr);
        for (int i = 0; i < n; i++) {
            float pk = 0; for (int k = 0; k < nch; k++) pk = std::max(pk, std::fabs(c[k][i])); env = std::max(pk, pk + r * (env - pk)); const float t = linToDb(env) > thr ? 1 : 0; gate = t + (t > gate ? ga : gr) * (gate - t);
            float y[2]; for (int k = 0; k < nch; k++) y[k] = a.tick(c[k][i] * gate, k); float l, rr; room.tick(y[0], y[nch - 1], l, rr);
            if (nch == 1) c[0][i] = (y[0] + l * rm) * out; else { c[0][i] = (y[0] + l * rm) * out; c[1][i] = (y[1] + rr * rm) * out; }
        }
    }
};
struct StompBoard : Plugin {
    GRSmooth g; Tanh od, fz; OnePole ot, wt; SVF ph[6], wah; LFO lp, lc, lt; Delay ch[2], dl[2]; float fb[2] = {}, env = 0;
    void prepare() override { for (auto &d : ch) d.prepare((int)(sr * 0.05)); for (auto &d : dl) d.prepare((int)(sr * 1.3)); }
    void process(float **c, int nch, int n, const float *const *) override {
        const float a = coef(3, sr), r = coef(120, sr), er = coef(60, sr); ot.lp(lerp(900, 7000, P(7) / 10), sr); const float dr = dbToLin(P(6) * 4.2f);
        for (int i = 0; i < n; i++) {
            float pk = 0; for (int k = 0; k < nch; k++) pk = std::max(pk, std::fabs(c[k][i])); env = std::max(pk, pk + er * (env - pk));
            const float cg = on(0) ? dbToLin(g.tick(compCurve(linToDb(env), -12 - P(1) * 3, 6, 6), a, r) + P(1) * 1.2f + P(2)) : 1;
            lp.step(P(9), sr); lc.step(P(12), sr); lt.step(P(15), sr);
            if ((i & 15) == 0) { if (on(3)) wah.set(F::BP, clampf(300 + env * P(4) * 1400, 250, 3500), 0, 3.5, sr); if (on(8)) for (int s = 0; s < 6; s++) ph[s].set(F::AllPass, 350 * std::exp2((1 + lp.sine()) * 0.5f * P(10) * 0.32f) * (1 + s * 0.25f), 0, 0.6, sr); }
            for (int k = 0; k < nch; k++) {
                float x = c[k][i] * cg; if (on(3)) x = wah.tick(x, k) * 2;
                if (on(5)) x = ot.low(od.tick(x * dr + 0.1f, k) - 0.1f, k) * 0.5f;
                if (on(8)) { float y = x; for (auto &s : ph) y = s.tick(y, k); x = (x + y) * 0.7f; }
                if (on(11)) { ch[k].push(x); x = (x + ch[k].read((float)sr * (0.009f + 0.0035f * P(13) / 10 * (1 + lc.sine(k * 0.25))))) * 0.72f; }
                if (on(14)) x *= 1 - P(16) / 10 * (0.5f + 0.5f * lt.sine());
                if (on(17)) { const float y = dl[k].read((float)sr * P(18) * 0.001f); dl[k].push(x + y * P(19) / 100); x += y * P(20) / 100; }
                c[k][i] = x * dbToLin(P(21));
            }
        }
    }
};

// ---------------------------------------------------------------- suites
/// Bass, treble, compression, saturation, width, delay and reverb on one page, voiced per instrument.
struct Suite : Plugin {
    struct Voice { float lo, hi, midF, midG, att, rel, time, damp, size; } v; SVF l, m, h; GRSmooth g; Tanh s; FDN rv; Delay dl[2], wd[2]; LFO lfo; float la[4] = {-99, -99, -99, -99}, env = 0;
    explicit Suite(Voice x) : v(x) {}
    void prepare() override { rv.prepare(sr); for (auto &d : dl) d.prepare((int)(sr * 1.1)); for (auto &d : wd) d.prepare((int)(sr * 0.06)); }
    void process(float **c, int nch, int n, const float *const *) override {
        if (la[0] != P(0) || la[1] != P(1) || la[2] != P(2)) { for (int i = 0; i < 3; i++) la[i] = P(i); l.set(F::LowShelf, v.lo, P(0) * 1.2, 0.6, sr); m.set(F::Bell, v.midF, P(1) * 1.2, 0.8, sr); h.set(F::HighShelf, v.hi, P(2) * 1.2, 0.6, sr); }
        rv.set(v.size, v.time, v.damp, 0.9f, 0.7f, 18, 0.4f, 1, 0.3f);
        const float a = coef(v.att, sr), r = coef(v.rel, sr), er = coef(15, sr), thr = -P(3) * 4, dr = dbToLin(P(4) * 2.4f), wm = P(5) / 10, dm = P(6) / 10 * 0.7f, rm = P(7) / 10 * 0.8f, out = dbToLin(P(9)), dt = (float)sr * P(8) * 0.001f; float mn = 0;
        for (int i = 0; i < n; i++) {
            float x[2] = {c[0][i], c[nch - 1][i]}, pk = std::max(std::fabs(x[0]), std::fabs(x[1])); env = std::max(pk, pk + er * (env - pk));
            const float gr = P(3) > 0.05f ? g.tick(compCurve(linToDb(env), thr, 4, 8), a, r) : 0, cg = dbToLin(gr + P(3) * 1.4f); mn = std::min(mn, gr); lfo.step(0.6, sr);
            for (int k = 0; k < 2; k++) { float y = h.tick(m.tick(l.tick(x[k], k), k), k) * cg; if (P(4) > 0.05f) y = s.tick(y * dr * 0.8f, k) / (0.8f * std::pow(dr, 0.75f)); x[k] = y; }
            const float mono = (x[0] + x[1]) * 0.5f; for (int k = 0; k < 2; k++) { wd[k].push(mono); }
            const float w = wd[0].read((float)sr * (0.011f + 0.0012f * lfo.sine())) * wm * 0.6f; float y[2] = {x[0] + w, x[1] - w};
            for (int k = 0; k < 2; k++) { const float d = dl[k].read(dt * (k ? 1.0f : 0.985f)); dl[k].push(x[k] + d * 0.32f); y[k] += d * dm; }
            float rl, rr; rv.tick(x[0], x[1], rl, rr); y[0] += rl * rm; y[1] += rr * rm;
            if (nch == 2) { c[0][i] = y[0] * out; c[1][i] = y[1] * out; } else c[0][i] = (y[0] + y[1]) * 0.5f * out;
        }
        meter[0].store(mn);
    }
    float response(float fr) const override { SVF a, b, c; a.set(F::LowShelf, v.lo, P(0) * 1.2, 0.6, sr); b.set(F::Bell, v.midF, P(1) * 1.2, 0.8, sr); c.set(F::HighShelf, v.hi, P(2) * 1.2, 0.6, sr); return a.magDb(fr) + b.magDb(fr) + c.magDb(fr); }
};
std::vector<Param> suiteParams() { return {lin("Tone", "Bass", -10, 10, 0), lin("Tone", "Mid", -10, 10, 0), lin("Tone", "Treble", -10, 10, 0), lin("Dynamics", "Compress", 0, 10, 0), lin("Dynamics", "Drive", 0, 10, 0), lin("Space", "Width", 0, 10, 0), lin("Space", "Delay", 0, 10, 0), lin("Space", "Reverb", 0, 10, 0), lin("Space", "Delay Time", 30, 1000, 340, "ms"), lin("Global", "Output", -24, 24, 0, "dB")}; }
} // namespace

void registerTone(std::vector<PluginDef> &v) {
    const char *H = "Harmonics", *G = "Guitar", *S = "Suites";
    v.push_back({"psychobass", "Psycho Bass", H, "MaxxBass", "Creates upper harmonics so bass is heard on small speakers.", TP_UI_KNOBS, false, false, {lg("Bass", "Freq", 30, 300, 90), lin("Bass", "Harmonics", -60, 12, -12, "dB"), lin("Global", "Output", -24, 12, 0, "dB"), lin("Bass", "Original Bass", -60, 6, 0, "dB")}, [] { return new PsychoBass(false); }});
    v.push_back({"heritagebass", "Heritage Bass", H, "Renaissance Bass", "Simple, rich low-end enhancement.", TP_UI_KNOBS, false, false, {lg("Bass", "Freq", 30, 300, 80), lin("Bass", "Intensity", -60, 12, -9, "dB"), lin("Global", "Output", -24, 12, 0, "dB"), tog("Bass", "Original Bass", true)}, [] { return new PsychoBass(true); }});
    v.push_back({"subair", "Sub Air", H, "LoAir", "Adds an octave below existing low end.", TP_UI_KNOBS, false, false, {lg("Sub", "Source Freq", 50, 300, 120), lin("Sub", "Sub", -60, 12, -12, "dB"), lin("Sub", "Low", -12, 12, 0, "dB"), lin("Sub", "Drive", 0, 100, 0, "%"), lin("Global", "Direct", -60, 6, 0, "dB"), lin("Global", "Output", -24, 12, 0, "dB")}, [] { return new SubGen(false); }});
    v.push_back({"deepsub", "Deep Sub", H, "Submarine", "Two sub generators, one and two octaves down.", TP_UI_KNOBS, false, false, {lg("Sub", "Source Freq", 50, 400, 160), lin("Sub", "Sub -1 Oct", -60, 12, -12, "dB"), lin("Sub", "Sub -2 Oct", -60, 12, -24, "dB"), lin("Sub", "Drive", 0, 100, 0, "%"), lin("Global", "Dry", -60, 6, 0, "dB"), lin("Global", "Output", -24, 12, 0, "dB")}, [] { return new SubGen(true); }});
    { std::vector<Param> p = {lin("Global", "Direct", -60, 6, 0, "dB"), lin("Global", "Output", -24, 12, 0, "dB"), lg("Crossovers", "X-Over 1", 40, 400, 120), lg("Crossovers", "X-Over 2", 200, 2000, 600), lg("Crossovers", "X-Over 3", 1000, 8000, 2800), lg("Crossovers", "X-Over 4", 3000, 16000, 8000)}; const char *b[] = {"Low", "Low Mid", "Mid", "High Mid", "High"}; for (auto x : b) { p.push_back(lin(x, "Excite", 0, 10, 0)); p.push_back(lin(x, "Width", 0, 200, 100, "%")); }
      v.push_back({"bandexciter", "Band Exciter", H, "Vitamin Sonic Enhancer", "Five-band harmonic enhancer blended with the direct signal.", TP_UI_KNOBS, false, false, p, make<BandExciter>()}); }
    v.push_back({"onedrive", "One Drive", H, "OneKnob Driver", "From light overdrive to full distortion.", TP_UI_KNOBS, false, false, {lin("Drive", "Drive", 0, 10, 3)}, [] { return new Driver(false); }});
    v.push_back({"tonewarmth", "Tone Warmth", H, "Greg Wells ToneCentric", "Tube-style harmonics with gentle tone shaping.", TP_UI_KNOBS, false, false, {lin("Tone", "Warmth", 0, 10, 3), lin("Tone", "Bass", -10, 10, 0, "dB"), lin("Tone", "Treble", -10, 10, 0, "dB"), lin("Global", "Mix", 0, 100, 100, "%"), lin("Global", "Output", -24, 12, 0, "dB")}, [] { return new Driver(true); }});
    v.push_back({"retrolofi", "Retro Lo-Fi", H, "Retro Fi", "Drive, noise, wobble, bandwidth and bit reduction.", TP_UI_KNOBS, false, false, {lin("Color", "Device", 0, 10, 3), lin("Color", "Noise", 0, 10, 2), lin("Color", "Wobble", 0, 10, 3), lin("Color", "Bandwidth", 0, 10, 4), lin("Color", "Crush", 0, 10, 0), lin("Global", "Mix", 0, 100, 100, "%"), lin("Global", "Output", -24, 12, 0, "dB")}, make<RetroLoFi>()});
    v.push_back({"amproom", "Amp Room", G, "GTR3 Amps", "Guitar and bass amps with cabinets, gate and room.", TP_UI_KNOBS, false, false, {pick("Amp", "Model", "Clean|Edge|Crunch|Lead|Modern|Bass Clean|Bass Drive", 1), lin("Amp", "Gain", 0, 10, 5), lin("Tone", "Bass", 0, 10, 5), lin("Tone", "Mid", 0, 10, 5), lin("Tone", "Treble", 0, 10, 5), lin("Tone", "Presence", 0, 10, 5), pick("Cabinet", "Cabinet", "Direct|1x12 Open|2x12|4x12|Bass 8x10|Bass 1x15", 2), lin("Cabinet", "Gate", -100, -20, -80, "dB"), lin("Cabinet", "Room", 0, 100, 10, "%"), lin("Global", "Output", -24, 24, 0, "dB")}, [] { return new AmpRoom(false); }});
    v.push_back({"quickamps", "Quick Amps", G, "Voltage Amps", "Seven amps with only the controls you need.", TP_UI_KNOBS, false, false, {pick("Amp", "Amp", "Clean|Edge|Crunch|Lead|Modern|Bass Clean|Bass Drive", 2), lin("Amp", "Gain", 0, 10, 5), lin("Amp", "Tone", 0, 10, 5), lin("Amp", "Room", 0, 100, 10, "%"), lin("Global", "Output", -24, 24, 0, "dB")}, [] { return new AmpRoom(true); }});
    v.push_back({"stompboard", "Stomp Board", G, "GTR3 Stomps", "Compressor, auto-wah, overdrive, phaser, chorus, tremolo and delay.", TP_UI_KNOBS, false, false, {tog("Compressor", "Comp", false), lin("Compressor", "Sustain", 0, 10, 4), lin("Compressor", "Comp Level", -12, 12, 0, "dB"), tog("Auto-Wah", "Wah", false), lin("Auto-Wah", "Sens", 0, 10, 5), tog("Overdrive", "Drive On", false), lin("Overdrive", "Drive", 0, 10, 4), lin("Overdrive", "Tone", 0, 10, 5), tog("Phaser", "Phaser", false), lg("Phaser", "Phase Rate", 0.05f, 8, 0.5f), lin("Phaser", "Phase Depth", 0, 10, 6), tog("Chorus", "Chorus", false), lg("Chorus", "Chorus Rate", 0.05f, 8, 0.8f), lin("Chorus", "Chorus Depth", 0, 10, 5), tog("Tremolo", "Tremolo", false), lg("Tremolo", "Trem Rate", 0.5f, 15, 5), lin("Tremolo", "Trem Depth", 0, 10, 5), tog("Delay", "Delay", false), lin("Delay", "Time", 30, 1200, 380, "ms"), lin("Delay", "Feedback", 0, 90, 30, "%"), lin("Delay", "Level", 0, 100, 30, "%"), lin("Global", "Output", -24, 24, 0, "dB")}, make<StompBoard>()});
    v.push_back({"acousticsuite", "Acoustic Suite", S, "CLA Unplugged", "One page of treatment for acoustic instruments and vocals.", TP_UI_KNOBS, true, false, suiteParams(), [] { return new Suite({140, 6500, 900, 0, 12, 140, 1.6f, 6500, 0.9f}); }});
    v.push_back({"drumsuite", "Drum Suite", S, "Eddie Kramer Drum Channel", "One page of treatment for drums.", TP_UI_KNOBS, true, false, suiteParams(), [] { return new Suite({85, 5000, 420, 0, 8, 80, 0.9f, 5500, 0.65f}); }});
    v.push_back({"keyssuite", "Keys Suite", S, "Greg Wells PianoCentric", "One page of treatment for piano and keys.", TP_UI_KNOBS, true, false, suiteParams(), [] { return new Suite({160, 5500, 1200, 0, 20, 220, 2.2f, 7000, 1.2f}); }});
}
} // namespace tp
