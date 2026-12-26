// Drum timing: finds hits across several mics at once, works out the beat, and plans where to cut and how far to
// move each piece. Every mic is cut at the same place and moved by the same amount, so they stay in phase.
#include "engine.h"

namespace tp {
struct Beat {
    std::vector<ClipList> tracks; double rate = 48000; std::vector<double> power;   // mean square per track, set by hits()
    /// The timeline of one track, stereo summed to mono.
    void read(int t, int64_t at, float *d, int n, std::vector<float> &b, std::vector<uint8_t> &raw) const {
        std::fill(d, d + n, 0.f); if ((int)b.size() < n) b.resize(n);
        for (auto &c : tracks[t]) {
            const int64_t a = std::max(at, c.start), e = std::min(at + n, c.start + c.length); if (a >= e) continue; const int k = (int)(e - a), o = (int)(a - at), nf = c.f[1] ? 2 : 1; const int64_t rel = a - c.start;
            for (int i = 0; i < k; i++) { const int64_t r = rel + i, q = c.length - r; float g = 1; if (r < c.fadeIn) g = (float)r / c.fadeIn; if (q < c.fadeOut) g = std::min(g, (float)q / c.fadeOut); d[o + i] *= 1 - g; }
            for (int f = 0; f < nf; f++) { c.f[f]->read(c.offset + rel, b.data(), k, raw); for (int i = 0; i < k; i++) { const int64_t r = rel + i, q = c.length - r; float g = 1; if (r < c.fadeIn) g = (float)r / c.fadeIn; if (q < c.fadeOut) g = std::min(g, (float)q / c.fadeOut); d[o + i] += b[i] * g * c.gain / nf; } }
        }
    }
};

/// How sharply each moment gets louder, in dB, looking at 20 bands. Quiet bleed counts for less.
static void novelty(const Beat &b, int t, int64_t start, int hop, int frames, std::vector<float> &out, double &power, float reach, const volatile bool *cancel, std::atomic<int64_t> &done) {
    constexpr int lg = 10, N = 1 << lg, B = 20; static const FFTSetup fft = vDSP_create_fftsetup(lg, kFFTRadix2); std::vector<float> win(N), x(N), re(N / 2), im(N / 2), mag(N / 2), buf, block(hop * 256 + N), lv((size_t)frames * B); std::vector<uint8_t> raw; vDSP_hann_window(win.data(), N, vDSP_HANN_NORM);
    int edge[B + 1]; for (int k = 0; k <= B; k++) edge[k] = std::max(k + 1, (int)std::lround(40 * std::pow(15000.0 / 40, (double)k / B) / b.rate * N)); for (int k = 1; k <= B; k++) edge[k] = std::min(N / 2, std::max(edge[k], edge[k - 1] + 1));
    std::vector<float> tot(frames); double sum = 0;
    for (int f0 = 0; f0 < frames; f0 += 256) {
        if (cancel && *cancel) return; const int m = std::min(256, frames - f0); b.read(t, start + (int64_t)f0 * hop - N / 2, block.data(), m * hop + N, buf, raw);
        for (int i = 0; i < m; i++) {
            vDSP_vmul(&block[i * hop], 1, win.data(), 1, x.data(), 1, N); DSPSplitComplex z{re.data(), im.data()}; vDSP_ctoz((const DSPComplex *)x.data(), 2, &z, 1, N / 2); vDSP_fft_zrip(fft, &z, 1, lg, FFT_FORWARD); im[0] = 0; vDSP_zvmags(&z, 1, mag.data(), 1, N / 2);
            float all = 0; for (int k = 0; k < B; k++) { float s = 0; for (int j = edge[k]; j < edge[k + 1]; j++) s += mag[j]; lv[(size_t)(f0 + i) * B + k] = s; all += s; } tot[f0 + i] = all; sum += all;
        }
        done += m;
    }
    power = 0; std::vector<float> srt(tot); const size_t p = (size_t)(srt.size() * 0.999); std::nth_element(srt.begin(), srt.begin() + p, srt.end()); const float loud = srt[p]; out.assign(frames, 0); if (loud < 1e-6f || sum <= 0) return; power = loud;
    const float floor = loud * 1e-5f / B; for (auto &v : lv) v = 10 * std::log10(v + floor);
    for (int f = 2; f < frames; f++) { float s = 0; for (int k = 0; k < B; k++) s += std::max(0.f, lv[(size_t)f * B + k] - lv[(size_t)(f - 2) * B + k]); const float level = 10 * std::log10(tot[f] / loud + 1e-9f); out[f] = s / B * clampf((level + reach) / (reach - 6), 0, 1); }
}

/// Moves a rough position to where the sound actually starts.
static int64_t refine(const Beat &b, int t, int64_t at, std::vector<float> &x, std::vector<float> &buf, std::vector<uint8_t> &raw) {
    const int pre = (int)(b.rate * .022), post = (int)(b.rate * .022), n = pre + post, h = std::max(2, (int)(b.rate * .0006)); x.resize(n); b.read(t, at - pre, x.data(), n, buf, raw);
    float prev = x[0]; for (int i = 0; i < n; i++) { const float v = x[i]; x[i] = std::fabs(v - prev * .9f); prev = v; }   // lean on the highs, where attacks live
    std::vector<float> e(n); float hold = 0; const float rel = std::exp(-1.f / h); for (int i = 0; i < n; i++) e[i] = hold = std::max(x[i], hold * rel);
    const int pk = (int)(std::max_element(e.begin() + pre / 2, e.end()) - e.begin()), lo = (int)(std::min_element(e.begin(), e.begin() + std::max(1, pk)) - e.begin()); const float thr = e[lo] + (e[pk] - e[lo]) * .12f; int i = lo; while (i < pk && e[i] < thr) i++; return at - pre + i;
}
} // namespace tp

