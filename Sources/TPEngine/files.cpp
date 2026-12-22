// WAV / RF64 reading, writing and waveform overviews.
#include "engine.h"
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

namespace tp {

AudioFile::~AudioFile() { if (fd >= 0) ::close(fd); }

static bool preadAll(int fd, void *b, size_t n, off_t at) { return ::pread(fd, b, n, at) == (ssize_t)n; }

FilePtr openWav(const std::string &path) {
    auto f = std::make_shared<AudioFile>(); f->path = path; f->fd = ::open(path.c_str(), O_RDONLY); if (f->fd < 0) return nullptr;
    char h[12]; if (!preadAll(f->fd, h, 12, 0) || std::memcmp(h + 8, "WAVE", 4)) return nullptr;
    struct stat st; fstat(f->fd, &st); off_t at = 12; int64_t data = -1, big = -1; int ch = 0, bits = 0;
    while (at + 8 <= st.st_size) {
        char id[4]; uint32_t sz; if (!preadAll(f->fd, id, 4, at) || !preadAll(f->fd, &sz, 4, at + 4)) break;
        if (!std::memcmp(id, "ds64", 4)) { uint64_t v; preadAll(f->fd, &v, 8, at + 16); big = (int64_t)v; }
        if (!std::memcmp(id, "fmt ", 4)) { uint16_t v[8]; if (!preadAll(f->fd, v, 16, at + 8)) return nullptr; uint32_t r; std::memcpy(&r, v + 2, 4); uint16_t tag = v[0]; if (tag == 0xFFFE) preadAll(f->fd, &tag, 2, at + 32); ch = v[1]; bits = v[7]; f->rate = r; f->isFloat = tag == 3; }
        if (!std::memcmp(id, "data", 4)) { f->dataAt = at + 8; data = sz == 0xFFFFFFFF && big >= 0 ? big : sz; const int64_t avail = st.st_size - f->dataAt; if (data > avail || data == 0) data = avail; break; }
        at += 8 + sz + (sz & 1);
    }
    if (data < 0 || ch != 1 || !(bits == 16 || bits == 24 || bits == 32)) return nullptr;
    f->bytes = bits / 8; f->frames = data / f->bytes; return f;
}

int AudioFile::read(int64_t at, float *dst, int n, std::vector<uint8_t> &tmp) const {
    int64_t have = std::clamp<int64_t>(frames.load() - at, 0, n); if (at < 0) have = 0;
    if ((int)tmp.size() < n * 4) tmp.resize(n * 4);
    ssize_t got = have ? ::pread(fd, tmp.data(), have * bytes, dataAt + at * bytes) : 0; const int k = got > 0 ? (int)(got / bytes) : 0; const uint8_t *p = tmp.data();
    if (bytes == 3) for (int i = 0; i < k; i++, p += 3) dst[i] = (float)((int32_t)((uint32_t)p[0] << 8 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 24)) * 4.656612873e-10f;
    else if (bytes == 2) for (int i = 0; i < k; i++) dst[i] = ((const int16_t *)p)[i] * 3.0517578125e-5f;
    else if (isFloat) std::memcpy(dst, p, (size_t)k * 4);
    else for (int i = 0; i < k; i++) dst[i] = ((const int32_t *)p)[i] * 4.656612873e-10f;
    std::fill(dst + k, dst + n, 0.f); return k;
}

// Overviews are stored as signed square roots in 8 bits, which keeps quiet detail visible.
static int8_t pack(float x) { const float r = std::sqrt(std::min(1.f, std::fabs(x))) * 127; return (int8_t)std::lround(x < 0 ? -r : r); }
static float unpack(int8_t v) { const float r = v / 127.f; return r * std::fabs(r); }

void AudioFile::addPeaks(const float *x, int n) {
    while (n > 0) {
        const int k = std::min(n, kBase - accN); float mn, mx; vDSP_minv(x, 1, &mn, k); vDSP_maxv(x, 1, &mx, k);
        if (accN == 0) { accMin = mn; accMax = mx; } else { accMin = std::min(accMin, mn); accMax = std::max(accMax, mx); }
        accN += k; x += k; n -= k; if (accN == kBase) finishPeaks();
    }
}
void AudioFile::finishPeaks() {
    if (!accN) return; std::lock_guard l(pm); accN = 0; peaks[0].push_back(pack(accMin)); peaks[0].push_back(pack(accMax));
    size_t idx = peaks[0].size() / 2 - 1;   // fold the new entry into the coarser levels
    for (int L = 1; L < kLevels; L++) {
        const int8_t a = peaks[L - 1][idx * 2], b = peaks[L - 1][idx * 2 + 1]; idx /= kStep;
        if (peaks[L].size() / 2 <= idx) { peaks[L].push_back(a); peaks[L].push_back(b); }
        else { peaks[L][idx * 2] = std::min(peaks[L][idx * 2], a); peaks[L][idx * 2 + 1] = std::max(peaks[L][idx * 2 + 1], b); }
    }
}
static std::string peakPath(const std::string &p) { return p + ".peaks"; }
void AudioFile::savePeaks() {
    std::lock_guard l(pm); FILE *o = fopen(peakPath(path).c_str(), "wb"); if (!o) return; const int64_t h[2] = {0x314B5054, frames.load()}; fwrite(h, 8, 2, o);
    for (auto &p : peaks) { const int64_t n = (int64_t)p.size(); fwrite(&n, 8, 1, o); fwrite(p.data(), 1, n, o); } fclose(o);
}
bool AudioFile::loadPeaks() {
    FILE *o = fopen(peakPath(path).c_str(), "rb"); if (!o) return false; int64_t h[2]; bool ok = fread(h, 8, 2, o) == 2 && h[0] == 0x314B5054 && h[1] == frames.load(); std::lock_guard l(pm);
    const int64_t limit = (frames.load() / kBase + 2) * 2;
    for (auto &p : peaks) { int64_t n; if (ok && fread(&n, 8, 1, o) == 1 && n >= 0 && n <= limit) { p.resize(n); ok = fread(p.data(), 1, n, o) == (size_t)n; } else ok = false; }
    fclose(o); if (!ok) for (auto &p : peaks) p.clear(); return ok;
}

// Scans files that have no overview yet.
static std::mutex sm; static std::condition_variable scv; static std::vector<std::weak_ptr<AudioFile>> sq;
static void scanner() {
    std::vector<float> b(1 << 16); std::vector<uint8_t> t;
    for (;;) {
        FilePtr f; { std::unique_lock l(sm); scv.wait(l, [] { return !sq.empty(); }); f = sq.front().lock(); sq.erase(sq.begin()); } if (!f) continue;
        for (int64_t at = 0; at < f->frames; at += (int64_t)b.size()) { const int k = f->read(at, b.data(), (int)b.size(), t); if (k <= 0) break; f->addPeaks(b.data(), k); }
        f->finishPeaks(); f->savePeaks(); f->peaksReady = true;
    }
}
static void needPeaks(const FilePtr &f) {
    static std::once_flag once; std::call_once(once, [] { std::thread(scanner).detach(); });
    if (f->loadPeaks()) { f->peaksReady = true; return; } { std::lock_guard l(sm); sq.push_back(f); } scv.notify_one();
}

// ---------------------------------------------------------------- writer
bool WavWriter::open(const std::string &path, double r, int bits, int ch) {
    fd = ::open(path.c_str(), O_RDWR | O_CREAT | O_TRUNC, 0644); if (fd < 0) return false; rate = r; channels = ch; isFloat = bits == 32; bytes = bits == 16 ? 2 : bits == 32 ? 4 : 3; frames = 0; failed = false; header(); return !failed;
}
void WavWriter::header() {
    uint8_t h[80] = {}; auto u32 = [&](int o, uint32_t v) { std::memcpy(h + o, &v, 4); }; auto u16 = [&](int o, uint16_t v) { std::memcpy(h + o, &v, 2); }; auto u64 = [&](int o, uint64_t v) { std::memcpy(h + o, &v, 8); };
    const uint64_t data = (uint64_t)frames * bytes * channels, riff = data + 72; const bool big = riff > 0xFFFFFFF0ull;   // switches to RF64 in place past 4 GB
    std::memcpy(h, big ? "RF64" : "RIFF", 4); u32(4, big ? 0xFFFFFFFF : (uint32_t)riff); std::memcpy(h + 8, "WAVE", 4); std::memcpy(h + 12, big ? "ds64" : "JUNK", 4); u32(16, 28); if (big) { u64(20, riff); u64(28, data); u64(36, frames); }
    std::memcpy(h + 48, "fmt ", 4); u32(52, 16); u16(56, isFloat ? 3 : 1); u16(58, channels); u32(60, (uint32_t)rate); u32(64, (uint32_t)(rate * bytes * channels)); u16(68, bytes * channels); u16(70, bytes * 8); std::memcpy(h + 72, "data", 4); u32(76, big ? 0xFFFFFFFF : (uint32_t)data);
    if (::pwrite(fd, h, 80, 0) != 80) failed = true;
}
void WavWriter::write(const float *x, int64_t n) {
    const int64_t total = n * channels; if ((int64_t)tmp.size() < total * 4) tmp.resize(total * 4); uint8_t *p = tmp.data();
    if (bytes == 4) std::memcpy(p, x, total * 4);
    else if (bytes == 3) for (int64_t i = 0; i < total; i++, p += 3) { const int32_t v = (int32_t)std::lround(clampf(x[i], -1, 0.9999999f) * 8388607.f); p[0] = v; p[1] = v >> 8; p[2] = v >> 16; }
    else for (int64_t i = 0; i < total; i++) ((int16_t *)p)[i] = (int16_t)std::lround(clampf(x[i], -1, 1) * 32767.f);
    const size_t sz = (size_t)total * bytes; if (::pwrite(fd, tmp.data(), sz, 80 + frames * bytes * channels) != (ssize_t)sz) { failed = true; return; } frames += n;
}
void WavWriter::close() { if (fd >= 0) { header(); ::close(fd); fd = -1; } }
} // namespace tp

