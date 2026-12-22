// Loudness, peak and tone readings for the mix assistant. Loudness follows ITU-R BS.1770.
#include "engine.h"

namespace tp {
struct Meter {
    double rate; int hop, at = 0; std::vector<float> k, r; double ks = 0, rs = 0, ll = 0, rr = 0, lr = 0; float pk = 0, tp = 0;
    struct BQ { double b0, b1, b2, a1, a2, x1[2] = {}, x2[2] = {}, y1[2] = {}, y2[2] = {}; double run(int c, double x) { const double y = b0 * x + b1 * x1[c] + b2 * x2[c] - a1 * y1[c] - a2 * y2[c]; x2[c] = x1[c]; x1[c] = x; y2[c] = y1[c]; y1[c] = y; return y; } } shelf, high;
    static constexpr int N = 8192, taps = 48; float fir[4][12]; float hist[2][24] = {}; int hp = 0; std::vector<float> win, mono, re, im; int fill = 0; std::vector<double> psd; FFTSetup fft;
    explicit Meter(double sr) : rate(sr), hop((int)std::lround(sr / 10)), win(N), mono(N), re(N / 2), im(N / 2), psd(N / 2, 0) {
        const double f0 = 1681.974450955533, G = 3.999843853973347, Q = .7071752369554196, K = std::tan(kPi * f0 / sr), V = std::pow(10, G / 20), B = std::pow(V, .4996667741545416), a = 1 + K / Q + K * K; shelf = {(V + B * K / Q + K * K) / a, 2 * (K * K - V) / a, (V - B * K / Q + K * K) / a, 2 * (K * K - 1) / a, (1 - K / Q + K * K) / a};
        const double q = .5003270373238773, k2 = std::tan(kPi * 38.13547087602444 / sr), c = 1 + k2 / q + k2 * k2; high = {1, -2, 1, 2 * (k2 * k2 - 1) / c, (1 - k2 / q + k2 * k2) / c};
        for (int p = 0; p < 4; p++) { double s = 0; for (int i = 0; i < 12; i++) { const double x = i * 4 + p - 23.5, w = .5 + .5 * std::cos(2 * kPi * x / taps), v = std::fabs(x) < 1e-9 ? 1 : std::sin(kPi * x / 4) / (kPi * x / 4); fir[p][i] = (float)(v * w); s += v * w; } for (auto &v : fir[p]) v /= (float)s; }
        vDSP_hann_window(win.data(), N, vDSP_HANN_NORM); fft = vDSP_create_fftsetup(13, kFFTRadix2);
    }
    ~Meter() { vDSP_destroy_fftsetup(fft); }
    void add(const float *l, const float *rt, int n) {
        for (int i = 0; i < n; i++) {
            const float x[2] = {l[i], rt ? rt[i] : l[i]}; hp = (hp + 11) % 12;
            for (int c = 0; c < (rt ? 2 : 1); c++) { const double y = high.run(c, shelf.run(c, x[c])); ks += y * y; pk = std::max(pk, std::fabs(x[c])); hist[c][hp] = hist[c][hp + 12] = x[c]; if (std::fabs(x[c]) > pk * .5f) for (auto &f : fir) { float s = 0; for (int j = 0; j < 12; j++) s += f[j] * hist[c][hp + j]; tp = std::max(tp, std::fabs(s)); } }
            if (rt) { rs += (x[0] * x[0] + x[1] * x[1]) * .5; ll += x[0] * x[0]; rr += x[1] * x[1]; lr += x[0] * x[1]; } else rs += x[0] * x[0];
            mono[fill++] = (x[0] + x[1]) * .5f; if (fill == N) spectrum();
            if (++at == hop) { k.push_back((float)(ks / hop)); r.push_back((float)(rs / hop)); ks = rs = 0; at = 0; }
        }
    }
    void spectrum() {
        std::vector<float> x(N); vDSP_vmul(mono.data(), 1, win.data(), 1, x.data(), 1, N); DSPSplitComplex z{re.data(), im.data()}; vDSP_ctoz((const DSPComplex *)x.data(), 2, &z, 1, N / 2); vDSP_fft_zrip(fft, &z, 1, 13, FFT_FORWARD); for (int i = 1; i < N / 2; i++) psd[i] += (double)re[i] * re[i] + (double)im[i] * im[i]; fill = 0;
    }
};
} // namespace tp