using namespace tp;
extern "C" {
void *tp_beat_open(const TPClip *c, const int *counts, int tracks, double rate) {
    auto *b = new Beat; b->rate = rate; auto &files = E().files;
    for (int t = 0; t < tracks; t++) { ClipList l; for (int i = 0; i < counts[t]; i++, c++) { ClipRef r{{}, c->start, c->offset, c->length, c->fadeIn, c->fadeOut, c->gain}; for (int k = 0; k < 2; k++) if (c->file[k] >= 0 && c->file[k] < (int)files.size()) r.f[k] = files[c->file[k]]; if (r.f[0]) l.push_back(std::move(r)); } b->tracks.push_back(std::move(l)); }
    b->power.assign(tracks, 0); return b;
}
void tp_beat_meter(void *h, int t, int64_t start, int64_t end, void *meter) { auto &b = *(Beat *)h; std::vector<float> x(65536), buf; std::vector<uint8_t> raw; for (int64_t a = start; a < end; a += 65536) { const int n = (int)std::min<int64_t>(65536, end - a); b.read(t, a, x.data(), n, buf, raw); tp_meter_add(meter, x.data(), nullptr, n); } }
void tp_beat_close(void *b) { delete (Beat *)b; }

int tp_beat_hits(void *h, int64_t start, int64_t end, float sensitivity, TPHit *out, int max, volatile float *progress, volatile bool *cancel) {
    auto &b = *(Beat *)h; const int hop = std::max(64, (int)std::lround(b.rate / 48000 * 4) * 64), T = (int)b.tracks.size(), frames = (int)((end - start) / hop); if (frames < 8 || !T) return 0;
    std::vector<std::vector<float>> nov(T); std::atomic<int> next{0}; std::atomic<int64_t> done{0}; std::vector<std::thread> th; const int64_t all = (int64_t)frames * T;
    for (int k = 0; k < std::min(T, std::max(2, (int)std::thread::hardware_concurrency() - 2)); k++) th.emplace_back([&] { for (int t; (t = next++) < T;) novelty(b, t, start, hop, frames, nov[t], b.power[t], 20 + 22 * clampf(sensitivity, 0, 1), cancel, done); });
    while (done < all && !(cancel && *cancel)) { if (progress) *progress = (float)done / all * .95f; usleep(20000); } for (auto &x : th) x.join(); if (cancel && *cancel) return 0;
    std::vector<float> v(frames, 0); std::vector<int> who(frames, 0); for (int t = 0; t < T; t++) for (int f = 0; f < frames; f++) if (nov[t][f] > v[f]) { v[f] = nov[t][f]; who[f] = t; }
    const float thr = 13 * std::pow(.12f, clampf(sensitivity, 0, 1)); const int w = std::max(2, (int)(.028 * b.rate / hop)), wide = (int)(.35 * b.rate / hop); int n = 0; int64_t last = INT64_MIN / 2; const int64_t gap = (int64_t)(b.rate * .042); std::vector<float> x, buf, med; std::vector<uint8_t> raw;
    for (int f = 1; f < frames - 1 && n < max; f++) {
        if (v[f] < thr) continue; bool top = true; for (int k = std::max(0, f - w); k <= std::min(frames - 1, f + w) && top; k++) top = v[k] < v[f] || (v[k] == v[f] && k >= f); if (!top) continue;
        const int a = std::max(0, f - wide), z = std::min(frames, f + wide); med.assign(v.begin() + a, v.begin() + z); std::nth_element(med.begin(), med.begin() + med.size() / 2, med.end()); if (v[f] < med[med.size() / 2] * 2.2f) continue;
        const int64_t at = refine(b, who[f], start + (int64_t)f * hop, x, buf, raw); if (at < start || at >= end) continue;
        if (at - last < gap) { if (n && v[f] > out[n - 1].strength) out[n - 1].strength = v[f]; continue; } out[n++] = {at, v[f]}; last = at;   // a flam moves as one hit
    }
    if (progress) *progress = 1; return n;
}

int tp_beat_grid(const TPHit *hit, int n, int64_t start, int64_t end, double rate, double bpm, int mode, int64_t *beats, int max, double *bpmOut, float *spread) {
    if (n < 4 || end <= start) return 0; const double fs = 200, sec = (end - start) / rate; const int len = (int)(sec * fs) + 1; std::vector<float> env(len, 0.f); std::vector<double> t(n), s(n); std::vector<float> ss(n); for (int i = 0; i < n; i++) ss[i] = hit[i].strength; std::nth_element(ss.begin(), ss.begin() + n / 2, ss.end()); const float mid = std::max(.01f, ss[n / 2]);
    for (int i = 0; i < n; i++) { t[i] = (hit[i].at - start) / rate; s[i] = std::min(2.f, hit[i].strength / mid); const double c = t[i] * fs; for (int k = std::max(0, (int)c - 5); k < std::min(len, (int)c + 7); k++) env[k] += (float)(s[i] * std::exp(-.5 * (k - c) * (k - c) / 5.0)); }
    // Tempo: how well the hits line up with themselves one, two and four beats later
    auto ac = [&](double lag) { const int l = (int)std::lround(lag * fs); if (l < 1 || l >= len - 1) return 0.0; float r = 0; vDSP_dotpr(env.data(), 1, env.data() + l, 1, &r, len - l); return (double)r / (len - l); };
    if (mode == TP_BEAT_CLICK && bpm <= 0) { std::vector<double> g; for (int i = 1; i < n; i++) g.push_back(t[i] - t[i - 1]); std::nth_element(g.begin(), g.begin() + g.size() / 2, g.end()); const double q = 60 / g[g.size() / 2]; if (q > 45 && q < 250) bpm = q; }   // a click says what the beat is
    const double lo = bpm > 0 ? bpm * .96 : 62, hi = bpm > 0 ? bpm * 1.04 : 190; double T = 60 / std::max(lo, 1.0), best = -1; for (double q = lo; q <= hi; q += q * .003) { const double p = 60 / q, o = std::log2(q / 108); const double v = (ac(p) + ac(p * 2) + ac(p * 4) + .5 * ac(p / 2) + .4 * ac(p * 3)) * (bpm > 0 ? 1 : std::exp(-.5 * o * o / .5)); if (v > best) { best = v; T = p; } }
    // Fine tempo and phase, using eighth notes over the whole range
    auto tone = [&](double p, double *ph) { double c = 0, d = 0; for (int i = 0; i < n; i++) { const double a = 2 * kPi * t[i] / p; c += s[i] * std::cos(a); d += s[i] * std::sin(a); } if (ph) *ph = std::atan2(d, c) / (2 * kPi) * p; return c * c + d * d; };
    auto fold = [&](double p, double from) { int k = 0; double b = -1; for (int j = 0; j < 2; j++) { double v = 0; for (double x = from + j * p / 2; x < sec; x += p) if (x >= 0) v += env[std::min(len - 1, (int)(x * fs))]; if (v > b * (j ? 1.08 : 1)) { b = v; k = j; } } return from + k * p / 2; };
    std::vector<double> bt; std::vector<double> dev; const double res = T * T / 8 / std::max(sec, 4.0);
    if (mode == TP_BEAT_STEADY) {
        double p = T, b = -1; for (double q = T * .985; q <= T * 1.015; q += res / 2) { const double v = tone(q / 2, nullptr); if (v > b) { b = v; p = q; } } double ph; tone(p / 2, &ph); double a = fold(p, std::fmod(ph + p, p / 2));
        for (int pass = 0; pass < 6; pass++) { double sw = 0, sk = 0, st = 0, skk = 0, skt = 0; const double lim = pass < 2 ? .12 : .07; dev.clear(); for (int i = 0; i < n; i++) { const double k = std::round((t[i] - a) / p * 4) / 4, e = t[i] - a - k * p; if (std::fabs(e) > p * lim) continue; dev.push_back(std::fabs(e)); const double w = s[i] * (k == std::floor(k) ? 2 : k * 2 == std::floor(k * 2) ? 1.2 : .5); sw += w; sk += w * k; st += w * t[i]; skk += w * k * k; skt += w * k * t[i]; } const double det = sw * skk - sk * sk; if (det <= 1e-9 || dev.size() < 4) break; p = (sw * skt - sk * st) / det; a = (st - p * sk) / sw; }
        for (double x = a - std::ceil(a / p + 1) * p; x < sec + p * 1.01; x += p) bt.push_back(x); T = p;
    } else {
        // Beat by beat: the path through the strongest hits that keeps its spacing near T
        std::vector<float> score(len); std::vector<int> from(len, -1); const int a = (int)(T * fs * .7), z = (int)(T * fs * 1.4); for (int i = 0; i < len; i++) { float b = 0; int w = -1; for (int l = a; l <= z && l <= i; l++) { const float g = (float)std::log(l / (T * fs)), v = score[i - l] - 260 * g * g * .1f; if (w < 0 || v > b) { b = v; w = i - l; } } score[i] = env[i] + (w >= 0 ? b : 0); from[i] = w; }
        int e = len - 1; for (int i = std::max(0, len - (int)(T * fs * 1.2)); i < len; i++) if (score[i] > score[e]) e = i; for (int i = e; i >= 0; i = from[i]) bt.push_back(i / fs); std::reverse(bt.begin(), bt.end()); if (bt.size() < 3) return 0;
        std::vector<bool> real(bt.size(), false); for (size_t k = 0; k < bt.size(); k++) { double w = 0, at = bt[k]; auto i = std::lower_bound(t.begin(), t.end(), bt[k] - T * .1) - t.begin(); for (; i < n && t[i] <= bt[k] + T * .1; i++) { const double g = s[i] * std::exp(-8 * std::fabs(t[i] - bt[k]) / T); if (g > w) { w = g; at = t[i]; } } if (w > 0) { bt[k] = at; real[k] = true; } }
        if (mode == TP_BEAT_CLICK) { for (size_t k = 0; k < bt.size(); k++) if (!real[k]) { size_t l = k, r = k; while (l > 0 && !real[l]) l--; while (r + 1 < bt.size() && !real[r]) r++; if (real[l] && real[r]) bt[k] = bt[l] + (bt[r] - bt[l]) * (double)(k - l) / (double)(r - l); } }
        else for (int pass = 0; pass < 2; pass++) {   // a smooth tempo through all the hits: keeps the drift, drops the wobble
            std::vector<double> pos, val, wt; for (size_t k = 0; k + 1 < bt.size(); k++) { const double g = bt[k + 1] - bt[k]; for (auto i = std::lower_bound(t.begin(), t.end(), bt[k] - g * .1) - t.begin(); i < n && t[i] < bt[k + 1] - g * .1; i++) { const double u = (t[i] - bt[k]) / g, q = std::round(u * 2) / 2; if (std::fabs(u - q) < .1) { pos.push_back(k + q); val.push_back(t[i]); wt.push_back(s[i] * (q == 0 ? 1.6 : 1)); } } }
            std::vector<double> nb(bt); for (size_t k = 0; k < bt.size(); k++) { double A = bt[k], S = T; for (int it = 0; it < 3; it++) { double sw = 0, sx = 0, sy = 0, sxx = 0, sxy = 0; for (auto i = std::lower_bound(pos.begin(), pos.end(), (double)k - 8) - pos.begin(); i < (long)pos.size() && pos[i] <= k + 8.0; i++) { const double x = pos[i] - (double)k, u = x / 8.5, e = (val[i] - A - S * x) / (T * .08), r = it ? std::max(0.0, 1 - e * e) : 1, w = wt[i] * (1 - u * u) * (1 - u * u) * r * r; sw += w; sx += w * x; sy += w * val[i]; sxx += w * x * x; sxy += w * x * val[i]; } const double d = sw * sxx - sx * sx; if (d < 1e-9) break; S = (sw * sxy - sx * sy) / d; A = (sy - S * sx) / sw; } nb[k] = A; } bt = nb;
        }
        T = (bt.back() - bt.front()) / (bt.size() - 1); while (bt.front() > 0) bt.insert(bt.begin(), bt.front() - (bt[1] - bt[0])); while (bt.back() < sec) bt.push_back(bt.back() + (bt.back() - bt[bt.size() - 2]));
        size_t k = 0; for (int i = 0; i < n; i++) { while (k + 2 < bt.size() && bt[k + 1] <= t[i]) k++; const double g = bt[k + 1] - bt[k], u = (t[i] - bt[k]) / g * 4, e = std::fabs(u - std::round(u)) / 4; if (e < .1) dev.push_back(e * g); }
    }
    if (bpmOut) *bpmOut = 60 / T; if (spread) { *spread = 1; if (!dev.empty()) { std::nth_element(dev.begin(), dev.begin() + dev.size() / 2, dev.end()); *spread = (float)(dev[dev.size() / 2] * 1000); } }
    int m = 0; for (double x : bt) if (m < max) beats[m++] = start + (int64_t)std::llround(x * rate); return m;
}

int tp_beat_map(const TPHit *hit, int n, int64_t start, int64_t end, double rate, double hint, int64_t *beats, int max) {
    if (n < 8 || end <= start) return 0; const double fs = 200, sec = (end - start) / rate; const int len = (int)(sec * fs) + 1; std::vector<float> env(len, 0.f), ss(n); std::vector<double> t(n), s(n); for (int i = 0; i < n; i++) ss[i] = hit[i].strength; std::nth_element(ss.begin(), ss.begin() + n / 2, ss.end()); const float mid = std::max(.01f, ss[n / 2]);
    for (int i = 0; i < n; i++) { t[i] = (hit[i].at - start) / rate; s[i] = std::min(2.f, hit[i].strength / mid); const double c = t[i] * fs; for (int k = std::max(0, (int)c - 6); k < std::min(len, (int)c + 8); k++) env[k] += (float)(s[i] * std::exp(-.5 * (k - c) * (k - c) / 6.0)); }
    // How well each tempo explains the few seconds around each moment, then the likeliest path through them
    const double lo = 56, step = .0125; const int Q = (int)(std::log(210 / lo) / step), hop = (int)fs / 2, half = (int)fs * 4, W = len / hop + 1; std::vector<float> sc((size_t)W * Q, 0), w(2 * half), x(2 * half); vDSP_hann_window(w.data(), 2 * half, vDSP_HANN_DENORM); std::vector<double> prior(Q);
    for (int q = 0; q < Q; q++) { const double o = std::log2(lo * std::exp(q * step) / (hint > 0 ? hint : 96)); prior[q] = std::exp(-.5 * o * o / (hint > 0 ? .06 : .6)); }
    for (int f = 0; f < W; f++) {
        const int c = f * hop; for (int i = 0; i < 2 * half; i++) { const int k = c - half + i; x[i] = k >= 0 && k < len ? env[k] * w[i] : 0; } float e0 = 0; vDSP_svesq(x.data(), 1, &e0, 2 * half); if (e0 < 1e-3f) continue;
        std::vector<float> r(half + 2, 0); for (int l = 1; l < half; l++) vDSP_dotpr(x.data(), 1, x.data() + l, 1, &r[l], 2 * half - l); auto R = [&](double l) { const int i = (int)l; return i + 1 < half ? r[i] + (r[i + 1] - r[i]) * (l - i) : 0; };
        for (int q = 0; q < Q; q++) { const double p = 60 / (lo * std::exp(q * step)) * fs; sc[(size_t)f * Q + q] = (float)((2 * std::min(R(p), R(2 * p)) + .6 * R(3 * p) + .8 * R(4 * p) + .5 * R(p / 2)) / e0 * prior[q]); }
    }
    const float slow = .15f; std::vector<float> best(sc.begin(), sc.begin() + Q), nb(Q); std::vector<int16_t> from((size_t)W * Q, 0); for (int f = 1; f < W; f++) { int top = (int)(std::max_element(best.begin(), best.end()) - best.begin()); for (int q = 0; q < Q; q++) { const double o = std::fabs(q - top) * step; float v = best[top] - (std::fabs(o - .693) < .09 ? 9.f : std::fabs(o - .405) < .05 ? 5.f : 2.2f);   /* a leap to double, half or a triplet of the tempo is rarely real */ int b = top; for (int d = -6; d <= 6; d++) if (q + d >= 0 && q + d < Q) { const float u = best[q + d] - slow * std::abs(d); if (u > v) { v = u; b = q + d; } } nb[q] = v + sc[(size_t)f * Q + q]; from[(size_t)f * Q + q] = (int16_t)b; } best.swap(nb); }
    std::vector<double> T(W); for (int f = W - 1, q = (int)(std::max_element(best.begin(), best.end()) - best.begin()); f >= 0; f--) { T[f] = 60 / (lo * std::exp(q * step)); q = from[(size_t)f * Q + q]; }
    auto at = [&](double x) { const double u = clampf((float)(x / hop), 0, (float)(W - 1)); const int i = std::min(W - 1, (int)u), j = std::min(W - 1, i + 1); return std::fabs(std::log(T[j] / T[i])) > .06 ? T[u - i < .5 ? i : j] : T[i] + (T[j] - T[i]) * (u - i); };
    // Beat by beat, keeping close to that tempo
    const float stiff = 160; std::vector<float> score(len); std::vector<int> prev(len, -1); for (int i = 0; i < len; i++) { const double p = at(i) * fs; float b = 0; int v = -1; for (int l = (int)(p * .72); l <= (int)(p * 1.38) && l <= i; l++) { const float g = (float)std::log(l / p), u = score[i - l] - stiff * g * g; if (v < 0 || u > b) { b = u; v = i - l; } } score[i] = env[i] + (v >= 0 ? b : 0); prev[i] = v; }
    int e = len - 1; for (int i = std::max(0, len - (int)(at(len) * fs * 1.2)); i < len; i++) if (score[i] > score[e]) e = i; std::vector<double> bt; for (int i = e; i >= 0; i = prev[i]) bt.push_back(i / fs); std::reverse(bt.begin(), bt.end()); if (bt.size() < 4) return 0;
    // Settle each beat on a straight line through the hits around it, ignoring those that belong to another tempo
    for (int pass = 0; pass < 3; pass++) {
        std::vector<double> pos, val, wt; for (size_t k = 0; k + 1 < bt.size(); k++) { const double g = bt[k + 1] - bt[k]; for (auto i = std::lower_bound(t.begin(), t.end(), bt[k] - g * .12) - t.begin(); i < n && t[i] < bt[k + 1] - g * .12; i++) { const double u = (t[i] - bt[k]) / g, q = std::round(u * 2) / 2; if (std::fabs(u - q) < .12) { pos.push_back(k + q); val.push_back(t[i]); wt.push_back(s[i] * (q == 0 ? 1.6 : .8)); } } }
        std::vector<double> out(bt); const double R = pass ? 3.5 : 2.5; for (size_t k = 0; k < bt.size(); k++) { const size_t a = k ? k - 1 : 0, b = std::min(bt.size() - 1, k + 1); double A = bt[k], S = (bt[b] - bt[a]) / (double)(b - a); const double T0 = S; for (int it = 0; it < 4; it++) { double sw = 0, sx = 0, sy = 0, sxx = 0, sxy = 0; int m = 0; for (auto i = std::lower_bound(pos.begin(), pos.end(), (double)k - R) - pos.begin(); i < (long)pos.size() && pos[i] <= k + R; i++) { const double x = pos[i] - (double)k, u = x / (R + .5), e = (val[i] - A - S * x) / (T0 * .07), r = std::max(0.0, 1 - e * e); if (r <= 0) continue; const double w = wt[i] * (1 - u * u) * r * r; m++; sw += w; sx += w * x; sy += w * val[i]; sxx += w * x * x; sxy += w * x * val[i]; } const double d = sw * sxx - sx * sx; if (m < 3 || d < 1e-9) break; const double S1 = (sw * sxy - sx * sy) / d; if (std::fabs(S1 / T0 - 1) > .15) break; S = S1; A = (sy - S * sx) / sw; } out[k] = A; }
        for (size_t k = 1; k < out.size(); k++) if (out[k] <= out[k - 1] + .12) out[k] = out[k - 1] + (bt[k] - bt[k - 1]); bt = out;
    }
    while (bt.front() > 0) bt.insert(bt.begin(), bt.front() - (bt[1] - bt[0])); while (bt.back() < sec) bt.push_back(bt.back() + (bt.back() - bt[bt.size() - 2]));
    int m = 0; for (double x : bt) if (m < max) beats[m++] = start + (int64_t)std::llround(x * rate); return m;
}

/// The fewest steady stretches that explain the beats, changing only at bar lines.
int tp_tempo_fit(const TPHit *hit, int n, const int64_t *beats, int nb, int per, int first, double rate, int *index, int64_t *at, int max) {
    per = std::max(1, per); std::vector<int> bar; for (int i = std::max(0, first % per); i < nb; i += per) bar.push_back(i); const int B = (int)bar.size(); if (B < 2 || max < 2) return 0;
    std::vector<double> x(nb), w(nb); for (int i = 0, k = 0; i < nb; i++) { x[i] = beats[i] / rate; while (k < n && hit[k].at < beats[i] - rate * .06) k++; w[i] = k < n && hit[k].at < beats[i] + rate * .06 ? 1 : .05; }
    auto fit = [&](int a, int b, double &A, double &S) {   // robust line through beats a...b
        S = (x[b] - x[a]) / (b - a); A = x[a]; for (int it = 0; it < 6; it++) { const double lim = it < 2 ? .09 : it < 4 ? .05 : .03; double sw = 0, sk = 0, st = 0, skk = 0, skt = 0; for (int i = a; i <= b; i++) { const double k = i - a, e = (x[i] - A - S * k) / lim, r = std::max(.002, 1 - e * e), v = w[i] * r * r; sw += v; sk += v * k; st += v * x[i]; skk += v * k * k; skt += v * k * x[i]; } const double d = sw * skk - sk * sk; if (d < 1e-12) break; S = (sw * skt - sk * st) / d; A = (st - S * sk) / sw; }
        double c = 0; for (int i = a; i <= b; i++) { const double e = (x[i] - A - S * (i - a)) / .014; c += w[i] * std::min(3.0, e * e); } return c; };
    std::vector<double> best(B, 1e18); std::vector<int> from(B, 0); best[0] = 0; for (int j = 1; j < B; j++) for (int i = std::max(0, j - 400 / per); i < j; i++) { double A, S; const double c = best[i] + 7 + fit(bar[i], bar[j], A, S); if (c < best[j]) { best[j] = c; from[j] = i; } }
    std::vector<int> cut; for (int j = B - 1; j > 0; j = from[j]) cut.push_back(bar[j]); cut.push_back(bar[0]); std::reverse(cut.begin(), cut.end());
    for (size_t i = 1; i + 1 < cut.size(); i++) { double b = 1e18; int at = cut[i]; for (int c = std::max(cut[i - 1] + 2, cut[i] - per); c <= std::min(cut[i + 1] - 2, cut[i] + per); c++) { double A, S; const double v = fit(cut[i - 1], c, A, S) + fit(c, cut[i + 1], A, S) + (c == cut[i] ? 0 : .5); if (v < b) { b = v; at = c; } } cut[i] = at; }   // the exact beat, if it isn't a bar line
    const int C = (int)cut.size(); std::vector<double> t(C, 0), m(C, 0);
    std::vector<double> A(C), S(C); for (int i = 0; i + 1 < C; i++) fit(cut[i], cut[i + 1], A[i], S[i]);
    for (int i = 1; i + 1 < C; i++) {   // where the two tempos meet is the beat it really changed on
        const double gap = A[i] - (A[i - 1] + S[i - 1] * (cut[i] - cut[i - 1])), d = S[i - 1] - S[i]; if (std::fabs(gap) < .02 || std::fabs(d) < S[i] * .02) continue;
        const int c = cut[i] + (int)std::lround(gap / d); if (std::abs(c - cut[i]) > 2 * per || c <= cut[i - 1] + 1 || c >= cut[i + 1] - 1) continue; A[i] += S[i] * (c - cut[i]); cut[i] = c;
    }
    for (int i = 0; i + 1 < C; i++) { const double v = cut[i + 1] - cut[i]; t[i] += A[i] * v; m[i] += v; t[i + 1] += (A[i] + S[i] * v) * v; m[i + 1] += v; }
    int k = 0; for (int i = 0; i < C && k < max; i++) { index[k] = cut[i]; at[k++] = (int64_t)std::llround(t[i] / m[i] * rate); } return k;
}

int64_t tp_beat_pocket(const TPHit *hit, int n, const int64_t *beats, int nb, int per) {
    if (n < 4 || nb < 2) return 0; double c = 0, d = 0, len = (double)(beats[nb - 1] - beats[0]) / (nb - 1) / per; int64_t base = 0;
    for (int pass = 0; pass < 3; pass++) {   // circular average, then again without the hits that belong to another subdivision
        c = d = 0; for (int i = 0, k = 0; i < n; i++) { const int64_t at = hit[i].at - base; while (k + 2 < nb && beats[k + 1] <= at) k++; if (at < beats[0] || at > beats[nb - 1]) continue; const double u = (double)(at - beats[k]) / (beats[k + 1] - beats[k]) * per, e = u - std::round(u); if (pass && std::fabs(e) > .3) continue; const double w = std::sqrt(hit[i].strength); c += w * std::cos(2 * kPi * u); d += w * std::sin(2 * kPi * u); }
        base += (int64_t)std::llround(std::atan2(d, c) / (2 * kPi) * len);
    }
    return base;
}

int tp_beat_plan(void *h, const TPHit *hit, int n, const int64_t *beats, int nb, int64_t start, int64_t end, const TPQuantize *q, int64_t *target, TPSlice *out, int max) {
    auto &b = *(Beat *)h; const double r = b.rate; if (n < 1 || nb < 2 || max < 1) return 0; const int sub = std::max(1, q->perBeat); std::vector<double> want(n), step(n); std::vector<int64_t> cell(n), mv(n, 0); std::vector<bool> sure(n);
    for (int i = 0, k = 0; i < n; i++) {
        while (k + 2 < nb && beats[k + 1] <= hit[i].at) k++; const double g = (double)(beats[k + 1] - beats[k]), u = (hit[i].at - beats[k]) / g; double d = 1e9; int c = 0; for (int j = 0; j <= sub; j++) { double p = (double)j / sub; if (sub % 2 == 0 && j % 2) p += q->swing / 3 / sub; if (std::fabs(p - u) < d) { d = std::fabs(p - u); c = j; want[i] = beats[k] + p * g; } }
        step[i] = g / sub; cell[i] = (int64_t)k * sub + c; sure[i] = d * sub < .36; if (target) target[i] = sure[i] ? (int64_t)std::llround(want[i]) : -1;
    }
    for (int i = 1, last = 0; i < n; i++) if (sure[i]) { if (sure[last] && last != i && cell[i] == cell[last]) { const int drop = hit[i].strength > hit[last].strength ? last : i; sure[drop] = false; if (target) target[drop] = -1; if (drop == last) last = i; } else last = i; }
    const double leave = q->leaveMs * r / 1000; for (int i = 0; i < n; i++) if (sure[i]) { const double d = want[i] - hit[i].at; mv[i] = std::fabs(d) <= leave ? 0 : (int64_t)std::llround(d * clampf(q->strength, 0, 1)); }
    for (int i = 0; i < n; i++) if (!sure[i]) {   // fills, flams and ghost notes between grid lines travel with the hits around them
        int a = i - 1, z = i + 1; while (a >= 0 && !sure[a]) a--; while (z < n && !sure[z]) z++; if (a >= 0 && z < n) { const double u = (double)(hit[i].at - hit[a].at) / std::max<int64_t>(1, hit[z].at - hit[a].at); mv[i] = (int64_t)std::llround(mv[a] + (mv[z] - mv[a]) * u); } else mv[i] = a >= 0 ? mv[a] : z < n ? mv[z] : 0;
    }
    const int64_t ms = (int64_t)(r / 1000); int m = 0; out[m++] = {start, 0, 0}; int64_t cur = 0, pt = start - 30 * ms; std::vector<float> x, y, buf, err; std::vector<uint8_t> raw;
    for (int i = 0; i <= n && m < max; i++) {
        const int64_t at = i < n ? hit[i].at : end; int64_t to = i < n ? mv[i] : 0; if (i < n && std::llabs(to - cur) < ms) { mv[i] = cur; pt = at; continue; } if (to == cur) break;
        if (i < n && at + to < pt + cur + (at - pt) / 2) { mv[i] = cur; pt = at; continue; }   // never squash two hits together
        // Join in the quiet, best-matching spot between the two hits, clear of both attacks
        int64_t f = std::max<int64_t>(2 * ms, (int64_t)(q->fadeMs * r / 1000)); const int64_t limit = std::min(at + to, at + cur) - 2 * ms, floor = std::max(pt + cur, pt + to) + 25 * ms; if (limit - floor < f) f = std::max<int64_t>(ms * 3 / 2, std::min(f, limit - floor));
        const int64_t hi = std::max(out[m - 1].at + f, limit - f / 2), lo = std::min(hi, std::max(floor + f / 2, hi - 90 * ms)); int64_t J = hi; const int W = (int)(hi - lo + f);
        if (hi > lo) { err.assign(W + 1, 0); x.resize(W); y.resize(W); for (size_t t = 0; t < b.tracks.size(); t++) { if (b.power[t] <= 0) continue; b.read((int)t, lo - f / 2 - cur, x.data(), W, buf, raw); b.read((int)t, lo - f / 2 - to, y.data(), W, buf, raw); const float g = (float)(1 / b.power[t]); for (int k = 0; k < W; k++) { const float d = x[k] - y[k]; err[k + 1] += d * d * g; } } for (int k = 0; k < W; k++) err[k + 1] += err[k]; float bst = 1e30f; for (int64_t k = 0; k <= hi - lo; k += std::max<int64_t>(1, ms / 8)) { const float e = err[k + f] - err[k]; if (e <= bst) { bst = e; J = lo + k; } } }
        out[m++] = {J, to, f}; cur = to; pt = at;
    }
    return m;
}
}