using namespace tp;
extern "C" {
int tp_file_open(const char *path) {
    auto &e = E(); if (auto it = e.fileIndex.find(path); it != e.fileIndex.end()) return it->second;
    auto f = openWav(path); if (!f) return -1; needPeaks(f); e.files.push_back(f); return e.fileIndex[path] = (int)e.files.size() - 1;
}
static AudioFile *fileAt(int i) { auto &v = E().files; return i >= 0 && i < (int)v.size() ? v[i].get() : nullptr; }
int64_t tp_file_frames(int f) { auto *x = fileAt(f); return x ? x->frames.load() : 0; }
double tp_file_rate(int f) { auto *x = fileAt(f); return x ? x->rate : 0; }
bool tp_file_peaks_ready(int f) { auto *x = fileAt(f); return x && x->peaksReady; }
void tp_file_peaks(int file, double start, double fpp, float *mn, float *mx, int n) {
    std::fill(mn, mn + n, 0.f); std::fill(mx, mx + n, 0.f); auto *f = fileAt(file); if (!f || n <= 0) return;
    if (fpp < AudioFile::kBase && fpp * n < 4e6) {   // zoomed in: read the audio itself
        static std::vector<float> b; static std::vector<uint8_t> t; const int64_t a = (int64_t)std::floor(start); const int m = (int)std::ceil(fpp * n) + 2; if ((int)b.size() < m) b.resize(m);
        const int skip = a < 0 ? (int)std::min<int64_t>(-a, m) : 0; std::fill(b.begin(), b.begin() + skip, 0.f); f->read(a + skip, b.data() + skip, m - skip, t);
        for (int i = 0; i < n; i++) { int s = (int)(start - a + i * fpp), e = std::max(s + 1, (int)(start - a + (i + 1) * fpp)); if (fpp < 2) e = s + 2; e = std::min(e, m); s = std::min(s, e - 1); float lo = b[s], hi = b[s]; for (int j = s; j < e; j++) { lo = std::min(lo, b[j]); hi = std::max(hi, b[j]); } mn[i] = lo; mx[i] = hi; }
        return;
    }
    std::lock_guard l(f->pm); int L = 0; double unit = AudioFile::kBase; while (L < AudioFile::kLevels - 1 && fpp >= unit * AudioFile::kStep) { L++; unit *= AudioFile::kStep; }
    const auto &p = f->peaks[L]; const int64_t cnt = (int64_t)p.size() / 2;
    for (int i = 0; i < n; i++) { int64_t s = (int64_t)std::floor((start + i * fpp) / unit), e = std::max(s + 1, (int64_t)std::floor((start + (i + 1) * fpp) / unit)); s = std::max<int64_t>(s, 0); e = std::min(e, cnt); if (s >= e) continue; int8_t lo = 127, hi = -128; for (int64_t j = s; j < e; j++) { lo = std::min(lo, p[j * 2]); hi = std::max(hi, p[j * 2 + 1]); } mn[i] = unpack(lo); mx[i] = unpack(hi); }
}
int tp_wav_write(const char *path, const float *const *ch, int channels, int64_t frames, double rate, int bits) {
    WavWriter w; if (!w.open(path, rate, bits, channels)) return -1; std::vector<float> b;
    for (int64_t at = 0; at < frames; at += 65536) { const int n = (int)std::min<int64_t>(65536, frames - at); b.resize(n * channels); for (int c = 0; c < channels; c++) for (int i = 0; i < n; i++) b[i * channels + c] = ch[c][at + i]; w.write(b.data(), n); }
    w.close(); return w.failed ? -1 : 0;
}
int tp_file_lookup(const char *path) { auto &m = E().fileIndex; auto it = m.find(path); return it == m.end() ? -1 : it->second; }
void *tp_writer_open(const char *path, double rate, int bits) { auto *w = new WavWriter; if (w->open(path, rate, bits, 1)) return w; delete w; return nullptr; }
void tp_writer_write(void *w, const float *x, int n) { if (w && n > 0) ((WavWriter *)w)->write(x, n); }
void tp_writer_close(void *w) { delete (WavWriter *)w; }
}
