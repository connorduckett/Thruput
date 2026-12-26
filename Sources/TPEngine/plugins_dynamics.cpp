// Compressors, limiters, expanders, multiband dynamics, riders and de-essers.
// Convention: meter[0] is the overall gain change in dB (negative = reduction).
#include "plugin.h"

namespace tp {
namespace {

struct CompSettings {
    float thr = 0, ratio = 2, knee = 6, att = 10, rel = 100, makeup = 0, mix = 1, drive = 0, scHP = 0, punch = 0, ceiling = 0;
    bool autoRel = false, rms = false, opto = false;
};

struct CompP : Plugin {
    std::function<void(const CompP &, CompSettings &)> cfg;
    GRSmooth g; float ms = 0, fast = 0, slowE = 0, mk = 1; SVF hp; float hpF = -1; Tanh sat;
    explicit CompP(decltype(cfg) f) : cfg(std::move(f)) {}
    void process(float **c, int nch, int n, const float *const *sc) override {
        CompSettings s; cfg(*this, s);
        if (s.scHP != hpF) { hpF = s.scHP; hp.set(F::HP, std::max(10.f, hpF), 0, 0.707, sr); }
        const float att = coef(s.att, sr), rel = coef(s.rel, sr), slowRel = coef(std::max(600.f, s.rel * 6), sr), rmsC = coef(8, sr), fC = coef(1, sr), sC = coef(40, sr);
        const float mk1 = dbToLin(s.makeup), dmk = (mk1 - mk) / n, dr = dbToLin(s.drive) * 0.5f; float mn = 0, det = -120;
        for (int i = 0; i < n; i++) {
            float key = 0;
            for (int k = 0; k < nch; k++) { float x = sc ? sc[k][i] : c[k][i]; if (hpF > 10) x = hp.tick(x, k); key = std::max(key, std::fabs(x)); }
            ms = key * key + rmsC * (ms - key * key);
            const float lvl = linToDb(s.rms ? std::sqrt(ms) * 1.3f : key); det = std::max(det, lvl);
            float a = att;
            if (s.punch > 0) {   // slows the attack on transients so they pass through
                fast = key + (key > fast ? 0.5f : fC) * (fast - key); slowE = key + sC * (slowE - key);
                a = lerp(att, 0.9995f, s.punch * clampf((fast / (slowE + 1e-6f) - 1) * 0.5f, 0, 1));
            }
            const float tgt = compCurve(lvl, s.thr, s.ratio, s.knee);
            // Opto cells recover more slowly the harder they were hit
            const float r = s.opto ? lerp(rel, 0.99998f, clampf(-g.gr / 24, 0, 0.6f)) : rel;
            const float gr = g.tick(tgt, a, r, s.autoRel, slowRel); mn = std::min(mn, gr);
            mk += dmk; const float lin = dbToLin(std::max(gr, -99.f)) * mk;
            for (int k = 0; k < nch; k++) {
                float w = c[k][i] * lin;
                if (s.drive != 0) w = sat.tick(w * dr, k) / dr;
                c[k][i] = lerp(c[k][i], w, s.mix);
            }
        }
        meter[0].store(mn, std::memory_order_relaxed); meter[kDetector].store(det, std::memory_order_relaxed);
    }
    float transfer(float x) const override {
        CompSettings s; cfg(*this, s); const float dry = dbToLin(x), dr = dbToLin(s.drive) * 0.5f; float w = dbToLin(x + compCurve(x, s.thr, s.ratio, s.knee) + s.makeup);
        if (s.drive != 0) w = std::tanh(w * dr) / dr;
        return linToDb(lerp(dry, w, s.mix));
    }
};

/// Compressor + gate/expander with filtered sidechain, both visible at once.
struct DynOne : Plugin {
    GRSmooth cg; float gate = 0; int hold = 0; SVF f; float lf = -1, lq = -1; int lt = -1;
    enum { THR, RAT, KNEE, ATT, REL, MAKE, GON, GOPEN, GCLOSE, GFLOOR, GATT, GHOLD, GREL, SCT, SCF, SCQ, LISTEN, OUTG };
    bool open = false;
    void process(float **c, int nch, int n, const float *const *sc) override {
        if (lf != P(SCF) || lq != P(SCQ) || lt != choice(SCT)) {
            lf = P(SCF); lq = P(SCQ); lt = choice(SCT); static const F m[] = {F::BP, F::LP, F::HP, F::BP}; f.set(m[lt], lf, 0, lq, sr);
        }
        const float a = coef(P(ATT), sr), r = coef(P(REL), sr), ga = coef(P(GATT), sr), gr = coef(P(GREL), sr), mk = dbToLin(P(MAKE)), out = dbToLin(P(OUTG));
        float mn = 0, mg = 0, dt = -120;
        for (int i = 0; i < n; i++) {
            float key = 0, ls[2];
            for (int k = 0; k < nch; k++) { float x = sc ? sc[k][i] : c[k][i]; if (lt) x = f.tick(x, k); ls[k] = x; key = std::max(key, std::fabs(x)); }
            const float db = linToDb(key), g = cg.tick(compCurve(db, P(THR), P(RAT), P(KNEE)), a, r); mn = std::min(mn, g); dt = std::max(dt, db);
            if (on(GON)) {
                if (db > P(GOPEN)) { open = true; hold = (int)(P(GHOLD) * 0.001 * sr); } else if (db < P(GCLOSE)) { if (hold > 0) hold--; else open = false; }
                const float t = open ? 0 : P(GFLOOR); gate = t + (t > gate ? ga : gr) * (gate - t);
            } else gate = 0;
            mg = std::min(mg, gate);
            const float l = dbToLin(std::max(-99.f, g + gate)) * mk * out;
            for (int k = 0; k < nch; k++) c[k][i] = on(LISTEN) ? ls[k] : c[k][i] * l;
        }
        meter[0].store(mn); meter[1].store(mg); meter[kDetector].store(dt);
    }
    float transfer(float x) const override { return x + compCurve(x, P(THR), P(RAT), P(KNEE)) + (on(GON) && x <= P(GOPEN) ? P(GFLOOR) : 0) + P(MAKE) + P(OUTG); }
};

// ---------------------------------------------------------------- limiters
struct LimiterP : Plugin {
    int W; bool arc, dither; Lookahead la; Delay d[2]; Noise nz; float in0 = 1;
    LimiterP(int w, bool a, bool di) : W(w), arc(a), dither(di) {}
    int latency() const override { return W - 1; }
    void prepare() override { la.prepare(W); for (auto &x : d) x.prepare(W + 8); }
    void process(float **c, int nch, int n, const float *const *) override {
        const float in1 = dbToLin(-P(0)), di = (in1 - in0) / n, ceil = dbToLin(P(1)), rel = coef(P(2), sr); const bool useArc = arc && on(3);
        const int q = dither ? choice(arc ? 4 : 3) : 0; const float lsb = q == 1 ? 1 / 8388608.f : q == 2 ? 1 / 524288.f : 1 / 32768.f; float mn = 1, dt = 0;
        for (int i = 0; i < n; i++) {
            in0 += di; float pk = 0;
            for (int k = 0; k < nch; k++) { const float x = c[k][i] * in0; d[k].push(x); pk = std::max(pk, std::fabs(x)); }
            const float g = la.tick(pk > ceil ? ceil / pk : 1, rel, useArc); mn = std::min(mn, g); dt = std::max(dt, pk);
            for (int k = 0; k < nch; k++) {
                float y = clampf(d[k].at(W - 1) * g, -ceil, ceil);
                if (q) y = std::round(y / lsb + (nz.white() + nz.white()) * 0.5f) * lsb;
                c[k][i] = y;
            }
        }
        in0 = in1; meter[0].store(linToDb(mn), std::memory_order_relaxed); meter[kDetector].store(linToDb(dt) + P(0), std::memory_order_relaxed);
    }
    float transfer(float x) const override { return std::min(x - P(0), P(1)); }
};

/// Five-band limiter with a final brick wall.
struct MultiLimiter : Plugin {
    int W; Splitter<5> sp; Lookahead la[5], fin; Delay d[2][5], fd[2]; float x0[4] = {};
    explicit MultiLimiter(int w) : W(w) {}
    int latency() const override { return 2 * (W - 1); }
    void prepare() override { for (auto &l : la) l.prepare(W); fin.prepare(W); for (auto &c : d) for (auto &x : c) x.prepare(W + 8); for (auto &x : fd) x.prepare(W + 8); x0[0] = 0; }
    void process(float **c, int nch, int n, const float *const *) override {
        float xo[4]; bool ch = false; for (int i = 0; i < 4; i++) { xo[i] = P(3 + i); ch |= xo[i] != x0[i]; x0[i] = xo[i]; }
        if (ch) { std::sort(xo, xo + 4); sp.set(xo, 5, sr); }
        const float in = dbToLin(-P(0)), ceil = dbToLin(P(1)), rel = coef(P(2), sr); float bg[5], pr[5], mn[6] = {1, 1, 1, 1, 1, 1};
        for (int b = 0; b < 5; b++) { bg[b] = dbToLin(P(7 + b * 2)); pr[b] = dbToLin(P(8 + b * 2)); }
        for (int i = 0; i < n; i++) {
            float b[2][5], sum[2] = {};
            for (int k = 0; k < nch; k++) sp.tick(c[k][i] * in, k, b[k]);
            for (int j = 0; j < 5; j++) {
                float pk = 0; for (int k = 0; k < nch; k++) { d[k][j].push(b[k][j]); pk = std::max(pk, std::fabs(b[k][j])); }
                const float lim = ceil * pr[j], g = la[j].tick(pk > lim ? lim / pk : 1, rel, true); mn[j] = std::min(mn[j], g);
                for (int k = 0; k < nch; k++) sum[k] += d[k][j].at(W - 1) * g * bg[j];
            }
            float pk = 0; for (int k = 0; k < nch; k++) { fd[k].push(sum[k]); pk = std::max(pk, std::fabs(sum[k])); }
            const float g = fin.tick(pk > ceil ? ceil / pk : 1, rel, true); mn[5] = std::min(mn[5], g);
            for (int k = 0; k < nch; k++) c[k][i] = clampf(fd[k].at(W - 1) * g, -ceil, ceil);
        }
        for (int j = 0; j < 5; j++) meter[1 + j].store(linToDb(mn[j]));
        meter[0].store(linToDb(mn[5]) + linToDb(*std::min_element(mn, mn + 5)));
    }
    float transfer(float x) const override { return std::min(x - P(0), P(1)); }
};

// ---------------------------------------------------------------- multiband
/// Crossover bands plus optional floating bands. Range sets both direction and maximum gain change.
struct MultiDyn : Plugin {
    int nb, nf; bool linear; Splitter<6> sp; float x0[5] = {}, env[8] = {}, gain[8]; SVF fl[2], det[2]; float lastF[2][3] = {};
    static constexpr int N = 2048, HOP = 512; Convolver cv[2]; Delay full[2]; std::vector<float> band[2][6];
    enum { OUT = 0, XO = 1 };
    int base() const { return XO + nb - 1; }
    int I(int b, int o) const { return base() + b * 6 + o + (b >= nb ? (b - nb) * 2 : 0); }   // On Thr Range Gain Att Rel (+Freq Q when floating)
    MultiDyn(int b, int f, bool lp) : nb(b), nf(f), linear(lp) { std::fill(gain, gain + 8, 1.f); }
    int latency() const override { return linear ? N / 2 + HOP : 0; }
    void prepare() override {
        for (auto &c : band) for (auto &v : c) v.assign(16, 0);
        if (linear) for (int c = 0; c < 2; c++) { cv[c].prepare(HOP, N, nb - 1); full[c].prepare(N + HOP); }
        x0[0] = 0;
    }
    void design(const float *xo) {   // linear-phase low-passes; the bands are their differences
        FFT f(11); std::vector<float> re(N / 2), im(N / 2, 0.f), h(N);
        for (int j = 0; j < nb - 1; j++) {
            for (int i = 0; i < N / 2; i++) { const double r = (double)i * sr / N / xo[j]; re[i] = (float)(1 / (1 + r * r * r * r)); }
            im[0] = 0; std::fill(im.begin(), im.end(), 0.f);
            f.inv(re.data(), im.data(), h.data()); std::rotate(h.begin(), h.begin() + N / 2, h.end());
            for (int i = 0; i < N; i++) h[i] *= (0.5f - 0.5f * std::cos(2 * (float)kPi * i / N)) / N;
            for (auto &c : cv) c.setKernel(j, h.data(), N);
        }
    }
    float dynGain(int b, float pk, int m) {
        const float over = std::max(0.f, linToDb(pk) - P(I(b, 1))), rg = P(I(b, 2)), ar = std::fabs(rg);
        const float t = ar > 0.05f ? rg * over / (over + ar * 0.8f) : 0;
        const float a = std::exp(-m / (float)(sr * 0.001 * P(I(b, std::fabs(t) > std::fabs(env[b]) ? 4 : 5))));
        env[b] = t + a * (env[b] - t); meter[1 + b].store(env[b], std::memory_order_relaxed);
        return dbToLin(env[b] + P(I(b, 3)));
    }
    void process(float **c, int nch, int n, const float *const *sc) override {
        float xo[5]; bool ch = false; for (int i = 0; i < nb - 1; i++) { xo[i] = P(XO + i); ch |= xo[i] != x0[i]; x0[i] = xo[i]; }
        if (ch) { std::sort(xo, xo + nb - 1); if (linear) design(xo); else sp.set(xo, nb, sr); }
        const float out = dbToLin(P(OUT));
        for (int s = 0; s < n; s += 16) {
            const int m = std::min(16, n - s); float pk[8] = {};
            for (int f = 0; f < nf; f++) {   // floating bands key from the pre-split signal
                const int b = nb + f; const float fr = P(I(b, 6)), q = P(I(b, 7)); det[f].set(F::BP, fr, 0, q, sr);
                for (int k = 0; k < nch; k++) for (int i = 0; i < m; i++) pk[b] = std::max(pk[b], std::fabs(det[f].tick(sc ? sc[k][s + i] : c[k][s + i], k)));
            }
            for (int k = 0; k < nch; k++) for (int i = 0; i < m; i++) {
                float o[6]; const float x = c[k][s + i];
                if (linear) {
                    float l[6]; cv[k].tick(x, l); full[k].push(x); const float dx = full[k].at(latency()); float prev = 0;
                    for (int b = 0; b < nb - 1; b++) { o[b] = l[b] - prev; prev = l[b]; }
                    o[nb - 1] = dx - prev;
                } else sp.tick(x, k, o);
                for (int b = 0; b < nb; b++) { band[k][b][i] = o[b]; pk[b] = std::max(pk[b], std::fabs(o[b])); }
            }
            for (int k = 0; k < nch; k++) std::fill(c[k] + s, c[k] + s + m, 0.f);
            for (int b = 0; b < nb; b++) {
                const float g1 = on(I(b, 0)) ? dynGain(b, pk[b], m) : (meter[1 + b] = 0, 1.f), dg = (g1 - gain[b]) / m;
                for (int k = 0; k < nch; k++) { float g = gain[b]; for (int i = 0; i < m; i++) c[k][s + i] += band[k][b][i] * (g += dg); }
                gain[b] = g1;
            }
            for (int f = 0; f < nf; f++) {
                const int b = nb + f; if (!on(I(b, 0))) { meter[1 + b] = 0; continue; }
                const float g = linToDb(dynGain(b, pk[b], m)), now[3] = {P(I(b, 6)), g, P(I(b, 7))};
                if (std::fabs(now[0] - lastF[f][0]) + std::fabs(now[1] - lastF[f][1]) + std::fabs(now[2] - lastF[f][2]) > 1e-3f) { fl[f].set(F::Bell, now[0], now[1], now[2], sr); std::copy(now, now + 3, lastF[f]); }
                for (int k = 0; k < nch; k++) fl[f].run(c[k] + s, m, k);
            }
            for (int k = 0; k < nch; k++) for (int i = 0; i < m; i++) c[k][s + i] *= out;
        }
        float w = 0; for (int b = 0; b < nb + nf; b++) if (std::fabs(env[b]) > std::fabs(w)) w = env[b];
        meter[0].store(w, std::memory_order_relaxed);
    }
    float response(float fr) const override {
        float xo[5]; for (int i = 0; i < nb - 1; i++) xo[i] = P(XO + i); std::sort(xo, xo + nb - 1);
        float sum = 0, rest = 1;
        for (int b = 0; b < nb; b++) {
            const float r = b < nb - 1 ? std::pow(fr / xo[b], 4.f) : 0, w = b < nb - 1 ? rest / (1 + r) : rest; rest -= w;
            sum += w * (on(I(b, 0)) ? dbToLin(P(I(b, 3)) + meter[1 + b].load()) : 1);
        }
        float d = linToDb(sum) + P(OUT);
        for (int f = 0; f < nf; f++) { const int b = nb + f; if (!on(I(b, 0))) continue; SVF t; t.set(F::Bell, P(I(b, 6)), P(I(b, 3)) + meter[1 + b].load(), P(I(b, 7)), sr); d += t.magDb(fr); }
        return d;
    }
};
std::vector<Param> multiParams(int nb, int nf, std::vector<float> xo) {
    std::vector<Param> p = {lin("Global", "Output", -18, 18, 0, "dB")};
    for (int i = 0; i < nb - 1; i++) p.push_back(lg("Crossovers", ("X-Over " + std::to_string(i + 1)).c_str(), 30, 18000, xo[i]));
    for (int b = 0; b < nb + nf; b++) {
        std::string g = b < nb ? "Band " + std::to_string(b + 1) : "Float " + std::to_string(b - nb + 1); const char *G = g.c_str();
        for (auto &x : {tog(G, "On", b < nb), lin(G, "Threshold", -80, 0, -24, "dB"), lin(G, "Range", -24, 18, b < nb ? -6 : 0, "dB"), lin(G, "Gain", -18, 18, 0, "dB"),
                        lg(G, "Attack", 0.5f, 500, 10, "ms"), lg(G, "Release", 5, 5000, 100, "ms")}) p.push_back(x);
        if (b >= nb) { p.push_back(lg(G, "Freq", 30, 18000, b == nb ? 300 : 5000)); p.push_back(lg(G, "Q", 0.4f, 12, 2, "")); }
    }
    return p;
}

// ---------------------------------------------------------------- expanders, riders
/// Drops a source by a set range when it is quiet, and optionally when the stage around it is loud.
struct SourceExpander : Plugin {
    float env = 0, sEnv = 0, g = 0; SVF hp, lp; float a = -1, b = -1;
    void process(float **c, int nch, int n, const float *const *sc) override {
        if (a != P(3) || b != P(4)) { a = P(3); b = P(4); hp.set(F::HP, a, 0, 0.707, sr); lp.set(F::LP, b, 0, 0.707, sr); }
        static const float rl[] = {350, 120, 40}; const float d = coef(12, sr), at = coef(4, sr), rel = coef(rl[choice(2)], sr); float mn = 0, dt = -120;
        for (int i = 0; i < n; i++) {
            float k0 = 0, s0 = 0;
            for (int k = 0; k < nch; k++) k0 = std::max(k0, std::fabs(lp.tick(hp.tick(c[k][i], k), k)));
            if (sc) s0 = std::max(std::fabs(sc[0][i]), std::fabs(sc[1][i]));
            env = std::max(k0, k0 + d * (env - k0)); sEnv = std::max(s0, s0 + d * (sEnv - s0));
            float thr = P(0);
            if (sc && on(5)) thr = std::max(thr, linToDb(sEnv) + P(6));   // source must beat the ducking key to open fully
            const float lv = linToDb(env), t = P(1) * clampf((thr - lv) / 10, 0, 1); dt = std::max(dt, lv);
            g = t + (t > g ? at : rel) * (g - t); mn = std::min(mn, g);
            const float l = dbToLin(g + P(7)); for (int k = 0; k < nch; k++) c[k][i] *= l;
        }
        meter[0].store(mn); meter[kDetector].store(dt);
    }
    float transfer(float x) const override { return x + P(1) * clampf((P(0) - x) / 10, 0, 1) + P(7); }
};

/// Rides level toward a target like a hand on the fader.
struct Rider : Plugin {
    float ms = 0, sm = 0, g = 0; SVF hp;
    void prepare() override { hp.set(F::HP, 120, 0, 0.707, sr); }
    void process(float **c, int nch, int n, const float *const *sc) override {
        const float d = coef(on(5) ? 60 : 200, sr), sp = coef(on(5) ? 60 : 280, sr), rel = coef(900, sr);
        for (int i = 0; i < n; i++) {
            float e = 0, s = 0;
            for (int k = 0; k < nch; k++) { const float x = hp.tick(c[k][i], k); e += x * x; if (sc) s += sc[k][i] * sc[k][i]; }
            ms = e / nch + d * (ms - e / nch); sm = s / nch + d * (sm - s / nch);
            const float lvl = 0.5f * linToDb(ms); float tgt = P(0);
            if (sc) tgt = std::max(tgt, lerp(tgt, 0.5f * linToDb(sm) + 3, P(4) / 100));
            const bool active = lvl > P(3);
            const float t = active ? clampf(tgt - lvl, P(1), P(2)) : 0;
            g = t + (active ? sp : rel) * (g - t);
            const float l = dbToLin(g + P(6)); for (int k = 0; k < nch; k++) c[k][i] *= l;
        }
        meter[0].store(g); meter[1].store(0.5f * linToDb(ms)); meter[kDetector].store(0.5f * linToDb(ms));
    }
    float transfer(float x) const override { return x + (x > P(3) ? clampf(P(0) - x, P(1), P(2)) : 0) + P(6); }
};

/// Upward low-level and downward high-level dynamics, plus an optional gate and leveler.
struct LevelP : Plugin {
    bool quad; float env = 0, up = 0, dn = 0, gate = 0, lev = 0, slow = 0; Lookahead la; Delay d[2];
    explicit LevelP(bool q) : quad(q) {}
    int latency() const override { return 47; }
    void prepare() override { la.prepare(48); for (auto &x : d) x.prepare(64); }
    void process(float **c, int nch, int n, const float *const *) override {
        const float r = coef(80, sr), a = coef(1.5f, sr), rel = coef(150, sr), ur = coef(60, sr), sl = coef(400, sr), out = dbToLin(P(2)); float mn = 0, dt = -120;
        for (int i = 0; i < n; i++) {
            const float pk = std::max(std::fabs(c[0][i]), std::fabs(c[nch - 1][i])); env = std::max(pk, pk + r * (env - pk));
            const float db = linToDb(env); float g = 0; dt = std::max(dt, db);
            const float lo = P(0), low = lo > 0 ? clampf((-10 - db) / 30, 0, 1) * lo * clampf((db + 90) / 25, 0, 1) : 0;
            up = low + ur * (up - low); g += up;
            const float hi = P(1), t = compCurve(db, hi, 12, 8); dn = t + (t < dn ? a : rel) * (dn - t); g += dn - hi * 0.7f;
            if (quad) {
                const float gt = db < P(3) ? -40.f : 0.f; gate = gt + (gt > gate ? a : rel) * (gate - gt); g += gate;
                if (db > -60) { slow = db + sl * (slow - db); const float lt = clampf(P(4) - slow, -12, 12) * (P(5) / 100); lev = lt + sl * (lev - lt); }
                g += lev;
            }
            mn = std::min(mn, dn + gate);
            const float l = dbToLin(g) * out; const float p2 = pk * l, lg = la.tick(p2 > 0.98f ? 0.98f / p2 : 1, 0.9995f, true);
            for (int k = 0; k < nch; k++) { d[k].push(c[k][i] * l); c[k][i] = d[k].at(47) * lg; }
        }
        meter[0].store(mn); meter[1].store(up); meter[kDetector].store(dt);
    }
    float transfer(float x) const override {
        float g = P(0) * clampf((-10 - x) / 30, 0, 1) * clampf((x + 90) / 25, 0, 1) + compCurve(x, P(1), 12, 8) - P(1) * 0.7f;
        if (quad) { if (x < P(3)) g -= 40; if (x > -60) g += clampf(P(4) - x, -12, 12) * P(5) / 100; }
        return std::min(x + g + P(2), -0.2f);
    }
};

// ---------------------------------------------------------------- de-essers, transients, pump
struct DeEsserP : Plugin {
    int kind; SVF hp[2], lp[2], det; float f0 = -1, env = 0, tot = 0, g = 0;   // 0 classic, 1 split/wide, 2 relative
    explicit DeEsserP(int k) : kind(k) {}
    void process(float **c, int nch, int n, const float *const *) override {
        if (f0 != P(1)) { f0 = P(1); for (int s = 0; s < 2; s++) { hp[s].set(F::HP, f0, 0, M_SQRT1_2, sr); lp[s].set(F::LP, f0, 0, M_SQRT1_2, sr); } det.set(F::BP, f0 * 1.15, 0, 1.4, sr); }
        const float a = coef(0.5f, sr), r = coef(kind == 2 ? 25 : 50, sr), e = coef(3, sr), t = coef(20, sr); const bool bell = choice(3) == 1, wide = choice(4) == 1, listen = on(5); float mn = 0, dt = -120;
        for (int i = 0; i < n; i++) {
            float h[2], l[2], ds[2], k0 = 0, all = 0;
            for (int k = 0; k < nch; k++) {
                const float x = c[k][i]; h[k] = hp[1].tick(hp[0].tick(x, k), k); l[k] = lp[1].tick(lp[0].tick(x, k), k);
                ds[k] = bell ? det.tick(x, k) : h[k]; k0 = std::max(k0, std::fabs(ds[k])); all = std::max(all, std::fabs(x));
            }
            env = std::max(k0, k0 + e * (env - k0)); tot = std::max(all, all + t * (tot - all));
            const float lvl = kind == 2 ? (tot > 1e-3f ? linToDb(env / tot) - 6 : -99) : linToDb(env);   // relative mode ignores overall level
            dt = std::max(dt, lvl);
            const float tg = std::max(-P(2), compCurve(lvl, P(0), 6, 4)); g = tg + (tg < g ? a : r) * (g - tg); mn = std::min(mn, g);
            const float gl = dbToLin(g);
            for (int k = 0; k < nch; k++) c[k][i] = listen ? ds[k] : wide ? (l[k] + h[k]) * gl : l[k] + h[k] * gl;
        }
        meter[0].store(mn); meter[kDetector].store(dt);
    }
    float transfer(float x) const override { return x + std::max(-P(2), compCurve(x, P(0), 6, 4)); }
};
struct Transient : Plugin {
    float f = 0, s = 0, sf = 0, g = 0; Tanh sat;
    void process(float **c, int nch, int n, const float *const *) override {
        const float fa = coef(0.3f, sr), sa = coef(lerp(12, 40, P(2) / 100), sr), r = coef(60, sr), sr2 = coef(lerp(150, 700, P(3) / 100), sr), sm = coef(0.4f, sr), out = dbToLin(P(5)), mix = P(6) / 100; float ext = 0;
        for (int i = 0; i < n; i++) {
            const float k0 = std::max(std::fabs(c[0][i]), std::fabs(c[nch - 1][i])) + 1e-6f;
            f = k0 + (k0 > f ? fa : r) * (f - k0); s = k0 + (k0 > s ? sa : r) * (s - k0); sf = k0 + (k0 > sf ? fa : sr2) * (sf - k0);
            float t = 0;
            if (linToDb(f) > P(4)) t = clampf(linToDb(f / s), 0, 12) / 12 * P(0) * 1.5f + clampf(linToDb(sf / f), 0, 18) / 18 * P(1) * 1.5f;
            g = t + sm * (g - t); if (std::fabs(g) > std::fabs(ext)) ext = g;
            const float l = dbToLin(g);
            for (int k = 0; k < nch; k++) { const float x = c[k][i]; float w = x * l; if (on(7)) w = sat.tick(w * 0.8f, k) * 1.25f; c[k][i] = lerp(x, w * out, mix); }
        }
        meter[0].store(ext);
    }
};
struct Pumper : Plugin {
    double ph = 1; float env = 0; bool was = false;
    void process(float **c, int nch, int n, const float *const *sc) override {
        static const double div[] = {1, 2, 4, 8}; const double inc = P(1) / 60 * div[choice(2)] / 2 / sr; const float d = coef(10, sr); float mn = 0;
        for (int i = 0; i < n; i++) {
            if (sc) { const float k = std::max(std::fabs(sc[0][i]), std::fabs(sc[1][i])); env = std::max(k, k + d * (env - k)); const bool h = linToDb(env) > -26; if (h && !was) ph = 0; was = h; ph = std::min(1.0, ph + inc); }
            else { ph += inc; if (ph >= 1) ph -= 1; }
            const float t = (float)std::min(1.0, ph / 0.85), curve = 0.5f + 0.5f * std::cos((float)kPi * t), att = clampf((float)(ph / inc) / (0.003f * (float)sr), 0, 1);
            const float g = -P(0) / 10 * 30 * curve * att; mn = std::min(mn, g); const float l = dbToLin(g);
            for (int k = 0; k < nch; k++) c[k][i] *= l;
        }
        meter[0].store(mn);
    }
};
std::function<Plugin *()> comp(std::function<void(const CompP &, CompSettings &)> f) { return [f] { return new CompP(f); }; }
} // namespace

void registerDynamics(std::vector<PluginDef> &v) {
    const char *D = "Dynamics", *M = "Multiband", *L = "Limiter";
    v.push_back({"multidyn6", "Multi Dynamics 6", M, "C6 Multiband Compressor", "Four crossover bands plus two floating bands, with external key.", TP_UI_MULTI, false, true, multiParams(4, 2, {120, 1200, 6000}), [] { return new MultiDyn(4, 2, false); }});
    v.push_back({"multidyn4", "Multi Dynamics 4", M, "C4 Multiband Compressor", "Four bands of compression, expansion and dynamic EQ.", TP_UI_MULTI, false, false, multiParams(4, 0, {120, 1200, 6000}), [] { return new MultiDyn(4, 0, false); }});
    v.push_back({"linearmulti", "Linear Multi Dynamics", M, "Linear Phase Multiband Compressor", "Five bands split by linear-phase crossovers.", TP_UI_MULTI, false, false, multiParams(5, 0, {90, 500, 2500, 8000}), [] { return new MultiDyn(5, 0, true); }});
    v.push_back({"busglue", "Bus Glue G", D, "SSL G-Master Buss Compressor", "Console-style stereo bus compressor.", TP_UI_COMP, true, true,
        {lin("Compressor", "Threshold", -30, 10, -6, "dB"), pick("Compressor", "Ratio", "2:1|4:1|10:1", 1), pick("Compressor", "Attack", "0.1|0.3|1|3|10|30", 4), pick("Compressor", "Release", "0.1|0.3|0.6|1.2|Auto", 4),
         lin("Compressor", "Makeup", -5, 15, 0, "dB"), lg("Sidechain", "Key Low Cut", 10, 300, 10), lin("Global", "Mix", 0, 100, 100, "%")},
        comp([](const CompP &p, CompSettings &s) { static const float r[] = {2, 4, 10}, a[] = {0.1f, 0.3f, 1, 3, 10, 30}, rl[] = {100, 300, 600, 1200, 120};
            s.thr = p.P(0); s.ratio = r[p.choice(1)]; s.knee = s.ratio < 3 ? 10 : s.ratio < 5 ? 6 : 3; s.att = a[p.choice(2)]; s.rel = rl[p.choice(3)]; s.autoRel = p.choice(3) == 4; s.makeup = p.P(4); s.scHP = p.P(5); s.mix = p.P(6) / 100; s.drive = -8; })});
    v.push_back({"sourceexpander", "Source Expander", D, "PSE Primary Source Expander", "Lowers stage bleed around a vocal or instrument. Key it from the band to duck when the stage is loud.", TP_UI_COMP, false, true,
        {lin("Expander", "Threshold", -80, 0, -35, "dB"), lin("Expander", "Range", -30, 0, -8, "dB"), pick("Expander", "Release", "Slow|Medium|Fast", 1), lg("Sidechain", "Key Low Cut", 20, 2000, 100), lg("Sidechain", "Key High Cut", 1000, 20000, 9000),
         tog("Ducking", "Duck From Key", true), lin("Ducking", "Duck Offset", -40, 20, -12, "dB"), lin("Global", "Output", -18, 18, 0, "dB")}, make<SourceExpander>()});
    v.push_back({"vocalrider", "Level Rider", D, "Vocal Rider", "Rides a vocal to a target level. Key it from the music bus to stay on top of the mix.", TP_UI_COMP, false, true,
        {lin("Rider", "Target", -50, 0, -22, "dB"), lin("Rider", "Range Min", -18, 0, -6, "dB"), lin("Rider", "Range Max", 0, 18, 6, "dB"), lin("Rider", "Vocal Gate", -80, -10, -48, "dB"), lin("Music", "Music Sensitivity", 0, 100, 0, "%"), tog("Rider", "Fast", false), lin("Global", "Output", -18, 18, 0, "dB")}, make<Rider>()});
    v.push_back({"dynone", "Dyn One", D, "C1 Compressor", "Compressor and gate with a filtered key.", TP_UI_COMP, false, true,
        {lin("Compressor", "Threshold", -60, 0, -18, "dB"), lg("Compressor", "Ratio", 1, 50, 3, ":1"), lin("Compressor", "Knee", 0, 24, 4, "dB"), lg("Compressor", "Attack", 0.05f, 500, 5, "ms"), lg("Compressor", "Release", 1, 5000, 100, "ms"), lin("Compressor", "Makeup", 0, 30, 0, "dB"),
         tog("Gate", "Gate On", false), lin("Gate", "Open", -80, 0, -40, "dB"), lin("Gate", "Close", -80, 0, -46, "dB"), lin("Gate", "Floor", -90, 0, -60, "dB"), lg("Gate", "Gate Attack", 0.05f, 100, 0.3f, "ms"), lin("Gate", "Hold", 0, 1000, 40, "ms"), lg("Gate", "Gate Release", 1, 3000, 120, "ms"),
         pick("Sidechain", "Key Filter", "Wide|Low|High|Band"), lg("Sidechain", "Key Freq", 20, 18000, 1000), lg("Sidechain", "Key Q", 0.3f, 10, 0.8f, ""), tog("Sidechain", "Listen", false), lin("Global", "Output", -24, 24, 0, "dB")}, make<DynOne>()});
    v.push_back({"heritagecomp", "Heritage Comp", D, "Renaissance Compressor", "Opto or electro behaviour with automatic release.", TP_UI_COMP, false, false,
        {lin("Compressor", "Threshold", -60, 0, -18, "dB"), lg("Compressor", "Ratio", 1, 50, 3, ":1"), lg("Compressor", "Attack", 0.5f, 500, 16, "ms"), lg("Compressor", "Release", 5, 5000, 160, "ms"), lin("Compressor", "Gain", -30, 30, 0, "dB"),
         pick("Character", "Release Mode", "Auto|Manual"), pick("Character", "Behavior", "Electro|Opto"), pick("Character", "Tone", "Smooth|Warm")},
        comp([](const CompP &p, CompSettings &s) { s.thr = p.P(0); s.ratio = p.P(1); s.att = p.P(2); s.rel = p.P(3); s.makeup = p.P(4); s.autoRel = p.choice(5) == 0; s.opto = p.choice(6) == 1; s.knee = 8; s.drive = p.choice(7) ? -2 : 0; })});
    v.push_back({"stringcomp", "String Comp", D, "Renaissance Axx", "Three-control compressor for guitars and other strings.", TP_UI_COMP, false, false,
        {lin("Compressor", "Threshold", -60, 0, -20, "dB"), lg("Compressor", "Attack", 0.5f, 100, 8, "ms"), lin("Compressor", "Gain", -12, 24, 0, "dB")},
        comp([](const CompP &p, CompSettings &s) { s.thr = p.P(0); s.ratio = 5; s.knee = 10; s.att = p.P(1); s.rel = 110; s.autoRel = true; s.makeup = p.P(2) - p.P(0) * 0.35f; })});
    v.push_back({"voicecomp", "Voice Comp", D, "Renaissance Vox", "One-fader vocal compression with a gentle gate and limiter.", TP_UI_COMP, false, false,
        {lin("Voice", "Gate", -100, 0, -100, "dB"), lin("Voice", "Comp", -40, 0, -12, "dB"), lin("Voice", "Gain", -24, 12, 0, "dB")}, [] {
            struct V : Plugin { float env = 0, gate = 0; GRSmooth g; Lookahead la; Delay d[2];
                int latency() const override { return 47; } void prepare() override { la.prepare(48); for (auto &x : d) x.prepare(64); }
                void process(float **c, int nch, int n, const float *const *) override {
                    const float r = coef(30, sr), a = coef(1.2f, sr), rel = coef(90, sr), sl = coef(700, sr), gr = coef(200, sr), mk = dbToLin(P(2) - P(1) * 0.6f); float mn = 0, dt = -120;
                    for (int i = 0; i < n; i++) {
                        const float pk = std::max(std::fabs(c[0][i]), std::fabs(c[nch - 1][i])); env = std::max(pk, pk + r * (env - pk)); const float db = linToDb(env); dt = std::max(dt, db);
                        const float gt = P(0) > -99 ? clampf((db - P(0)) * 1.5f, -40, 0) : 0; gate = gt + (gt > gate ? a : gr) * (gate - gt);
                        const float x = g.tick(compCurve(db, P(1), 5, 8), a, rel, true, sl); mn = std::min(mn, x);
                        const float l = dbToLin(x + gate) * mk, p2 = pk * l, lg = la.tick(p2 > 0.98f ? 0.98f / p2 : 1, 0.9994f, true);
                        for (int k = 0; k < nch; k++) { d[k].push(c[k][i] * l); c[k][i] = d[k].at(47) * lg; }
                    }
                    meter[0].store(mn); meter[kDetector].store(dt); }
                float transfer(float x) const override { return std::min(-0.2f, x + compCurve(x, P(1), 5, 8) + (P(0) > -99 ? clampf((x - P(0)) * 1.5f, -40, 0) : 0) + P(2) - P(1) * 0.6f); } };
            return new V; }});
    v.push_back({"hybridcomp", "Hybrid Comp", D, "H-Comp Hybrid Compressor", "Transistor, tube and opto flavours with punch and parallel mix.", TP_UI_COMP, false, true,
        {lin("Compressor", "Threshold", -60, 0, -18, "dB"), lg("Compressor", "Ratio", 1, 50, 4, ":1"), lg("Compressor", "Attack", 0.05f, 200, 5, "ms"), lg("Compressor", "Release", 5, 2000, 100, "ms"), lin("Compressor", "Punch", 0, 100, 0, "%"),
         pick("Character", "Analog", "Off|Tube|Transistor|Opto", 1), lin("Global", "Output", -24, 24, 0, "dB"), lin("Global", "Mix", 0, 100, 100, "%"), lg("Sidechain", "Key Low Cut", 10, 500, 10)},
        comp([](const CompP &p, CompSettings &s) { s.thr = p.P(0); s.ratio = p.P(1); s.att = p.P(2); s.rel = p.P(3); s.punch = p.P(4) / 100; const int a = p.choice(5); s.drive = a == 1 ? -1 : a == 2 ? 2 : a == 3 ? -4 : 0; s.opto = a == 3; s.knee = a == 2 ? 2 : 7; s.makeup = p.P(6); s.mix = p.P(7) / 100; s.scHP = p.P(8); })});
    v.push_back({"diodecomp", "Diode Comp 54", D, "V-Comp (2254)", "Diode-bridge style compressor with transformer warmth.", TP_UI_COMP, false, false,
        {lin("Compressor", "Threshold", -40, 10, -12, "dB"), pick("Compressor", "Ratio", "1.5:1|2:1|3:1|4:1|6:1", 2), pick("Compressor", "Release", "100|400|800|1500|Auto", 1), lin("Compressor", "Gain", 0, 24, 0, "dB"), lin("Character", "Analog", 0, 100, 50, "%")},
        comp([](const CompP &p, CompSettings &s) { static const float r[] = {1.5f, 2, 3, 4, 6}, rl[] = {100, 400, 800, 1500, 200}; s.thr = p.P(0); s.ratio = r[p.choice(1)]; s.knee = 10; s.att = 5; s.rel = rl[p.choice(2)]; s.autoRel = p.choice(2) == 4; s.makeup = p.P(3); s.rms = true; s.drive = lerp(-14, 4, p.P(4) / 100); })});
    v.push_back({"twolevel", "Two Level", D, "MV2", "Raise quiet detail and hold back peaks with two controls.", TP_UI_COMP, false, false,
        {lin("Levels", "Low Level", 0, 24, 0, "dB"), lin("Levels", "High Level", -40, 0, 0, "dB"), lin("Global", "Output", -24, 24, 0, "dB")}, [] { return new LevelP(false); }});
    v.push_back({"quadlevel", "Quad Level", D, "MaxxVolume", "Gate, low-level lift, leveler and high-level compression together.", TP_UI_COMP, false, false,
        {lin("Levels", "Low Level", 0, 24, 0, "dB"), lin("Levels", "High Level", -40, 0, 0, "dB"), lin("Global", "Output", -24, 24, 0, "dB"), lin("Gate", "Gate", -90, 0, -90, "dB"), lin("Leveler", "Level Target", -40, 0, -18, "dB"), lin("Leveler", "Leveler", 0, 100, 0, "%")}, [] { return new LevelP(true); }});
    v.push_back({"peaklimit1", "Peak Limit 1", L, "L1 Ultramaximizer", "Look-ahead peak limiter with output quantising.", TP_UI_LIMITER, false, false,
        {lin("Limiter", "Threshold", -30, 0, 0, "dB"), lin("Limiter", "Ceiling", -30, 0, -0.3f, "dB"), lg("Limiter", "Release", 0.1f, 1000, 1, "ms"), pick("Output", "Dither", "Off|24-bit|20-bit|16-bit")}, [] { return new LimiterP(64, false, true); }});
    v.push_back({"peaklimit2", "Peak Limit 2", L, "L2 Ultramaximizer", "Brick-wall limiter with automatic release control.", TP_UI_LIMITER, false, false,
        {lin("Limiter", "Threshold", -30, 0, 0, "dB"), lin("Limiter", "Ceiling", -30, 0, -0.3f, "dB"), lg("Limiter", "Release", 0.1f, 1000, 10, "ms"), tog("Limiter", "Auto Release", true), pick("Output", "Dither", "Off|24-bit|20-bit|16-bit")}, [] { return new LimiterP(96, true, true); }});
    auto ml = [] { std::vector<Param> p = {lin("Limiter", "Threshold", -30, 0, 0, "dB"), lin("Limiter", "Ceiling", -30, 0, -0.3f, "dB"), lg("Limiter", "Release", 0.1f, 1000, 20, "ms"), lg("Crossovers", "X-Over 1", 30, 500, 90), lg("Crossovers", "X-Over 2", 200, 2000, 500), lg("Crossovers", "X-Over 3", 1000, 8000, 2500), lg("Crossovers", "X-Over 4", 3000, 18000, 8000)};
        for (int b = 1; b <= 5; b++) { std::string g = "Band " + std::to_string(b); p.push_back(lin(g.c_str(), "Gain", -12, 12, 0, "dB")); p.push_back(lin(g.c_str(), "Priority", -12, 12, 0, "dB")); } return p; };
    v.push_back({"multilimit", "Multi Limit", L, "L3 Ultramaximizer", "Five-band peak limiter with a final brick wall.", TP_UI_LIMITER, false, false, ml(), [] { return new MultiLimiter(96); }});
    v.push_back({"multilimitll", "Multi Limit LL", L, "L3-LL Ultramaximizer", "The same limiter with a short look-ahead for live use.", TP_UI_LIMITER, false, false, ml(), [] { return new MultiLimiter(16); }});
    auto ess = [](float f, float t) { return std::vector<Param>{lin("De-Esser", "Threshold", -60, 0, t, "dB"), lg("De-Esser", "Freq", 2000, 14000, f), lin("De-Esser", "Max Reduction", 0, 24, 10, "dB"), pick("De-Esser", "Detector", "High-pass|Band-pass"), pick("De-Esser", "Mode", "Split|Wide"), tog("De-Esser", "Listen", false)}; };
    v.push_back({"deess", "De-Ess Classic", D, "DeEsser", "Straightforward sibilance control.", TP_UI_COMP, false, false, ess(5500, -30), [] { return new DeEsserP(0); }});
    v.push_back({"deessheritage", "De-Ess Heritage", D, "Renaissance DeEsser", "Phase-matched split or wideband de-essing.", TP_UI_COMP, false, false, ess(6500, -28), [] { return new DeEsserP(1); }});
    v.push_back({"deessrelative", "De-Ess Adaptive", D, "Sibilance", "Tracks sibilance relative to the voice, so it works the same at any level.", TP_UI_COMP, false, false, ess(5000, -14), [] { return new DeEsserP(2); }});
    v.push_back({"transient", "Transient Shaper", D, "Smack Attack", "Shape attack and sustain of drums and percussion.", TP_UI_COMP, false, false,
        {lin("Shape", "Attack", -12, 12, 0, "dB"), lin("Shape", "Sustain", -12, 12, 0, "dB"), lin("Shape", "Attack Length", 0, 100, 40, "%"), lin("Shape", "Sustain Length", 0, 100, 40, "%"), lin("Shape", "Sensitivity", -80, 0, -50, "dB"), lin("Global", "Output", -18, 18, 0, "dB"), lin("Global", "Mix", 0, 100, 100, "%"), tog("Global", "Soft Clip", false)}, make<Transient>()});
    v.push_back({"onepump", "One Pump", D, "OneKnob Pumper", "Rhythmic ducking from tempo, or from an external key.", TP_UI_COMP, false, true, {lin("Pump", "Pump", 0, 10, 4), lin("Pump", "Tempo", 40, 220, 120, "bpm"), pick("Pump", "Rate", "1/2|1/4|1/8|1/16", 1)}, make<Pumper>()});
}
} // namespace tp