using namespace tp;
static Strip *stripAt(int i) { return i >= 0 && i < TP_MAX_STRIPS ? E().strips[i] : nullptr; }
extern "C" {
void *tp_meter_new(double rate) { return new Meter(rate); }
void tp_meter_free(void *m) { delete (Meter *)m; }
void tp_meter_add(void *m, const float *l, const float *r, int n) { ((Meter *)m)->add(l, r, n); }
int tp_meter_read(void *h, TPReading *o, float *k, float *r, int max) {
    auto &m = *(Meter *)h; if (o) { o->peak = linToDb(m.pk); o->truePeak = linToDb(std::max(m.pk, m.tp)); o->correlation = m.ll > 0 && m.rr > 0 ? (float)(m.lr / std::sqrt(m.ll * m.rr)) : 1;
        for (int b = 0; b < 10; b++) { const double c = 31.5 * std::pow(2, b); double s = 0; for (int i = 1; i < Meter::N / 2; i++) { const double f = i * m.rate / Meter::N; if (f >= c / std::sqrt(2) && f < c * std::sqrt(2)) s += m.psd[i]; } o->octave[b] = (float)(10 * std::log10(s + 1e-12)); } const float ref = o->octave[5]; for (float &v : o->octave) v = std::max(-90.f, v - ref); }
    const int n = std::min(max, (int)m.k.size()); if (k) std::memcpy(k, m.k.data(), n * 4); if (r) std::memcpy(r, m.r.data(), n * 4); return (int)m.k.size();
}

bool tp_render(const TPRender *job, int count, int64_t start, int64_t end, int bits, volatile float *prog, volatile bool *cancel) {
    auto &e = E(); if (e.playing || count < 1) return false; struct Out { Strip *s; std::unique_ptr<WavWriter> w; Meter *m; bool pre; int64_t skip, left; }; std::vector<Out> outs; bool ok = true;
    for (int i = 0; i < count; i++) { Out o{stripAt(job[i].strip), nullptr, (Meter *)job[i].meter, job[i].preFader, 0, end - start}; if (!o.s) return false; if (job[i].path) { o.w = std::make_unique<WavWriter>(); if (!o.w->open(job[i].path, e.rate, bits, 2)) return false; } outs.push_back(std::move(o)); }
    flushDenormals(); const bool loop = e.loopOn; const int64_t keep = e.playhead; e.loopOn = false; e.playhead = start; e.offline = true; e.startWorkers(nullptr);
    const int n = 256; for (int i = 0; i < 80; i++) e.process(nullptr, 0, nullptr, 0, n);   // settle smoothing with the transport stopped
    e.seek(start); e.playing = true; while (e.seeking) usleep(200); for (auto &o : outs) o.skip = o.s->outLatency; std::vector<float> b(n * 2); const int64_t total = end - start; int64_t most = total;
    while (most > 0) {
        if (cancel && *cancel) { ok = false; break; } e.process(nullptr, 0, nullptr, 0, n); most = 0;
        for (auto &o : outs) { const int a = (int)std::min<int64_t>(o.skip, n), k = (int)std::min<int64_t>(n - a, o.left); o.skip -= a; o.left -= k; most = std::max(most, o.left); if (!k) continue; const float *l = (o.pre ? o.s->pre : o.s->post)[0].data() + a, *r = (o.pre ? o.s->pre : o.s->post)[1].data() + a; if (o.m) o.m->add(l, r, k); if (o.w) { for (int i = 0; i < k; i++) { b[i * 2] = l[i]; b[i * 2 + 1] = r[i]; } o.w->write(b.data(), k); if (o.w->failed) ok = false; } }
        if (prog) *prog = 1 - (float)most / total; if (!ok) break;
    }
    e.playing = false; e.offline = false; e.loopOn = loop; e.playhead = keep; e.stopWorkers(); for (int i = 0; i < count; i++) if (outs[i].w) { outs[i].w->close(); if (!ok) unlink(job[i].path); } return ok;
}
bool tp_bounce(int strip, const char *path, int64_t start, int64_t end, int bits, volatile float *prog, volatile bool *cancel) { TPRender j{strip, path, nullptr, false}; return tp_render(&j, 1, start, end, bits, prog, cancel); }
}
