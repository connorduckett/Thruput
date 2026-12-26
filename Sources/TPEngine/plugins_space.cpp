// Reverbs, delays, modulation, pitch and stereo tools.
#include "plugin.h"
#include <complex>

namespace tp {
namespace {

struct WetCuts { Slope lo, hi; float a = -1, b = -1; void set(float l, float h, double sr) { if (a != l) { a = l; lo.set(true, l, l > 21 ? 1 : 0, sr); } if (b != h) { b = h; hi.set(false, h, h < 19900 ? 1 : 0, sr); } } float tick(float x, int c) { return hi.tick(lo.tick(x, c), c); } };

inline void mixOut(float **c, int nch, int i, float wl, float wr, float mix, float out) {
    const float d = std::min(1.f, 2 - 2 * mix), w = std::min(1.f, 2 * mix);   // both full level at 50%
    if (nch == 2) { c[0][i] = (c[0][i] * d + wl * w) * out; c[1][i] = (c[1][i] * d + wr * w) * out; } else c[0][i] = (c[0][i] * d + (wl + wr) * 0.5f * w) * out;
}

struct HallVerb : Plugin {
    FDN f; WetCuts cut;
    void prepare() override { f.prepare(sr); }
    void process(float **c, int nch, int n, const float *const *) override {
        struct T { float size, diff, er, mod; }; static const T t[] = {{1.6f, .8f, .5f, .5f}, {1.2f, .8f, .5f, .4f}, {.75f, .7f, .8f, .2f}, {.95f, .85f, .6f, .3f}, {2.f, .85f, .35f, .6f}, {.7f, 1.f, .05f, .5f}, {.8f, .95f, .1f, .4f}, {.45f, .6f, 1.f, .1f}, {.3f, .5f, 1.f, 0.f}, {1.1f, .2f, .8f, .1f}, {1.4f, 1.f, .1f, 2.f}, {.55f, .6f, .9f, .1f}};
        const T &x = t[choice(0)]; f.set(x.size * P(3) / 50, P(2), P(5), P(6), x.diff * P(4) / 70, P(1), dbToLin(P(7)) * x.er, dbToLin(P(8)), x.mod); cut.set(P(9), P(10), sr);
        const float mix = P(11) / 100, out = dbToLin(P(12));
        for (int i = 0; i < n; i++) { float l, r; f.tick(c[0][i], c[nch - 1][i], l, r); mixOut(c, nch, i, cut.tick(l, 0), cut.tick(r, 1), mix, out); }
    }
};
struct RoomVerb : Plugin {
    FDN f; WetCuts cut;
    void prepare() override { f.prepare(sr); }
    void process(float **c, int nch, int n, const float *const *) override {
        const float size = std::cbrt(P(0) / 800), dist = P(1) / 20;   // further away: less direct and early, more tail
        f.set(clampf(size, .2f, 2.2f), P(2), P(4), 0.9f, 0.7f, P(3) + dist * 6, on(6) ? lerp(1.0f, 0.55f, dist) : 0, on(7) ? lerp(0.35f, 1.0f, dist) : 0, 0.15f); cut.set(P(5), 20000, sr);
        const float dir = on(8) ? lerp(1, 0.35f, dist) : 0, wet = P(9) / 100 * 2, out = dbToLin(P(10));
        for (int i = 0; i < n; i++) { float l, r; f.tick(c[0][i], c[nch - 1][i], l, r); l = cut.tick(l, 0) * wet; r = cut.tick(r, 1) * wet; if (nch == 2) { c[0][i] = (c[0][i] * dir + l) * out; c[1][i] = (c[1][i] * dir + r) * out; } else c[0][i] = (c[0][i] * dir + (l + r) * .5f) * out; }
    }
};
struct ImpulseVerb : Plugin {
    struct Pair { Convolver c[2]; }; std::atomic<Pair *> next{nullptr}, trash{nullptr}; Pair *cur = nullptr; std::vector<float> user[2]; Delay pre[2]; WetCuts cut; float built[3] = {-1, -1, -1};
    ~ImpulseVerb() override { delete cur; delete next.exchange(nullptr); delete trash.exchange(nullptr); }
    void prepare() override { for (auto &p : pre) p.prepare((int)(sr * .5)); build(); delete cur; cur = next.exchange(nullptr); }
    void changed() override { if (built[0] != P(0) || built[1] != P(1)) build(); }
    void loadIR(const std::vector<float> &l, const std::vector<float> &r) override { user[0] = l; user[1] = r.empty() ? l : r; par[0] = 7; built[0] = -1; build(); }
    void copyUser(const Plugin &o) override { auto &q = static_cast<const ImpulseVerb &>(o); user[0] = q.user[0]; user[1] = q.user[1]; built[0] = -1; }
    void build() {   // control thread only
        delete trash.exchange(nullptr); built[0] = P(0); built[1] = P(1);
        struct T { float time, lp, hp, diffuse, early; }; static const T t[] = {{.7f, 7000, 120, .002f, 1.f}, {1.6f, 6500, 90, .015f, .6f}, {2.4f, 5500, 70, .03f, .5f}, {3.6f, 4200, 60, .05f, .3f}, {1.9f, 9000, 160, .001f, 0.f}, {1.3f, 6000, 130, .004f, .4f}, {.35f, 8000, 150, .001f, 1.f}};
        const int ty = choice(0); std::vector<float> h[2]; const bool usr = ty == 7 && !user[0].empty(); const T &v = t[std::min(ty, 6)]; const float scale = P(1) / 100;
        for (int c = 0; c < 2; c++) {
            if (usr) { h[c] = user[c]; const int m = std::min((int)h[c].size(), (int)(sr * 4)); h[c].resize(m); for (int i = 0; i < m; i++) h[c][i] *= std::pow(10.f, -3.f * i / m * std::max(0.f, 1 / scale - 1)); }
            else {
                Noise nz; nz.s = 7919u * (ty + 1) + 104729u * (c + 1); const float rt = v.time * scale; const int m = (int)(sr * std::min(4.f, rt * 1.1f)); h[c].assign(std::max(m, 64), 0); float z = 0, z2 = 0;
                for (int i = 0; i < m; i++) { const float s = (float)i / (float)sr, a = std::exp(-6.9f * s / rt) * (1 - std::exp(-s / v.diffuse)), k = std::exp(-2 * (float)kPi * v.lp * lerp(1, .25f, std::min(1.f, s / rt)) / (float)sr), kh = std::exp(-2 * (float)kPi * v.hp / (float)sr); z = nz.white() + k * z; z2 = z + kh * (z2 - z); h[c][i] = (z - z2) * (1 - k) * a; }
                for (int e = 0; e < 9; e++) { const int p = (int)(sr * .001 * (3 + e * e * .9 * v.time + (nz.white() + 1) * 3)); if (p < m) h[c][p] += v.early * .6f * std::pow(.78f, (float)e) * (nz.white() > 0 ? 1 : -1); }
            }
        }
        double e = 0; for (auto &x : h) for (float y : x) e += y * y; const float g = (float)(1 / std::sqrt(e / 2 + 1e-12)) * .7f; auto *p = new Pair;
        for (int c = 0; c < 2; c++) { for (float &y : h[c]) y *= g; p->c[c].prepare(256, (int)h[c].size(), 1); p->c[c].setKernel(0, h[c].data(), (int)h[c].size()); }
        delete next.exchange(p);
    }
    void process(float **c, int nch, int n, const float *const *) override {
        if (trash.load() == nullptr) if (Pair *p = next.exchange(nullptr)) { trash.store(cur); cur = p; }
        cut.set(P(3), P(4), sr); const float pd = std::max(1.f, P(2) * .001f * (float)sr), mix = P(5) / 100, out = dbToLin(P(6));
        for (int i = 0; i < n; i++) { float w[2]; for (int k = 0; k < 2; k++) { pre[k].push(c[k < nch ? k : 0][i]); float o; cur->c[k].tick(pre[k].read(pd), &o); w[k] = cut.tick(o, k); } mixOut(c, nch, i, w[0], w[1], mix, out); }
    }
};
/// Dispersive all-pass chain in a feedback loop: the "boing" of a spring tank.
struct SpringVerb : Plugin {
    struct Spring { Delay d; float z[60][2] = {}; float lp = 0, y = 0; } s[4]; SVF hp, bp; Tanh t; LFO l;
    void prepare() override { for (auto &x : s) x.d.prepare((int)(sr * .15)); hp.set(F::HP, 130, 0, .7, sr); bp.set(F::LP, 4600, 0, .7, sr); }
    void process(float **c, int nch, int n, const float *const *) override {
        static const float ms[7][4] = {{33, 41, 37, 45}, {28, 34, 31, 39}, {45, 56, 49, 61}, {22, 27, 24, 30}, {52, 63, 58, 70}, {37, 38, 40, 42}, {61, 47, 66, 53}}, cf[7] = {.62f, .55f, .66f, .5f, .7f, .6f, .72f};
        const int ty = choice(0); const float a = cf[ty], time = P(1), dr = dbToLin(P(4)), mix = P(5) / 100, out = dbToLin(P(6)), wob = P(3) / 10, dk = std::exp(-2 * (float)kPi * lerp(1500, 6000, P(2) / 10) / (float)sr);
        for (int i = 0; i < n; i++) {
            const float in = hp.tick(t.tick((c[0][i] + c[nch - 1][i]) * .5f * dr, 0) / std::sqrt(dr), 0); float o[4]; l.step(.8, sr);
            for (int j = 0; j < 4; j++) {
                Spring &q = s[j]; const float len = ms[ty][j] * .001f * (float)sr, fb = std::pow(10.f, -3 * ms[ty][j] * .0022f / time); float x = in + q.y * fb;
                for (auto &z : q.z) { const float v = x - a * z[1]; const float y = a * v + z[1]; z[1] = z[0]; z[0] = v; x = y; }   // stretched all-pass (z^-2)
                q.d.push(x); float y = q.d.read(len * (1 + wob * .004f * l.sine(j * .25))); q.lp = y + dk * (q.lp - y); q.y = -q.lp; o[j] = q.lp;
            }
            mixOut(c, nch, i, bp.tick(o[0] + o[1], 0), bp.tick(o[2] + o[3], 1), mix, out);
        }
    }
};
struct LoFiSpace : Plugin {
    FDN f; Delay d[2]; LFO l; Tanh t; WetCuts cut; float h[2] = {}, ph = 0; Noise nz;
    void prepare() override { f.prepare(sr); for (auto &x : d) x.prepare((int)(sr * 1.3)); }
    void process(float **c, int nch, int n, const float *const *) override {
        const float q = P(4) / 10; f.set(.9f, P(0), lerp(8000, 2500, q), .9f, .7f, 10, .4f, 1, .4f + P(5) * .25f); cut.set(lerp(40, 300, q), lerp(15000, 3000, q), sr);
        const float rate = lerp(1, .12f, q), dt = (float)sr * P(1) * .001f, fb = P(2) / 100, dl = P(3) / 100, mix = P(6) / 100, out = dbToLin(P(7)), wb = P(5) / 10;
        for (int i = 0; i < n; i++) {
            l.step(.7, sr); float e[2]; for (int k = 0; k < 2; k++) { const float y = d[k].read(dt * (1 + wb * .006f * l.sine(k * .2))); d[k].push(t.tick(c[k < nch ? k : 0][i] + y * fb, k)); e[k] = y * dl; }
            float a, b; f.tick(c[0][i] + e[0], c[nch - 1][i] + e[1], a, b); ph += rate; if (ph >= 1) { ph -= 1; h[0] = a + e[0]; h[1] = b + e[1]; } mixOut(c, nch, i, cut.tick(h[0], 0), cut.tick(h[1], 1), mix, out);
        }
    }
};

// ---------------------------------------------------------------- delays
struct HybridDelay : Plugin {
    Delay d[2]; LFO l; Tanh t; WetCuts cut; float tm = -1; float hld[2] = {}, ph[2] = {}; Noise nz;
    void prepare() override { for (auto &x : d) x.prepare((int)(sr * 3.6)); tm = -1; }
    void process(float **c, int nch, int n, const float *const *) override {
        static const float dv[] = {4, 2, 1, .5f, .25f, 3, 1.5f, .75f, 1.3333f, .6667f, .3333f}; const float ms = choice(0) ? clampf(60000 / P(2) * dv[choice(3)], 1, 3500) : P(1), tgt = ms * .001f * (float)sr; if (tm < 0) tm = tgt; const float sl = coef(120, sr);
        cut.set(P(5), P(6), sr); const float fb = P(4) / 100, dep = P(8) / 100 * .004f * (float)sr, mix = P(11) / 100, out = dbToLin(P(12)); const bool ping = on(9); const int an = choice(10); const float dr = an ? 1.f + an * .8f : 1;
        for (int i = 0; i < n; i++) {
            tm = tgt + sl * (tm - tgt); l.step(P(7), sr); float y[2];
            for (int k = 0; k < 2; k++) { y[k] = cut.tick(d[k].read(std::max(2.f, tm + dep * (1 + l.sine(k * .25)))), k); if (an) y[k] = t.tick(y[k] * dr, k) / dr; if (an == 3) { ph[k] += .32f; if (ph[k] >= 1) { ph[k] -= 1; hld[k] = std::round(y[k] * 2048) / 2048; } y[k] = hld[k]; } }
            const float a = c[0][i], b = c[nch - 1][i];
            if (ping) { d[0].push(clampf((a + b) * .5f + y[1] * fb, -8, 8)); d[1].push(y[0]); } else { d[0].push(clampf(a + y[0] * fb, -8, 8)); d[1].push(clampf(b + y[1] * fb, -8, 8)); }
            mixOut(c, nch, i, y[0], y[1], mix, out);
        }
    }
};
struct TapDelay : Plugin {
    Delay d; SVF f[6]; float lf[6] = {}, fb = 0; OnePole lp;
    void prepare() override { d.prepare((int)(sr * 6.2)); lp.lp(5000, sr); }
    void process(float **c, int nch, int n, const float *const *) override {
        for (int t = 0; t < 6; t++) if (lf[t] != P(4 + t * 5 + 4)) { lf[t] = P(4 + t * 5 + 4); f[t].set(F::LP, lf[t], 0, .7, sr); }
        const float mix = P(2) / 100, out = dbToLin(P(3)), f0 = P(1) / 100;
        for (int i = 0; i < n; i++) {
            d.push((c[0][i] + c[nch - 1][i]) * .5f + lp.low(fb, 0) * f0); fb = d.read(P(0) * .001f * (float)sr); float l = 0, r = 0;
            for (int t = 0; t < 6; t++) { const int o = 4 + t * 5; if (!on(o)) continue; const float y = f[t].tick(d.read(P(o + 1) * .001f * (float)sr), 0) * dbToLin(P(o + 2)), p = (P(o + 3) / 100 + 1) * .25f * (float)kPi; l += y * std::cos(p); r += y * std::sin(p); }
            mixOut(c, nch, i, l, r, mix, out);
        }
    }
};

// ---------------------------------------------------------------- modulation
struct Doubler : Plugin {
    Shifter s[4]; Delay d[4]; LFO l[4]; WetCuts cut;
    void prepare() override { for (auto &x : s) x.prepare(sr); for (auto &x : d) x.prepare((int)(sr * .12)); }
    void process(float **c, int nch, int n, const float *const *) override {
        const float dir = dbToLin(P(0)), out = dbToLin(P(3)), dep = P(1) * .01f; cut.set(P(4), 20000, sr); float ratio[4], g[4], pl[4], pr[4];
        for (int v = 0; v < 4; v++) { const int o = 5 + v * 5; ratio[v] = std::exp2(P(o + 2) / 1200); g[v] = on(o) ? dbToLin(P(o + 1)) : 0; const float p = (P(o + 4) / 100 + 1) * .25f * (float)kPi; pl[v] = std::cos(p); pr[v] = std::sin(p); }
        for (int i = 0; i < n; i++) {
            const float m = cut.tick((c[0][i] + c[nch - 1][i]) * .5f, 0); float L = c[0][i] * dir, R = c[nch - 1][i] * dir;
            for (int v = 0; v < 4; v++) { if (g[v] == 0) continue; l[v].step(P(2) * (1 + v * .13f), sr); d[v].push(m); const float y = s[v].tick(d[v].read(P(5 + v * 5 + 3) * .001f * (float)sr), ratio[v] * (1 + dep * .002f * l[v].sine(v * .25))) * g[v]; L += y * pl[v]; R += y * pr[v]; }
            if (nch == 2) { c[0][i] = L * out; c[1][i] = R * out; } else c[0][i] = (L + R) * .5f * out;
        }
    }
};
/// A source driving past: position sets delay (pitch), level, tone and pan.
struct Flyby : Plugin {
    Delay d; double t = 0; OnePole a; bool was = false;
    void prepare() override { d.prepare((int)(sr * .5)); }
    void process(float **c, int nch, int n, const float *const *) override {
        const float dur = P(0), dist = P(1), sp = P(2), mix = P(5) / 100; const bool rev = choice(3) == 1; if (on(6) && !was) t = 0; was = on(6);
        for (int i = 0; i < n; i++) {
            if (was) { t += 1 / (sr * dur); if (t >= 1) t = on(4) ? 0 : 1; }
            const float x = ((float)t * 2 - 1) * sp * dur * .5f, r = std::sqrt(x * x + dist * dist), am = dist / r, pan = x / r * (rev ? -1.f : 1.f);
            d.push((c[0][i] + c[nch - 1][i]) * .5f); if ((i & 31) == 0) a.lp(clampf(20000 * am + 1500, 1500, 20000), sr);
            const float y = a.low(d.read(clampf((r - dist) / 343 * (float)sr + 2, 2, (float)sr * .48f)), 0) * am, p = (pan + 1) * .25f * (float)kPi;
            mixOut(c, nch, i, y * std::cos(p) * 1.414f, y * std::sin(p) * 1.414f, mix, 1);
        }
        meter[1].store(rev ? 1 - (float)t : (float)t);
    }
};
/// Notches swept by an LFO inside a short feedback delay.
struct Riddle : Plugin {
    SVF n1[4]; Delay d[2]; LFO l; float fb[2] = {}; OnePole lp;
    void prepare() override { for (auto &x : d) x.prepare((int)(sr * .3)); lp.lp(7000, sr); }
    void process(float **c, int nch, int n, const float *const *) override {
        const int N = choice(0) + 1; const float mix = P(7) / 100, out = dbToLin(P(8)), f = P(6) / 100;
        for (int i = 0; i < n; i++) {
            l.step(P(3), sr); if ((i & 15) == 0) for (int s = 0; s < N; s++) n1[s].set(F::Notch, clampf(P(1) * std::exp2(P(4) / 100 * 2 * l.sine() + s * .8f), 30, 18000), 0, P(2), sr);
            float y[2]; for (int k = 0; k < 2; k++) { float x = c[k < nch ? k : 0][i] + fb[k] * f; d[k].push(x); x = (x + d[k].read(P(5) * .001f * (float)sr * (k ? 1.07f : 1))) * .7f; for (int s = 0; s < N; s++) x = n1[s].tick(x, k); fb[k] = lp.low(clampf(x, -4, 4), k); y[k] = x; }
            mixOut(c, nch, i, y[0], y[1], mix, out);
        }
        meter[1].store(P(4) / 100 * 2 * l.sine());
    }
    float response(float fr) const override { float d = 0; for (int s = 0; s <= choice(0); s++) { SVF t; t.set(F::Notch, clampf(P(1) * std::exp2(meter[1].load() + s * .8f), 30, 18000), 0, P(2), sr); d += t.magDb(fr); } return linToDb(std::min(1.f, 2 - 2 * P(7) / 100) + dbToLin(std::max(-60.f, d)) * std::min(1.f, 2 * P(7) / 100)) - linToDb(std::min(1.f, 2 - 2 * P(7) / 100) + std::min(1.f, 2 * P(7) / 100)); }
};
struct MotionFilter : Plugin {
    SVF f[2]; LFO l; Tanh t; Delay d[2]; float env = 0, cut = 1000;
    void prepare() override { for (auto &x : d) x.prepare((int)(sr * 1.1)); }
    void process(float **c, int nch, int n, const float *const *sc) override {
        static const F ty[] = {F::LP, F::HP, F::BP, F::Notch}; const float dr = dbToLin(P(3)), er = coef(120, sr), ea = coef(5, sr), mix = P(12) / 100, out = dbToLin(P(13)), dt = P(10) * .001f * (float)sr, df = P(11) / 100;
        for (int i = 0; i < n; i++) {
            float k0 = 0; for (int k = 0; k < nch; k++) k0 = std::max(k0, std::fabs(sc ? sc[k][i] : c[k][i])); env = k0 + (k0 > env ? ea : er) * (env - k0); l.step(P(6), sr);
            if ((i & 15) == 0) { const float fr = P(1) * std::exp2(P(5) / 100 * 4 * l.shape(choice(4)) + P(7) / 100 * 6 * std::min(1.f, env * 2)); cut += (clampf(fr, 20, 18000) - cut) * .25f; for (int s = 0; s < 2; s++) f[s].set(ty[choice(0)], cut, 0, s ? .7 : P(2), sr); }
            for (int k = 0; k < nch; k++) { const float x = c[k][i]; float y = f[0].tick(t.tick(x * dr, k) / dr, k); if (on(8)) y = f[1].tick(y, k); if (on(9)) { const float e = d[k].read(dt); d[k].push(y + e * df); y += e * .6f; } c[k][i] = lerp(x, y, mix) * out; }
        }
        meter[1].store(cut);
    }
    float response(float fr) const override {
        static const F ty[] = {F::LP, F::HP, F::BP, F::Notch}; const float at = meter[1].load() > 1 ? meter[1].load() : P(1); float d = 0;
        for (int s = 0; s < (on(8) ? 2 : 1); s++) { SVF t; t.set(ty[choice(0)], at, 0, s ? .7 : P(2), sr); d += t.magDb(fr); }
        return linToDb(lerp(1, dbToLin(std::max(-90.f, d)), P(12) / 100));
    }
};
struct TapeFlanger : Plugin {
    Delay d[2], dry[2]; LFO l; float fb[2] = {}; OnePole lp;
    void prepare() override { for (auto &x : d) x.prepare((int)(sr * .08)); for (auto &x : dry) x.prepare((int)(sr * .08)); }
    void process(float **c, int nch, int n, const float *const *) override {
        lp.lp(P(6), sr); const float f = P(4) / 100, mix = P(0) / 100, out = dbToLin(P(8)), ds = (float)sr * .001f, inv = on(7) ? -1 : 1, base = P(1) * ds, dep = P(2) / 100, tp = on(5) ? base * dep * .5f + 2 : 0;
        for (int i = 0; i < n; i++) {
            l.step(P(3), sr); float y[2];
            for (int k = 0; k < 2; k++) { const float x = c[k < nch ? k : 0][i]; d[k].push(x + fb[k] * f); dry[k].push(x); y[k] = lp.low(d[k].read(std::max(2.f, base * (1 + dep * l.sine(k * P(9) / 360)) )), k) * inv; fb[k] = clampf(y[k], -4, 4); }
            for (int k = 0; k < nch; k++) c[k][i] = ((tp > 0 ? dry[k].read(tp) : c[k][i]) * (1 - mix * .5f) + y[k] * mix * .5f) * out * 1.2f;   // "tape" delays the dry path so the sweep crosses zero
        }
        meter[1].store(1 + dep * l.sine());
    }
    float response(float fr) const override {   // the comb at this moment, left channel
        const float w = 2 * (float)kPi * fr * .001f, D = P(1) * (meter[1].load() > 0 ? meter[1].load() : 1), tp = on(5) ? P(1) * P(2) / 100 * .5f : 0, f = P(4) / 100, m = P(0) / 100 * .5f, inv = on(7) ? -1.f : 1.f;
        const std::complex<float> z = std::polar(1.f, -w * D) * inv / std::sqrt(1 + fr * fr / (P(6) * P(6))); return linToDb(std::abs(std::polar(1.f, -w * tp) * (1 - m) + z / (1.f - f * z) * m)) + 1.58f + P(8);
    }
};
struct ModTrio : Plugin {
    LFO a, f, r; Delay d[2];
    void prepare() override { for (auto &x : d) x.prepare((int)(sr * .06)); }
    void process(float **c, int nch, int n, const float *const *) override {
        const float am = P(0) / 100, fm = P(3) / 100, ro = P(6) / 100, out = dbToLin(P(9));
        for (int i = 0; i < n; i++) {
            a.step(P(1), sr); f.step(P(4), sr); r.step(P(7), sr); float y[2];
            for (int k = 0; k < 2; k++) { d[k].push(c[k < nch ? k : 0][i]); const float w = std::min((float)sr * .012f, fm * 40 / std::max(.05f, P(4)) * .001f * (float)sr); y[k] = d[k].read(w + 3 + w * f.shape(choice(5))) * (1 - am * (.5f + .5f * a.shape(choice(2)))); }
            const float rot = ro * r.shape(choice(8)) * (float)kPi * .5f, cs = std::cos(rot), sn = std::sin(rot), l = y[0] * cs - y[1] * sn, q = y[0] * sn + y[1] * cs;
            if (nch == 2) { c[0][i] = l * out; c[1][i] = q * out; } else c[0][i] = y[0] * out;
        }
    }
};

// ---------------------------------------------------------------- pitch
struct Harmonizer : Plugin {
    Shifter s[3]; Delay d[3]; PitchDetect p;
    void prepare() override { for (auto &x : s) x.prepare(sr); for (auto &x : d) x.prepare((int)(sr * .6)); p.prepare(sr); }
    void process(float **c, int nch, int n, const float *const *) override {
        const float dir = dbToLin(P(0)), out = dbToLin(P(1)); const bool sync = choice(2) == 0;
        for (int i = 0; i < n; i++) {
            const float m = (c[0][i] + c[nch - 1][i]) * .5f; p.push(m); const float per = sync && p.conf > .6f && p.hz > 0 ? (float)sr / p.hz : 0; float L = c[0][i] * dir, R = c[nch - 1][i] * dir;
            for (int v = 0; v < 3; v++) { const int o = 3 + v * 6; if (!on(o)) continue; d[v].push(m); const float y = s[v].tick(d[v].read(P(o + 4) * .001f * (float)sr + 1), std::exp2((P(o + 1) + P(o + 2) / 100) / 12), per) * dbToLin(P(o + 3)), q = (P(o + 5) / 100 + 1) * .25f * (float)kPi; L += y * std::cos(q); R += y * std::sin(q); }
            if (nch == 2) { c[0][i] = L * out; c[1][i] = R * out; } else c[0][i] = (L + R) * .5f * out;
        }
        meter[1].store(p.hz);
    }
};
/// Finds the sung note, picks the nearest one in the scale and glides toward it. Works from the slow average of the pitch as well
/// as the pitch itself, so vibrato can be left alone.
struct VocalTune : Plugin {
    Retune s[2]; PitchDetect p; float cor = 0, avg = 0, bent = 0; int goal = -1, look = 0, quiet = 0; bool sung = false;
    void prepare() override { look = (int)(sr * .022); for (auto &x : s) x.prepare(look); p.prepare(sr); cor = avg = bent = 0; goal = -1; quiet = 0; sung = false; }
    int latency() const override { return look; }
    void process(float **c, int nch, int n, const float *const *) override {
        static const int sc[] = {0xFFF, 0xAB5, 0x5AD, 0x295, 0x4A9}; const int key = choice(0), mask = sc[choice(1)];
        const float sp = coef(std::max(.5f, P(2)), sr), slow = coef(160, sr), let = coef(60, sr), amt = P(3) / 100, tol = P(4) / 100, ref = P(5), mix = P(6) / 100, keep = P(7) / 100; float tgt = 0;
        for (int i = 0; i < n; i++) {
            p.push((c[0][i] + c[nch - 1][i]) * .5f); const bool v = p.conf > .8f && p.hz > 60 && p.hz < 1100; float per = 0;
            if (v) {
                const float note = 69 + 12 * std::log2(p.hz / ref); if (!sung || std::fabs(note - avg) > .8f) { avg = note; goal = -1; } avg = note + slow * (avg - note); sung = true; quiet = 0; per = (float)sr / p.hz;
                const float at = lerp(note, avg, keep); int best = goal; float d = goal < 0 ? 99 : std::fabs(goal - at) - .12f;   // the current note holds on a little, so a singer between two doesn't flip
                for (int q = (int)std::round(at) - 7; q <= (int)std::round(at) + 7; q++) if ((mask >> (((q - key) % 12 + 12) % 12) & 1) && std::fabs(q - at) < d) { d = std::fabs(q - at); best = q; }
                goal = best; const float e = goal - at, a = std::fabs(e); tgt = std::fabs(e) > 2.5f ? 0 : e * amt * (tol > 0 ? clampf(a / tol - 1, 0, 1) : 1); meter[2].store(note); meter[3].store((float)goal);
            } else { tgt = 0; if (++quiet > (int)(sr * .08)) sung = false; }
            const float k = v ? sp : let; cor = tgt + k * (cor - tgt); if (std::fabs(cor) < 1e-4f && tgt == 0) cor = 0; const double r = std::exp2(cor / 12);
            for (int k = 0; k < nch; k++) { const float y = s[k].tick(c[k][i], r, per); c[k][i] = mix >= 1 ? y : lerp(s[k].d.at(look), y, mix); }
        }
        meter[1].store(sung ? p.hz : 0); meter[4].store(cor * 100);
    }
};

// ---------------------------------------------------------------- stereo
struct StereoField : Plugin {
    SVF sh; float a = -99, b = -99;
    void process(float **c, int nch, int n, const float *const *) override {
        if (nch < 2) return; if (a != P(4) || b != P(5)) { a = P(4); b = P(5); sh.set(F::LowShelf, a, b, .6, sr); }
        const float w = P(0) / 100, as = P(1) / 100, rt = P(2) * (float)kPi / 180, cs = std::cos(rt), sn = std::sin(rt), out = dbToLin(P(3)); double sm = 0, ss = 0, st = 0;
        for (int i = 0; i < n; i++) { float m = (c[0][i] + c[1][i]) * .5f, s = sh.tick((c[0][i] - c[1][i]) * .5f, 0) * w; m += s * as * .5f; float l = m + s, r = m - s; const float L = l * cs - r * sn, R = l * sn + r * cs; c[0][i] = L * out; c[1][i] = R * out; sm += L * R; ss += L * L; st += R * R; }
        meter[1].store((float)(sm / std::sqrt(ss * st + 1e-12)));
    }
};
struct StereoMaker : Plugin {
    SVF ap[2][8]; Delay d; float last = -1;
    void prepare() override { d.prepare((int)(sr * .05)); }
    void process(float **c, int nch, int n, const float *const *) override {
        if (nch < 2) return; if (last != P(1)) { last = P(1); for (int i = 0; i < 8; i++) for (int k = 0; k < 2; k++) ap[k][i].set(F::AllPass, clampf(P(1) * std::exp2((i + k * .5f) * .85f), 20, 18000), 0, .9, sr); }
        const float w = P(0) / 100, out = dbToLin(P(3)), dl = P(2) * .001f * (float)sr;
        for (int i = 0; i < n; i++) { const float m = (c[0][i] + c[1][i]) * .5f, s0 = (c[0][i] - c[1][i]) * .5f; d.push(m); float a = d.read(std::max(1.f, dl)); for (auto &f : ap[0]) a = f.tick(a, 0); const float s = a * w * .8f; c[0][i] = (m + s0 + s) * out; c[1][i] = (m - s0 - s) * out; }   // the added side signal cancels in mono
    }
};
} // namespace

void registerSpace(std::vector<PluginDef> &v) {
    const char *R = "Reverb", *D = "Delay", *M = "Modulation", *P = "Pitch", *S = "Stereo"; const auto K = TP_UI_KNOBS;
    v.push_back({"heritageverb", "Heritage Verb", R, "Renaissance Reverb", "Twelve smooth algorithmic spaces.", K, true, false, {pick("Reverb", "Type", "Hall 1|Hall 2|Room|Chamber|Church|Plate 1|Plate 2|Small Room|Early Only|Echo Room|Ethereal|Drum Room"), lin("Reverb", "Pre-Delay", 0, 250, 20, "ms"), lg("Reverb", "Time", .2f, 15, 2, "s"), lin("Reverb", "Size", 20, 100, 50), lin("Reverb", "Diffusion", 0, 100, 70, "%"), lg("Decay", "Damping", 800, 20000, 6500), lin("Decay", "Low Ratio", .3f, 1.6f, 1, "x"), lin("Levels", "Early", -40, 6, -6, "dB"), lin("Levels", "Tail", -40, 6, 0, "dB"), lg("Tone", "Low Cut", 20, 1000, 120), lg("Tone", "High Cut", 1500, 20000, 12000), lin("Global", "Mix", 0, 100, 100, "%"), lin("Global", "Output", -24, 12, 0, "dB")}, make<HallVerb>()});
    v.push_back({"roomverb", "Room Verb", R, "TrueVerb", "Room size and source distance set the balance of direct, early and tail.", K, true, false, {lg("Room", "Room Size", 40, 8000, 900, "m3"), lin("Room", "Distance", 0, 20, 6, "m"), lg("Room", "Decay", .2f, 8, 1.4f, "s"), lin("Room", "Pre-Delay", 0, 150, 5, "ms"), lg("Tone", "Damping", 800, 20000, 7000), lg("Tone", "Low Cut", 20, 1000, 80), tog("Levels", "Early", true), tog("Levels", "Tail", true), tog("Levels", "Direct", false), lin("Levels", "Wet", 0, 100, 50, "%"), lin("Global", "Output", -24, 12, 0, "dB")}, make<RoomVerb>()});
    v.push_back({"impulseverb", "Impulse Verb", R, "IR-L Convolution Reverb", "Convolution reverb. Use a built-in space or load your own impulse response.", K, true, false, {pick("Impulse", "Space", "Studio|Theater|Concert Hall|Cathedral|Plate|Chamber|Ambience|Loaded IR", 1), lin("Impulse", "Decay", 25, 150, 100, "%"), lin("Impulse", "Pre-Delay", 0, 250, 10, "ms"), lg("Tone", "Low Cut", 20, 1000, 60), lg("Tone", "High Cut", 1500, 20000, 16000), lin("Global", "Mix", 0, 100, 100, "%"), lin("Global", "Output", -24, 12, 0, "dB")}, make<ImpulseVerb>()});
    v.push_back({"springverb", "Spring Verb", R, "Magma Springs", "Seven spring tanks.", K, true, false, {pick("Spring", "Tank", "Classic|Short|Long|Tight|Deep|Studio|Dub"), lg("Spring", "Decay", .5f, 8, 2.5f, "s"), lin("Spring", "Tone", 0, 10, 5), lin("Spring", "Wobble", 0, 10, 2), lin("Spring", "Drive", 0, 24, 0, "dB"), lin("Global", "Mix", 0, 100, 100, "%"), lin("Global", "Output", -24, 12, 0, "dB")}, make<SpringVerb>()});
    v.push_back({"lofispace", "Lo-Fi Space", R, "Lofi Space", "Worn-out reverb and delay.", K, true, false, {lg("Space", "Reverb", .3f, 10, 2.2f, "s"), lin("Space", "Delay", 20, 1200, 320, "ms"), lin("Space", "Feedback", 0, 95, 35, "%"), lin("Space", "Delay Level", 0, 100, 50, "%"), lin("Color", "Age", 0, 10, 5), lin("Color", "Wobble", 0, 10, 4), lin("Global", "Mix", 0, 100, 100, "%"), lin("Global", "Output", -24, 12, 0, "dB")}, make<LoFiSpace>()});
    v.push_back({"hybriddelay", "Hybrid Delay", D, "H-Delay Hybrid Delay", "From slap to ping-pong, with filters, modulation and analog color.", K, true, false, {pick("Time", "Sync", "ms|Tempo"), lg("Time", "Delay", 1, 3500, 350, "ms"), lin("Time", "Tempo", 40, 240, 120, "bpm"), pick("Time", "Note", "1/1|1/2|1/4|1/8|1/16|1/2.|1/4.|1/8.|1/2T|1/4T|1/8T", 2), lin("Time", "Feedback", 0, 110, 30, "%"), lg("Tone", "Low Cut", 20, 2000, 100), lg("Tone", "High Cut", 500, 20000, 8000), lg("Modulation", "Rate", .02f, 10, .4f), lin("Modulation", "Depth", 0, 100, 0, "%"), tog("Time", "Ping-Pong", false), pick("Tone", "Analog", "Off|Tape|Tube|Lo-Fi", 1), lin("Global", "Mix", 0, 100, 100, "%"), lin("Global", "Output", -24, 12, 0, "dB")}, make<HybridDelay>()});
    { std::vector<Param> p = {lin("Feedback", "Loop Time", 20, 6000, 1000, "ms"), lin("Feedback", "Feedback", 0, 95, 25, "%"), lin("Global", "Mix", 0, 100, 100, "%"), lin("Global", "Output", -24, 12, 0, "dB")}; for (int t = 0; t < 6; t++) { std::string g = "Tap " + std::to_string(t + 1); const char *G = g.c_str(); for (auto &x : {tog(G, "On", t < 2), lin(G, "Time", 1, 6000, 250.f * (t + 1), "ms"), lin(G, "Gain", -40, 6, -3.f * t, "dB"), lin(G, "Pan", -100, 100, t % 2 ? 60 : -60), lg(G, "High Cut", 500, 20000, 9000)}) p.push_back(x); }
      v.push_back({"tapdelay6", "Tap Delay 6", D, "SuperTap", "Six taps with their own time, level, pan and tone.", K, true, false, p, make<TapDelay>()}); }
    { std::vector<Param> p = {lin("Global", "Direct", -60, 6, 0, "dB"), lin("Modulation", "Depth", 0, 100, 20, "%"), lg("Modulation", "Rate", .05f, 5, .4f), lin("Global", "Output", -24, 12, 0, "dB"), lg("Global", "Voice Low Cut", 20, 1000, 120)}; const float det[] = {6, -6, 10, -10}, dl[] = {12, 18, 24, 31}, pan[] = {-80, 80, -40, 40}; for (int t = 0; t < 4; t++) { std::string g = "Voice " + std::to_string(t + 1); const char *G = g.c_str(); for (auto &x : {tog(G, "On", t < 2), lin(G, "Gain", -40, 6, -6, "dB"), lin(G, "Detune", -100, 100, det[t], "ct"), lin(G, "Delay", 0, 100, dl[t], "ms"), lin(G, "Pan", -100, 100, pan[t])}) p.push_back(x); }
      v.push_back({"doubler", "Quad Doubler", M, "Doubler", "Up to four detuned, delayed voices around the original.", K, true, false, p, make<Doubler>()}); }
    v.push_back({"flyby", "Flyby", M, "Doppler", "Moves the source past the listener with pitch, level and pan.", K, true, false, {lg("Path", "Time", .3f, 20, 4, "s"), lg("Path", "Distance", 1, 60, 8, "m"), lg("Path", "Speed", 2, 80, 25, "m/s"), pick("Path", "Direction", "Left to Right|Right to Left"), tog("Path", "Loop", true), lin("Global", "Mix", 0, 100, 100, "%"), tog("Path", "Run", true)}, make<Flyby>()});
    v.push_back({"riddle", "Riddle", M, "Enigma", "Swept notches inside a short feedback delay.", K, true, false, {pick("Notch", "Notches", "1|2|3|4", 2), lg("Notch", "Freq", 60, 8000, 600), lg("Notch", "Q", .3f, 10, 1.2f, ""), lg("Modulation", "Rate", .02f, 10, .25f), lin("Modulation", "Depth", 0, 100, 50, "%"), lg("Loop", "Delay", .2f, 200, 6, "ms"), lin("Loop", "Feedback", -90, 90, 40, "%"), lin("Global", "Mix", 0, 100, 50, "%"), lin("Global", "Output", -24, 12, 0, "dB")}, make<Riddle>()});
    v.push_back({"motionfilter", "Motion Filter", M, "MetaFilter", "Resonant filter with LFO, envelope and delay.", K, false, true, {pick("Filter", "Type", "Low-pass|High-pass|Band-pass|Notch"), lg("Filter", "Cutoff", 30, 18000, 1200), lg("Filter", "Resonance", .5f, 14, 1.5f, ""), lin("Filter", "Drive", 0, 24, 0, "dB"), pick("LFO", "Shape", "Sine|Triangle|Saw|Square"), lin("LFO", "LFO Depth", 0, 100, 30, "%"), lg("LFO", "Rate", .02f, 20, 1), lin("Envelope", "Env Depth", -100, 100, 0, "%"), tog("Filter", "24 dB", false), tog("Delay", "Delay On", false), lin("Delay", "Time", 1, 1000, 250, "ms"), lin("Delay", "Feedback", 0, 95, 30, "%"), lin("Global", "Mix", 0, 100, 100, "%"), lin("Global", "Output", -24, 12, 0, "dB")}, make<MotionFilter>()});
    v.push_back({"tapeflanger", "Tape Flanger", M, "MetaFlanger", "Tape flanging, phasing and chorus.", K, true, false, {lin("Global", "Mix", 0, 100, 100, "%"), lg("Flange", "Delay", .1f, 25, 2, "ms"), lin("Flange", "Depth", 0, 100, 70, "%"), lg("Flange", "Rate", .02f, 10, .2f), lin("Flange", "Feedback", -95, 95, 20, "%"), tog("Flange", "Tape", false), lg("Flange", "Tone", 500, 20000, 14000), tog("Flange", "Invert", false), lin("Global", "Output", -24, 12, 0, "dB"), lin("Flange", "Stereo", 0, 180, 60, "deg")}, make<TapeFlanger>()});
    v.push_back({"modtrio", "Mod Trio", M, "MondoMod", "Amplitude, frequency and rotation modulation.", K, true, false, {lin("Amplitude", "AM Depth", 0, 100, 0, "%"), lg("Amplitude", "AM Rate", .02f, 20, 4), pick("Amplitude", "AM Shape", "Sine|Triangle|Saw|Square"), lin("Frequency", "FM Depth", 0, 100, 15, "%"), lg("Frequency", "FM Rate", .02f, 20, 3), pick("Frequency", "FM Shape", "Sine|Triangle"), lin("Rotation", "Rot Depth", 0, 100, 0, "%"), lg("Rotation", "Rot Rate", .02f, 20, .5f), pick("Rotation", "Rot Shape", "Sine|Triangle"), lin("Global", "Output", -24, 12, 0, "dB")}, make<ModTrio>()});
    { std::vector<Param> p = {lin("Global", "Direct", -60, 6, 0, "dB"), lin("Global", "Output", -24, 12, 0, "dB"), pick("Global", "Source", "Monophonic|Polyphonic")}; const float st[] = {4, 7, 12}, pan[] = {-50, 50, 0}; for (int t = 0; t < 3; t++) { std::string g = "Voice " + std::to_string(t + 1); const char *G = g.c_str(); for (auto &x : {tog(G, "On", t == 0), lin(G, "Semitones", -24, 24, st[t], "st"), lin(G, "Cents", -100, 100, 0, "ct"), lin(G, "Gain", -40, 6, -8, "dB"), lin(G, "Delay", 0, 500, 0, "ms"), lin(G, "Pan", -100, 100, pan[t])}) p.push_back(x); }
      v.push_back({"harmonizer", "Harmonizer", P, "UltraPitch", "Three pitch-shifted voices.", K, true, false, p, make<Harmonizer>()}); }
    v.push_back({"vocaltune", "Vocal Tune", P, "Waves Tune Real-Time", "Real-time pitch correction to a key and scale. Low Amount and slow Speed stay natural.", TP_UI_TUNER, false, false, {pick("Scale", "Key", "C|C#|D|D#|E|F|F#|G|G#|A|A#|B"), pick("Scale", "Scale", "Chromatic|Major|Minor|Major Penta|Minor Penta"), lg("Correction", "Speed", .5f, 500, 40, "ms"), lin("Correction", "Amount", 0, 100, 100, "%"), lin("Correction", "Tolerance", 0, 50, 5, "ct"), lin("Scale", "Reference", 415, 465, 440, "Hz"), lin("Global", "Mix", 0, 100, 100, "%"), lin("Correction", "Keep Vibrato", 0, 100, 70, "%")}, make<VocalTune>()});
    v.push_back({"stereofield", "Stereo Field", S, "S1 Stereo Imager", "Width, asymmetry, rotation and bass width.", K, true, false, {lin("Image", "Width", 0, 300, 100, "%"), lin("Image", "Asymmetry", -100, 100, 0, "%"), lin("Image", "Rotation", -45, 45, 0, "deg"), lin("Global", "Output", -24, 12, 0, "dB"), lg("Shuffle", "Bass Freq", 50, 2000, 350), lin("Shuffle", "Bass Width", -12, 12, 0, "dB")}, make<StereoField>()});
    v.push_back({"stereomaker", "Stereo Maker", S, "PS22 Stereo Maker", "Creates width from mono. Folds back to the original in mono.", K, true, false, {lin("Image", "Spread", 0, 100, 50, "%"), lg("Image", "Freq", 50, 2000, 180), lin("Image", "Time", 0, 40, 8, "ms"), lin("Global", "Output", -24, 12, 0, "dB")}, make<StereoMaker>()});
}
} // namespace tp
