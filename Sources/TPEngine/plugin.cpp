#include "plugin.h"

namespace tp {

const std::vector<PluginDef> &registry() {
    static const std::vector<PluginDef> all = [] {
        std::vector<PluginDef> v;
        registerEQ(v); registerDynamics(v); registerTone(v); registerSpace(v); registerUtility(v);
        return v;
    }();
    return all;
}

Plugin *makePlugin(int index, double sr) {
    const auto &r = registry();
    if (index < 0 || index >= (int)r.size()) return nullptr;
    Plugin *p = r[index].make();
    p->def = &r[index];
    p->init(sr);
    return p;
}

void Plugin::init(double rate) {
    sr = rate;
    for (int i = 0; i < kMaxParams; i++) par[i] = i < (int)def->params.size() ? def->params[i].def : 0.f;
    for (auto &m : meter) m = 0;
    meter[kDetector] = -120;
    for (auto &t : tap) t.assign(kTap, 0);
    for (auto &b : dryBuf) b.assign(TP_MAX_BLOCK, 0);
    prepare();
    if (latency() > 0) for (auto &d : dry) d.prepare(latency() + 8);
}

void Plugin::run(float **c, int nch, int n, const float *const *sc) {
    const float target = bypass.load(std::memory_order_relaxed) ? 1.f : 0.f;
    const int lat = latency();
    if (tapOn.load(std::memory_order_relaxed))
        for (int k = 0; k < 2; k++) { float pk = inPeak[k].load(std::memory_order_relaxed); const float *x = c[k < nch ? k : 0]; for (int i = 0; i < n; i++) pk = std::max(pk, std::fabs(x[i])); inPeak[k].store(pk, std::memory_order_relaxed); }
    const bool needDry = lat > 0 || target != bypassMix || target > 0;
    if (needDry)
        for (int k = 0; k < nch; k++) {
            if (lat > 0) for (int i = 0; i < n; i++) { dry[k].push(c[k][i]); dryBuf[k][i] = dry[k].at(lat); }
            else std::memcpy(dryBuf[k].data(), c[k], n * sizeof(float));
        }
    if (target > 0 && bypassMix >= 1) {
        for (int k = 0; k < nch; k++) std::memcpy(c[k], dryBuf[k].data(), n * sizeof(float));
        for (int i = 0; i < kMeters; i++) meter[i].store((i > 0 && i <= levelMeters) || i == kDetector ? -120.f : 0.f, std::memory_order_relaxed);
    } else {
        process(c, nch, n, sc);
        for (int k = 0; k < nch; k++) for (int i = 0; i < n; i++) if (!std::isfinite(c[k][i])) c[k][i] = 0;
        if (target != bypassMix) {   // ~5 ms crossfade so bypass never clicks
            float step = (float)(1 / (0.005 * sr)) * (target > bypassMix ? 1 : -1), m = bypassMix;
            for (int i = 0; i < n; i++) {
                m = clampf(m + step, 0, 1);
                for (int k = 0; k < nch; k++) c[k][i] = lerp(c[k][i], dryBuf[k][i], m);
            }
            bypassMix = m;
        }
    }
    if (tapOn.load(std::memory_order_relaxed)) {
        uint32_t w = tapPos.load(std::memory_order_relaxed);
        for (int i = 0; i < n; i++, w++) { tap[0][w & (kTap - 1)] = c[0][i]; tap[1][w & (kTap - 1)] = c[nch > 1 ? 1 : 0][i]; }
        tapPos.store(w, std::memory_order_release);
    }
}

} // namespace tp
