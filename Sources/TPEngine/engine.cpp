// Mixer graph, transport, playback streaming and recording.
#include "engine.h"
#include <chrono>
#include <dispatch/dispatch.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/semaphore.h>
#include <mach/thread_policy.h>
#include <os/workgroup.h>
#include <pthread.h>
#include <unistd.h>
#if defined(__x86_64__)
#include <immintrin.h>
#endif

namespace tp {
Engine &E() { static Engine *e = new Engine; return *e; }

void flushDenormals() {
#if defined(__aarch64__)
    uint64_t v; asm volatile("mrs %0, fpcr" : "=r"(v)); asm volatile("msr fpcr, %0" : : "r"(v | (1ull << 24)));
#elif defined(__x86_64__)
    _mm_setcsr(_mm_getcsr() | 0x8040);
#endif
}
static void setMax(std::atomic<float> &a, float v) { if (v > a.load(std::memory_order_relaxed)) a.store(v, std::memory_order_relaxed); }

void Engine::init() {
    if (!readers.empty()) return;
    semaphore_t s; semaphore_create(mach_task_self(), &s, SYNC_POLICY_FIFO, 0); sema = s;
    live = new Graph{}; for (int i = 0; i < kReaders; i++) readers.emplace_back([this, i] { readerLoop(i); });
}
void Engine::waitAudio() { const uint64_t e = epoch.load(); if (e & 1) while (epoch.load() == e) usleep(30); }

// ---------------------------------------------------------------- routing
int Engine::resolveOutput(const Strip *s, bool *hw) const {
    *hw = false; int o = s->output;
    if (s->kind == TP_DCA) return -1;
    if (o <= TP_OUT_HW) { *hw = true; return TP_OUT_HW - o; }
    if (o == TP_OUT_NONE) return -1;
    if (o >= 0) return strips[o] && o != s->id ? o : -1;
    if (s->kind == TP_MASTER) { *hw = true; return 0; }
    for (int p = s->parent, n = 0; p >= 0 && strips[p] && n < TP_MAX_STRIPS; p = strips[p]->parent, n++) if (strips[p]->kind == TP_GROUP) return p;
    for (auto *m : strips) if (m && m->kind == TP_MASTER) return m->id;
    return -1;
}
bool Engine::reaches(int from, int to) const {   // following audio and key connections downstream
    std::vector<int> st{from}; std::vector<bool> seen(TP_MAX_STRIPS);
    while (!st.empty()) {
        const int i = st.back(); st.pop_back(); if (i == to) return true; if (i < 0 || seen[i] || !strips[i]) continue; seen[i] = true; const Strip *s = strips[i];
        bool hw; const int o = resolveOutput(s, &hw); if (!hw && o >= 0) st.push_back(o);
        for (auto &x : s->send) if (const int d = x.dest; d >= 0) st.push_back(d);
        for (auto *d : strips) if (d) for (int k = 0; k < TP_MAX_INSERTS; k++) if (d->ins[k] && d->sc[k] == i) st.push_back(d->id);
    }
    return false;
}

void Engine::updateGains() {
    bool any = false; for (auto *s : strips) if (s && s->solo) any = true;
    std::vector<bool> ok(TP_MAX_STRIPS, !any);
    for (auto *s : strips) if (s) {
        // DCA folders scale their members; a group folder in between already carries the change.
        bool m = false; bool hw; const int out = resolveOutput(s, &hw); int n = 0;
        for (int p = s->parent; p >= 0 && strips[p] && n < TP_MAX_STRIPS; p = strips[p]->parent, n++) {
            Strip *f = strips[p]; if (f->kind == TP_GROUP) { if (f->id == out) break; continue; }
            if (f->kind == TP_DCA) { m |= f->mute; }
        }
        s->dcaMute = m; s->soloed = s->solo;
        if (!any) continue;
        if (s->kind == TP_MASTER || s->kind == TP_AUX) ok[s->id] = true;                         // returns are solo-safe
        if (s->solo) { ok[s->id] = true; int c = s->id; for (int k = 0; k < TP_MAX_STRIPS; k++) { bool h; const int d = resolveOutput(strips[c], &h); if (h || d < 0) break; ok[d] = true; c = d; } }
        n = 0; for (int p = s->parent; p >= 0 && strips[p] && n < TP_MAX_STRIPS; p = strips[p]->parent, n++) { if (strips[p]->solo) ok[s->id] = true; if (s->solo) ok[p] = true; }
        if (!hw && out >= 0 && strips[out]->solo && strips[out]->kind != TP_MASTER) ok[s->id] = true;
    }
    if (any) for (auto *s : strips) if (s && s->kind == TP_TRACK && !ok[s->id]) {                 // feeding a soloed group through other groups
        int c = s->id; for (int k = 0; k < TP_MAX_STRIPS; k++) { bool h; const int d = resolveOutput(strips[c], &h); if (h || d < 0 || strips[d]->kind == TP_MASTER) break; if (strips[d]->solo) { ok[s->id] = true; int q = s->id; while (q != d) { ok[q] = true; q = resolveOutput(strips[q], &h); } break; } c = d; }
    }
    for (auto *s : strips) if (s) s->audible = ok[s->id];
}

void Engine::rebuild() {
    dirty = false; updateGains();
    auto g = std::make_unique<Graph>(); std::vector<std::vector<std::pair<int, int>>> in(TP_MAX_STRIPS); std::vector<int> hwOut(TP_MAX_STRIPS, -1);   // (src, slot)
    for (auto *s : strips) if (s && s->kind != TP_DCA) {
        bool hw; const int o = resolveOutput(s, &hw); if (hw) hwOut[s->id] = o; else if (o >= 0 && strips[o]->kind != TP_DCA && strips[o]->kind != TP_TRACK) in[o].push_back({s->id, -1});
        for (int k = 0; k < TP_MAX_SENDS; k++) if (const int d = s->send[k].dest; d >= 0 && d != s->id && strips[d] && strips[d]->kind != TP_DCA && strips[d]->kind != TP_TRACK) in[d].push_back({s->id, k});
    }
    std::vector<int> state(TP_MAX_STRIPS), order; std::map<uint64_t, std::shared_ptr<EdgeState>> kept;
    std::function<void(int)> visit = [&](int i) {   // depth first; an edge that would close a loop is dropped
        state[i] = 1; auto &v = in[i];
        for (size_t k = 0; k < v.size();) { const int s = v[k].first; if (state[s] == 1) { v.erase(v.begin() + k); continue; } if (!state[s]) visit(s); k++; }
        for (int k = 0; k < TP_MAX_INSERTS; k++) if (const int s = strips[i]->sc[k]; strips[i]->ins[k] && s >= 0 && strips[s] && strips[s]->kind != TP_DCA && !state[s]) visit(s);
        state[i] = 2; order.push_back(i);
    };
    for (auto *s : strips) if (s && s->kind != TP_DCA && !state[s->id]) visit(s->id);
    std::vector<int> pos(TP_MAX_STRIPS, -1);
    for (int id : order) {
        Node n; n.s = strips[id]; n.hw = hwOut[id]; int lat = 0; const int me = (int)g->nodes.size();
        for (auto &[s, k] : in[id]) lat = std::max(lat, strips[s]->outLatency.load());
        for (auto &[s, k] : in[id]) {
            const int d = lat - strips[s]->outLatency; const uint64_t key = (uint64_t)id << 32 | (uint64_t)s << 8 | (uint64_t)(k + 1);
            std::shared_ptr<EdgeState> st; if (auto it = edges.find(key); it != edges.end()) st = it->second;
            if (!st || st->delay != d) { auto x = std::make_shared<EdgeState>(); if (st) x->g = st->g; x->delay = d; if (d) for (auto &q : x->d) q.prepare(d + 8); st = x; }
            kept[key] = st; n.in.push_back({strips[s], k, st}); n.deps.push_back(pos[s]);
        }
        { bool h; const int to = resolveOutput(n.s, &h); int c = 0; for (int p = n.s->parent; p >= 0 && strips[p] && c < TP_MAX_STRIPS; p = strips[p]->parent, c++) { if (strips[p]->kind == TP_GROUP && p == to) break; if (strips[p]->kind == TP_DCA) n.dcas.push_back(strips[p]); } }
        strips[id]->inLatency = lat;
        for (int k = 0; k < TP_MAX_INSERTS; k++) if (Plugin *p = strips[id]->ins[k]) {
            Strip *sc = nullptr; if (const int s = strips[id]->sc[k]; s >= 0 && strips[s] && pos[s] >= 0 && p->def->sidechain) { sc = strips[s]; n.deps.push_back(pos[s]); }
            n.plugs.push_back({p, sc, k}); lat += p->latency(); g->hasPlugins = true;
        }
        strips[id]->outLatency = lat; pos[id] = me; g->nodes.push_back(std::move(n));
    }
    for (auto *s : strips) if (s && s->kind == TP_DCA) g->dcas.push_back(s);
    g->done.reset(new std::atomic<uint32_t>[g->nodes.size() + 1]); for (size_t i = 0; i <= g->nodes.size(); i++) g->done[i] = 0;
    edges.swap(kept); Graph *old = live.exchange(g.release()); waitAudio(); delete old;
}

// ---------------------------------------------------------------- disk readers
void Engine::fill(Strip *s, const TimeMap &m, int64_t from, int n) {
    std::shared_ptr<const ClipList> cl; { std::lock_guard l(s->stream.m); cl = s->stream.clips; }
    static thread_local std::vector<float> buf, tmp[2]; static thread_local std::vector<uint8_t> raw; buf.resize(kChunk); for (auto &t : tmp) t.resize(kChunk);
    const int nch = s->stream.ring[1].empty() ? 1 : 2; for (int c = 0; c < nch; c++) std::fill(tmp[c].begin(), tmp[c].begin() + n, 0.f);
    for (int done = 0; done < n;) {
        const int64_t t = m.at(from + done); int len = n - done; if (m.loop && t < m.le) len = (int)std::min<int64_t>(len, m.le - t);
        if (cl) for (auto &c : *cl) {   // later clips cover earlier ones; fades crossfade against what is underneath
            const int64_t a = std::max(t, c.start), b = std::min(t + len, c.start + c.length); if (a >= b) continue; const int k = (int)(b - a); const int64_t rel = a - c.start;
            for (int ch = 0; ch < nch; ch++) {
                const AudioFile *f = c.f[ch] ? c.f[ch].get() : c.f[0].get(); if (!f) continue; f->read(c.offset + rel, buf.data(), k, raw); float *d = &tmp[ch][done + (int)(a - t)];
                for (int i = 0; i < k; i++) { const int64_t r = rel + i, e = c.length - r; float g = 1; if (r < c.fadeIn) g = (float)r / c.fadeIn; if (e < c.fadeOut) g = std::min(g, (float)e / c.fadeOut); d[i] = d[i] * (1 - g) + buf[i] * g * c.gain; }
            }
        }
        done += len;
    }
    for (int c = 0; c < nch; c++) for (int i = 0; i < n;) { const int at = (int)((from + i) & (kRing - 1)), k = std::min(n - i, kRing - at); std::memcpy(&s->stream.ring[c][at], &tmp[c][i], k * sizeof(float)); i += k; }
    s->stream.filled.store(from + n, std::memory_order_release);
}
void Engine::readerLoop(int idx) {
    pthread_setname_np("Thruput disk reader"); pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0); uint64_t mine = 0; TimeMap m; bool primed = true;
    for (;;) {
        { std::unique_lock l(rm); if (gen == mine && primed) rcv.wait_for(l, std::chrono::milliseconds(playing ? 8 : 200)); if (quit) return;
          if (gen != mine) { mine = gen; m = nextMap; primed = false; for (int i = idx; i < TP_MAX_STRIPS; i += kReaders) if (Strip *s = strips[i]) s->stream.filled = 0; } }
        if (!primed) {
            for (int i = idx; i < TP_MAX_STRIPS; i += kReaders) { std::unique_lock l(rm); Strip *s = strips[i]; if (s && s->stream.active) fill(s, m, 0, kChunk); if (gen != mine) break; }
            std::lock_guard l(rm); if (gen == mine) { primed = true; if (++readersDone == kReaders) seeking = false; } continue;
        }
        if (!playing) continue;
        for (bool more = true; more;) {   // least-full-first is unnecessary: every ring gets one chunk per pass
            more = false;
            for (int i = idx; i < TP_MAX_STRIPS; i += kReaders) {
                std::unique_lock l(readerGuard[idx]); Strip *s = strips[i]; if (gen != mine) { more = false; break; } if (!s || !s->stream.active) continue;
                const int64_t f = s->stream.filled; if (f - streamPos.load() < kRing - kChunk - 2 * TP_MAX_BLOCK) { fill(s, m, f, kChunk); more = true; }
            }
            if (gen != mine || quit) break;
        }
    }
}
void Engine::seek(int64_t frame, bool allowLoop) {
    seeking = true; waitAudio();
    { std::lock_guard l(rm); nextMap = {}; nextMap.start = std::max<int64_t>(0, frame); for (auto *s : strips) if (s && !s->stream.ring[0].empty()) s->stream.active = true; if (loopOn && allowLoop && (!rec.load() || rec.load()->quick) && loopE - loopS > 1024 && frame < loopE) { nextMap.loop = true; nextMap.ls = loopS; nextMap.le = loopE; } map = nextMap; streamPos = 0; playhead = nextMap.start; readersDone = 0; gen++; }
    rcv.notify_all();
}

// ---------------------------------------------------------------- audio
void Engine::processNode(const Graph &g, int idx, uint32_t st, const float *const *in, int nin, int n) {
    const Node &nd = g.nodes[idx];
    for (int d : nd.deps) while (g.done[d].load(std::memory_order_acquire) != st) {
#if defined(__aarch64__)
        asm volatile("yield");
#else
        _mm_pause();
#endif
    }
    Strip *s = nd.s; float *w[2] = {s->work[0].data(), s->work[1].data()}; int nch = 2;
    if (s->kind == TP_TRACK) {
        nch = s->stereo ? 2 : 1; const bool virt = mode == TP_MODE_VIRTUAL, off = offline;
        const bool liveIn = !virt && !off && (s->monitor || (s->arm && (!rolling || (blockRec && punched))));
        if (s->click) for (int c = 0; c < nch; c++) std::memcpy(w[c], clickBuf.data(), n * 4);
        else if (liveIn) for (int c = 0; c < nch; c++) { const int i = s->in[c]; if (i >= 0 && i < nin) std::memcpy(w[c], in[i], n * 4); else std::fill(w[c], w[c] + n, 0.f); }
        else if (rolling && s->stream.active && s->stream.filled.load(std::memory_order_acquire) >= blockPos + n) {
            for (int c = 0; c < nch; c++) { const auto &r = s->stream.ring[s->stream.ring[c].empty() ? 0 : c]; for (int i = 0; i < n;) { const int at = (int)((blockPos + i) & (kRing - 1)), k = std::min(n - i, kRing - at); std::memcpy(w[c] + i, &r[at], k * 4); i += k; } }
        } else { if (rolling && s->stream.active) underruns++; for (int c = 0; c < nch; c++) std::fill(w[c], w[c] + n, 0.f); }
        const float t1 = s->trim * (s->invert ? -1.f : 1.f); if (t1 != 1 || s->trimNow != 1) { const float d = (t1 - s->trimNow) / n; for (int c = 0; c < nch; c++) { float x = s->trimNow; for (int i = 0; i < n; i++) w[c][i] *= (x += d); } s->trimNow = t1; }
    } else {
        for (int c = 0; c < 2; c++) std::fill(w[c], w[c] + n, 0.f);
        for (auto &e : nd.in) {
            if (offline && e.src->click) { e.st->g = 0; continue; }   // the click is never part of an exported mix
            const Send *sd = e.slot >= 0 ? &e.src->send[e.slot] : nullptr; const bool aud = e.src->audible || (sd && s->soloed && s->kind != TP_MASTER);
            const float tg = !aud ? 0 : sd ? (sd->on ? e.src->eSend[e.slot] : 0) : 1; EdgeState &es = *e.st; const auto &src = sd && sd->pre ? e.src->pre : e.src->post;
            if (es.delay == 0 && tg == 0 && es.g == 0) continue; const float d = (tg - es.g) / n;
            for (int c = 0; c < 2; c++) { float x = es.g; const float *y = src[c].data(); if (es.delay) for (int i = 0; i < n; i++) { es.d[c].push(y[i]); w[c][i] += es.d[c].at(es.delay) * (x += d); } else if (d == 0) vDSP_vsma(y, 1, &x, w[c], 1, w[c], 1, n); else for (int i = 0; i < n; i++) w[c][i] += y[i] * (x += d); }
            es.g = tg;
        }
    }
    for (auto &p : nd.plugs) {
        if (nch == 1 && p.p->def->stereoOut) { std::memcpy(w[1], w[0], n * 4); nch = 2; }
        const float *key[2]; if (p.sc) { key[0] = p.sc->pre[0].data(); key[1] = p.sc->pre[1].data(); } p.p->run(w, nch, n, p.sc ? key : nullptr);
    }
    // pan and mute, then fader
    float g1 = s->eFader; bool muted = s->eMute; for (auto *d : nd.dcas) { g1 *= d->eFader; muted |= d->eMute; }
    const float pan = s->ePan, mt = muted ? 0.f : 1.f; float pl, pr;
    if (nch == 1) { const float a = (pan + 1) * .25f * (float)kPi; pl = std::cos(a) * 1.41421356f * .70794578f; pr = std::sin(a) * 1.41421356f * .70794578f; } else { pl = std::min(1.f, 1 - pan); pr = std::min(1.f, 1 + pan); }
    pl *= mt; pr *= mt; const float dl = (pl - s->panL) / n, dr = (pr - s->panR) / n, *r = nch == 1 ? w[0] : w[1]; float *a = s->pre[0].data(), *b = s->pre[1].data();
    { float x = s->panL, y = s->panR; if (dl == 0 && dr == 0) { vDSP_vsmul(w[0], 1, &x, a, 1, n); vDSP_vsmul(r, 1, &y, b, 1, n); } else for (int i = 0; i < n; i++) { a[i] = w[0][i] * (x += dl); b[i] = r[i] * (y += dr); } s->panL = pl; s->panR = pr; }
    const float dg = (g1 - s->gNow) / n;
    for (int c = 0; c < 2; c++) { float x = s->gNow; const float *q = s->pre[c].data(); float *o = s->post[c].data(); if (dg == 0) vDSP_vsmul(q, 1, &x, o, 1, n); else for (int i = 0; i < n; i++) o[i] = q[i] * (x += dg); float pk; vDSP_maxmgv(o, 1, &pk, n); setMax(s->peak[c], pk); }
    s->gNow = g1; g.done[idx].store(st, std::memory_order_release);
}

// `claim` packs block stamp (24 bits), node count (16) and next index (24), so a worker that wakes late can
// never act on a block that has already ended.
bool Engine::workOne() {
    const uint64_t c = claim.fetch_add(1, std::memory_order_acq_rel); const int i = (int)(c & 0xFFFFFF), n = (int)(c >> 24 & 0xFFFF); if (i >= n) return false;
    processNode(*job.g, i, (uint32_t)(c >> 40), job.in, job.nin, job.n); finished.fetch_add(1, std::memory_order_acq_rel); return true;
}
void Engine::startWorkers(void *wg) {
    stopWorkers(); workersQuit = false; const int count = std::clamp((int)std::thread::hardware_concurrency() / 2 - 1, 0, 5);
    for (int i = 0; i < count; i++) workers.emplace_back([this, wg] {
        pthread_setname_np("Thruput mixer"); flushDenormals(); mach_timebase_info_data_t tb; mach_timebase_info(&tb); const double ms = 1e6 * tb.denom / tb.numer;
        thread_time_constraint_policy_data_t p{(uint32_t)(2.9 * ms), (uint32_t)(1.0 * ms), (uint32_t)(2.9 * ms), 1}; thread_policy_set(mach_thread_self(), THREAD_TIME_CONSTRAINT_POLICY, (thread_policy_t)&p, THREAD_TIME_CONSTRAINT_POLICY_COUNT);
        os_workgroup_join_token_s tok; const bool j = wg && os_workgroup_join((os_workgroup_t)wg, &tok) == 0;
        while (!workersQuit) { semaphore_wait(sema); if (workersQuit) break; while (workOne()) {} } if (j) os_workgroup_leave((os_workgroup_t)wg, &tok);
    });
}
void Engine::stopWorkers() { workersQuit = true; for (size_t i = 0; i < workers.size(); i++) semaphore_signal(sema); for (auto &t : workers) t.join(); workers.clear(); }

static float faderDb(float p) {   // same law as Fader in Model.swift
    static const float x[] = {0, .04f, .14f, .32f, .52f, .76f, 1}, y[] = {-100, -60, -40, -20, -10, 0, 12}; if (p <= .004f) return -100;
    for (int i = 1; i < 7; i++) if (p <= x[i]) return y[i - 1] + (y[i] - y[i - 1]) * (p - x[i - 1]) / (x[i] - x[i - 1]); return 12;
}
void Engine::evaluate(Strip *s, const Node *nd, int n) {
    s->eFader = s->fader; s->ePan = s->pan; s->eMute = s->mute; s->muteLane = false; for (int k = 0; k < TP_MAX_SENDS; k++) s->eSend[k] = s->send[k].gain;
    const AutoSet *a = s->autos.load(std::memory_order_acquire); if (!a) return;
    // Aim for the end of the block, since levels ramp across it. Audio reaches a strip late by the plugins before it, so look back by as much.
    const int64_t late = rolling ? map.at(blockPos + n - s->outLatency) : playhead.load(), early = rolling ? map.at(blockPos + n - s->inLatency) : late;
    for (auto &l : a->lanes) {
        const float v = l.at(l.target == TP_AUTO_PARAM || l.target == TP_AUTO_BYPASS ? early : late);
        switch (l.target) {
        case TP_AUTO_FADER: s->eFader = dbToLin(faderDb(v)); break; case TP_AUTO_PAN: s->ePan = v * 2 - 1; break; case TP_AUTO_MUTE: s->eMute = v > .5f; s->muteLane = true; break;
        case TP_AUTO_SEND: s->eSend[l.slot] = dbToLin(faderDb(v)); break;
        default: if (nd) for (auto &p : nd->plugs) if (p.k == l.slot) { if (l.target == TP_AUTO_BYPASS) p.p->bypass = v > .5f; else if (l.param < (int)p.p->def->params.size()) p.p->par[l.param].store(l.scaled(v), std::memory_order_relaxed); }
        }
    }
}
/// This block's click: hits on the timeline while rolling, or the count-off before it starts.
void Engine::makeClick(int n) {
    std::fill_n(clickBuf.data(), n, 0.f); const ClickSet *k = clicks.load(std::memory_order_acquire); if (!k) return; const bool counting = playing && !seeking && countLeft > 0; if (!playing) for (auto &v : voice) v.kind = -1;
    if (rolling || counting) {
        const auto &h = counting ? k->count : k->beats; const int64_t t = counting ? countNext : map.at(blockPos); auto i = std::lower_bound(h.begin(), h.end(), t, [](const TPClickHit &a, int64_t x) { return a.at < x; });
        auto play = [&](int from, int to) { for (auto &v : voice) if (v.kind >= 0) { const auto &x = k->sound[v.kind]; const int m = std::min<int>(to - from, (int)x.size() - v.pos); for (int q = 0; q < m; q++) clickBuf[from + q] += x[v.pos + q]; v.pos += std::max(0, m); if (v.pos >= (int)x.size()) v.kind = -1; } };
        int at = 0; for (; i != h.end() && i->at < t + n; ++i) { const int o = (int)(i->at - t); play(at, o); at = o; voice[voiceAt] = {std::clamp(i->kind, 0, 2), 0}; voiceAt = (voiceAt + 1) & 3; } play(at, n);
        if (counting) { countNext += n; countLeft -= n; }
    }
}
void Engine::process(const float *const *in, int nin, float *const *out, int nout, int n) {
    const float *ip[TP_MAX_IO]; float *op[TP_MAX_IO]; nin = std::min(nin, TP_MAX_IO); nout = std::min(nout, TP_MAX_IO);   // short blocks keep moves smooth at any buffer size
    for (int a = 0; a < n;) {   // also cut where a count-off ends and where a loop wraps, so both land on the exact sample
        int k = automated ? std::min(256, n - a) : n - a; epoch.fetch_add(1); if (playing && !seeking) { if (countLeft > 0) k = (int)std::min<int64_t>(k, countLeft); else if (map.loop) { const int64_t t = map.at(streamPos); if (t < map.le) k = (int)std::clamp<int64_t>(map.le - t, 1, k); } } epoch.fetch_add(1);
        if (k == n) return block(in, nin, out, nout, n);
        for (int c = 0; c < nin; c++) ip[c] = in[c] + a; for (int c = 0; c < nout; c++) op[c] = out[c] + a; block(ip, nin, op, nout, k); a += k;
    }
}
void Engine::block(const float *const *in, int nin, float *const *out, int nout, int n) {
    epoch.fetch_add(1); const Graph *g = live.load(); for (int c = 0; c < nout; c++) std::fill(out[c], out[c] + n, 0.f);
    rolling = playing && !seeking && countLeft <= 0; blockPos = streamPos; blockRec = rolling && !offline ? rec.load() : nullptr;
    if (offline && rolling) for (auto &nd : g->nodes) if (nd.s->stream.active) while (nd.s->stream.filled < blockPos + n) { rcv.notify_all(); usleep(50); }
    if (blockRec) {
        const int64_t at = map.at(blockPos); if (blockRec->startPos < 0) blockRec->startPos = at;
        if (const int k = blockRec->segs; at != blockRec->next && k < RecSession::kSegs) { blockRec->seg[k] = {blockRec->total, at}; blockRec->segs = k + 1; } blockRec->next = at + n;
        for (auto &t : blockRec->tracks) { const int64_t w = t->w.load(std::memory_order_relaxed); for (int c = 0; c < 2; c++) if (!t->ring[c].empty()) { const int ch = t->in[c]; for (int i = 0; i < n;) { const int at = (int)((w + i) & (kRing - 1)), k = std::min(n - i, kRing - at); if (ch >= 0 && ch < nin) std::memcpy(&t->ring[c][at], in[ch] + i, k * 4); else std::fill_n(&t->ring[c][at], k, 0.f); i += k; } } t->w.store(w + n, std::memory_order_release); }
        blockRec->total += n;
    }
    makeClick(n);
    for (auto &nd : g->nodes) evaluate(nd.s, &nd, n);
    for (auto *d : g->dcas) evaluate(d, nullptr, n);
    const int cnt = (int)g->nodes.size(); stamp = (stamp + 1) & 0xFFFFFF; if (!stamp) stamp = 1; job = {g, in, nin, n}; finished = 0;
    claim.store((uint64_t)stamp << 40 | (uint64_t)cnt << 24, std::memory_order_release);
    if (!workers.empty() && cnt > 6 && (g->hasPlugins || cnt > 48)) for (size_t i = 0; i < workers.size(); i++) semaphore_signal(sema);
    while (workOne()) {} while (finished.load(std::memory_order_acquire) < cnt) {
#if defined(__aarch64__)
        asm volatile("yield");
#endif
    }
    const bool virt = mode == TP_MODE_VIRTUAL && !offline;
    for (auto &nd : g->nodes) {
        Strip *s = nd.s;
        if (virt && s->kind == TP_TRACK) {   // multitrack straight back to the console
            // mutes set by hand still apply; automated ones belong to the mix, not the console
            const float t = (s->mute && !s->muteLane) || s->dcaMute || !s->audible ? 0.f : 1.f, d = (t - s->vpNow) / n; const bool proc = vpProcessed;
            for (int c = 0; c < (s->stereo ? 2 : 1); c++) { const int o = s->vpOut[c]; if (o < 0 || o >= nout) continue; float x = s->vpNow;
                if (proc) for (int i = 0; i < n; i++) out[o][i] += s->work[c][i] * (x += d);
                else if (rolling && s->stream.active && s->stream.filled >= blockPos + n) { const auto &r = s->stream.ring[s->stream.ring[c].empty() ? 0 : c]; for (int i = 0; i < n; i++) out[o][i] += r[(blockPos + i) & (kRing - 1)] * (x += d); } }
            s->vpNow = t;
        }
        if (nd.hw >= 0 && (!virt || vpMaster) && s->audible) for (int c = 0; c < 2; c++) if (nd.hw + c < nout) vDSP_vadd(out[nd.hw + c], 1, s->post[c].data(), 1, out[nd.hw + c], 1, n);
    }
    if (rolling) { streamPos = blockPos + n; playhead = map.at(blockPos + n); }
    epoch.fetch_add(1);
}

// ---------------------------------------------------------------- record writers
static void writerLoop(RecSession *s, int idx, int count) {
    pthread_setname_np("Thruput disk writer"); pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0); auto last = std::chrono::steady_clock::now(); std::vector<float> b(kRing);
    for (;;) {
        const bool fin = s->finishing; const auto now = std::chrono::steady_clock::now(); const bool hdr = now - last > std::chrono::seconds(2); if (hdr) last = now;
        for (int i = idx; i < (int)s->tracks.size(); i += count) {
            RecTrack &t = *s->tracks[i]; int64_t w = t.w.load(std::memory_order_acquire); if (w - t.r > kRing) { E().recOverflow++; }   // keep timing: the overwritten part is written as-is
            while (w - t.r >= (fin ? 1 : 4096)) {
                const int at = (int)(t.r & (kRing - 1)), k = (int)std::min<int64_t>(w - t.r, kRing - at);
                for (int c = 0; c < 2; c++) if (!t.ring[c].empty()) { t.wav[c].write(&t.ring[c][at], k); if (t.wav[c].failed) { t.wav[c].failed = false; E().writeErrors++; } t.file[c]->addPeaks(&t.ring[c][at], k); t.file[c]->frames = t.wav[c].frames; }
                t.r += k;
            }
            if (hdr) for (int c = 0; c < 2; c++) if (t.wav[c].fd >= 0) t.wav[c].header();   // a crash costs at most the last two seconds
        }
        if (fin) { for (int i = idx; i < (int)s->tracks.size(); i += count) for (int c = 0; c < 2; c++) if (auto &t = *s->tracks[i]; t.file[c]) { t.wav[c].close(); t.file[c]->finishPeaks(); t.file[c]->savePeaks(); t.file[c]->peaksReady = true; } s->writersLeft--; return; }
        usleep(20000);
    }
}
} // namespace tp

using namespace tp;
#define S(id) (id >= 0 && id < TP_MAX_STRIPS ? E().strips[id] : nullptr)
#define PLUG(id, slot) (S(id) && slot >= 0 && slot < TP_MAX_INSERTS ? S(id)->ins[slot] : nullptr)
extern "C" {
void tp_init(void) { E().init(); }
void tp_begin(void) { E().batch++; }
void tp_commit(void) { auto &e = E(); if (--e.batch <= 0) { e.batch = 0; if (e.dirty) e.rebuild(); } }

int tp_strip_add(int kind, bool stereo) {
    auto &e = E(); int tracks = 0; for (auto *s : e.strips) if (s && s->kind == TP_TRACK) tracks++; if (kind == TP_TRACK && tracks >= TP_MAX_TRACKS) return -1;
    for (int i = 0; i < TP_MAX_STRIPS; i++) if (!e.strips[i]) { auto *s = new Strip; s->id = i; s->kind = kind; s->stereo = stereo; for (auto *b : {s->work, s->pre, s->post}) for (int c = 0; c < 2; c++) b[c].assign(TP_MAX_BLOCK, 0); std::lock_guard l(e.rm); e.strips[i] = s; e.changed(); return i; }
    return -1;
}
static void lockReaders(std::function<void()> f) { auto &e = E(); std::lock_guard a(e.rm); std::scoped_lock b(e.readerGuard[0], e.readerGuard[1], e.readerGuard[2], e.readerGuard[3]); f(); }
void tp_strip_remove(int id) {
    auto &e = E(); Strip *s = S(id); if (!s) return; lockReaders([&] { e.strips[id] = nullptr; });
    for (auto *o : e.strips) if (o) { if (o->parent == id) o->parent = s->parent; if (o->output == id) o->output = TP_OUT_FOLLOW; for (auto &x : o->send) if (x.dest == id) x.dest = -1; for (int &k : o->sc) if (k == id) k = -1; }
    e.rebuild(); for (auto *p : s->ins) delete p; if (auto *a = s->autos.load()) { delete a; e.automated--; } delete s;   // rebuild() waited for the audio thread, so nothing still refers to it
}
void tp_reset(void) { auto &e = E(); tp_record_stop(); tp_stop(); for (int i = 0; i < TP_MAX_STRIPS; i++) if (e.strips[i]) tp_strip_remove(i); e.files.clear(); e.fileIndex.clear(); e.session.reset(); e.playhead = 0; e.loopOn = false; }
void tp_strip_set_stereo(int id, bool st) {
    Strip *s = S(id); if (!s || s->stereo == st) return; auto &e = E(); const bool was = e.playing; const int64_t at = e.playhead; tp_stop();
    lockReaders([&] { s->stream.active = false; for (auto &r : s->stream.ring) r.clear(); }); e.waitAudio(); s->stereo = st; if (was) { e.playhead = at; tp_play(); }
}
void tp_strip_set_parent(int id, int p) { if (Strip *s = S(id); s && p != id) { s->parent = p; E().changed(); } }
void tp_strip_set_output(int id, int o) { if (Strip *s = S(id)) { s->output = o; E().changed(); } }
void tp_strip_set_fader(int id, float db) { if (Strip *s = S(id)) { s->fader = dbToLin(db); E().updateGains(); } }
void tp_strip_set_trim(int id, float db) { if (Strip *s = S(id)) s->trim = dbToLin(db); }
void tp_strip_set_phase(int id, bool v) { if (Strip *s = S(id)) s->invert = v; }
void tp_strip_set_pan(int id, float p) { if (Strip *s = S(id)) s->pan = clampf(p, -1, 1); }
void tp_strip_set_mute(int id, bool v) { if (Strip *s = S(id)) { s->mute = v; E().updateGains(); } }
void tp_strip_set_solo(int id, bool v) { if (Strip *s = S(id)) { s->solo = v; E().updateGains(); } }
void tp_strip_set_arm(int id, bool v) { if (Strip *s = S(id)) s->arm = v; }
void tp_strip_set_monitor(int id, bool v) { if (Strip *s = S(id)) s->monitor = v; }
void tp_strip_set_input(int id, int l, int r) { if (Strip *s = S(id)) { s->in[0] = l; s->in[1] = r; } }
void tp_strip_set_playback_out(int id, int l, int r) { if (Strip *s = S(id)) { s->vpOut[0] = l; s->vpOut[1] = r; } }
void tp_strip_meter(int id, float *l, float *r) { Strip *s = S(id); *l = s ? s->peak[0].exchange(0) : 0; *r = s ? s->peak[1].exchange(0) : 0; }
void tp_send_set(int id, int slot, int dest, float db, bool pre, bool on) { Strip *s = S(id); if (!s || slot < 0 || slot >= TP_MAX_SENDS) return; auto &x = s->send[slot]; x.gain = dbToLin(db); x.pre = pre; x.on = on; if (x.dest != dest) { x.dest = dest; E().changed(); } }
bool tp_would_cycle(int src, int dst) { return src == dst || E().reaches(dst, src); }

// ---------------------------------------------------------------- plugins
int tp_plugin_count(void) { return (int)registry().size(); }
void tp_plugin_info(int i, TPPluginInfo *o) { const auto &d = registry()[i]; *o = {d.uid.c_str(), d.name.c_str(), d.category.c_str(), d.inspired.c_str(), d.info.c_str(), (int)d.params.size(), d.ui, d.stereoOut, d.sidechain, d.bandBase, d.bandStride, d.bandCount, d.bandOn, d.bandType, d.bandFreq, d.bandGain, d.bandQ}; }
void tp_plugin_param(int i, int p, TPParamInfo *o) { const auto &x = registry()[i].params[p]; *o = {x.name.c_str(), x.unit.c_str(), x.group.c_str(), x.choices.c_str(), x.min, x.max, x.def, x.type}; }
int tp_plugin_find(const char *uid) { const auto &r = registry(); for (int i = 0; i < (int)r.size(); i++) if (r[i].uid == uid) return i; return -1; }
bool tp_insert_set(int id, int slot, int idx) { Strip *s = S(id); if (!s || slot < 0 || slot >= TP_MAX_INSERTS) return false; Plugin *p = idx >= 0 ? makePlugin(idx, E().rate) : nullptr, *old = s->ins[slot]; s->ins[slot] = p; s->sc[slot] = -1; E().rebuild(); delete old; return idx < 0 || p; }
void tp_insert_swap(int id, int a, int b) { if (Strip *s = S(id)) { std::swap(s->ins[a], s->ins[b]); std::swap(s->sc[a], s->sc[b]); E().changed(); } }
void tp_insert_bypass(int id, int slot, bool on) { if (auto *p = PLUG(id, slot)) p->bypass = on; }
bool tp_insert_sidechain(int id, int slot, int src) { Strip *s = S(id); if (!PLUG(id, slot)) return false; if (src >= 0 && (src == id || E().reaches(id, src))) return false; s->sc[slot] = src; E().changed(); return true; }
void tp_param_set(int id, int slot, int p, float v) { if (auto *x = PLUG(id, slot); x && p >= 0 && p < (int)x->def->params.size()) { const auto &d = x->def->params[p]; x->par[p] = clampf(v, d.min, d.max); x->changed(); } }
float tp_param_get(int id, int slot, int p) { auto *x = PLUG(id, slot); return x && p >= 0 && p < kMaxParams ? x->par[p].load() : 0; }
float tp_insert_meter(int id, int slot, int i) { auto *x = PLUG(id, slot); return x && i >= 0 && i < kMeters ? x->meter[i].load() : 0; }
int tp_insert_latency(int id, int slot) { auto *x = PLUG(id, slot); return x ? x->latency() : 0; }
void tp_insert_response(int id, int slot, const float *hz, float *db, int n) { auto *x = PLUG(id, slot); for (int i = 0; i < n; i++) db[i] = x ? x->response(hz[i]) : 0; }
void tp_insert_tap(int id, int slot, bool on) { if (auto *x = PLUG(id, slot)) x->tapOn = on; }
int tp_insert_tap_read(int id, int slot, float *l, float *r, int n) { auto *x = PLUG(id, slot); if (!x) return 0; n = std::min(n, kTap / 2); const uint32_t w = x->tapPos.load(std::memory_order_acquire); for (int i = 0; i < n; i++) { const uint32_t k = (w - n + i) & (kTap - 1); l[i] = x->tap[0][k]; r[i] = x->tap[1][k]; } return n; }
void tp_insert_level(int id, int slot, float *l, float *r) { auto *x = PLUG(id, slot); *l = x ? x->inPeak[0].exchange(0) : 0; *r = x ? x->inPeak[1].exchange(0) : 0; }
void tp_insert_transfer(int id, int slot, const float *in, float *out, int n) { auto *x = PLUG(id, slot); for (int i = 0; i < n; i++) out[i] = x ? x->transfer(in[i]) : in[i]; }
void *tp_probe_new(int id, int slot) {
    auto *x = PLUG(id, slot); if (!x) return nullptr; Plugin *p = x->def->make(); p->def = x->def; p->sr = x->sr; p->copyUser(*x);
    for (int i = 0; i < kMaxParams; i++) p->par[i] = x->par[i].load();
    return p;
}
void tp_probe_run(void *h, float *l, float *r, int n) {
    std::unique_ptr<Plugin> p((Plugin *)h); if (!p || n <= 0) return; float keep[kMaxParams]; for (int i = 0; i < kMaxParams; i++) keep[i] = p->par[i];
    p->init(p->sr); for (int i = 0; i < kMaxParams; i++) p->par[i] = keep[i]; p->changed();
    const int lat = p->latency(), all = n + lat; std::vector<float> b[2]; b[0].assign(l, l + n); b[1].assign(r, r + n); for (auto &v : b) v.resize(all, 0);
    for (int i = 0; i < all; i += 256) { float *c[2] = {b[0].data() + i, b[1].data() + i}; p->process(c, 2, std::min(256, all - i), nullptr); }
    std::copy_n(b[0].data() + lat, n, l); std::copy_n(b[1].data() + lat, n, r);
}
bool tp_insert_load_ir(int id, int slot, int a, int b) { auto *x = PLUG(id, slot); auto &e = E(); if (!x || a < 0 || a >= (int)e.files.size()) return false; std::vector<float> v[2]; std::vector<uint8_t> t; const int fs[2] = {a, b}; for (int c = 0; c < 2; c++) if (fs[c] >= 0 && fs[c] < (int)e.files.size()) { auto &f = e.files[fs[c]]; const int n = (int)std::min<int64_t>(f->frames, (int64_t)(e.rate * 4)); v[c].resize(n); f->read(0, v[c].data(), n, t); } if (v[0].empty()) return false; x->loadIR(v[0], v[1]); return true; }

// ---------------------------------------------------------------- automation
float tp_fader_db(float p) { return faderDb(p); }
void tp_auto_set(int id, const TPAutoLane *l, int n) {
    Strip *s = S(id); if (!s) return; auto &e = E(); auto a = std::make_unique<AutoSet>();
    for (int i = 0; i < n; i++) {
        AutoLane x{l[i].target, l[i].slot, l[i].param}; if (l[i].count < 1 || (x.target >= TP_AUTO_SEND && (x.slot < 0 || x.slot >= TP_MAX_SENDS))) continue; x.step = x.target == TP_AUTO_MUTE || x.target == TP_AUTO_BYPASS;
        if (x.target == TP_AUTO_PARAM) { Plugin *p = PLUG(id, x.slot); if (!p || x.param < 0 || x.param >= (int)p->def->params.size()) continue; const auto &d = p->def->params[x.param]; x.mn = d.min; x.mx = d.max; x.log = d.type == TP_P_LOG; x.step = d.type == TP_P_CHOICE || d.type == TP_P_TOGGLE; }
        x.p.assign(l[i].points, l[i].points + l[i].count); a->lanes.push_back(std::move(x));
    }
    AutoSet *next = a->lanes.empty() ? nullptr : a.release(), *old = s->autos.exchange(next); if (!next && !old) return; e.automated += (next ? 1 : 0) - (old ? 1 : 0); e.waitAudio(); delete old;
}

// ---------------------------------------------------------------- transport
void tp_track_set_clips(int id, const TPClip *c, int n) {
    Strip *s = S(id); if (!s) return; auto &e = E(); auto l = std::make_shared<ClipList>();
    for (int i = 0; i < n; i++) { ClipRef r{{}, c[i].start, c[i].offset, c[i].length, c[i].fadeIn, c[i].fadeOut, c[i].gain}; for (int k = 0; k < 2; k++) if (c[i].file[k] >= 0 && c[i].file[k] < (int)e.files.size()) r.f[k] = e.files[c[i].file[k]]; if (r.f[0]) l->push_back(std::move(r)); }
    if (n && !s->stream.active) { for (int k = 0; k < (s->stereo ? 2 : 1); k++) if (s->stream.ring[k].empty()) s->stream.ring[k].assign(kRing, 0); s->stream.filled = 0; s->stream.active = !e.playing; }   // while playing, the next refresh activates it
    std::lock_guard g(s->stream.m); s->stream.clips = l;
}
void tp_set_mode(int m) { E().mode = m; }
void tp_set_virtual_options(bool p, bool k) { E().vpProcessed = p; E().vpMaster = k; }
void tp_play(void) { auto &e = E(); if (e.playing) return; e.seek(e.playhead); e.countNext = 0; e.countLeft = e.countLen; e.countLen = 0; e.playing = true; e.rcv.notify_all(); }
void tp_stop(void) { auto &e = E(); if (e.rec.load()) tp_record_stop(); if (!e.playing) return; e.playing = false; e.waitAudio(); e.countLeft = 0; }
void tp_locate(int64_t f) { auto &e = E(); if (tp_is_recording()) return; if (e.playing) e.seek(f); else e.playhead = std::max<int64_t>(0, f); }
void tp_refresh(void) { auto &e = E(); if (e.playing && !tp_is_recording()) e.seek(e.playhead); }
void tp_set_loop(bool on, int64_t s, int64_t en) { auto &e = E(); if (e.loopOn == on && e.loopS == s && e.loopE == en) return; e.loopOn = on; e.loopS = s; e.loopE = en; tp_refresh(); }
bool tp_is_playing(void) { return E().playing; }
int64_t tp_position(void) { return E().playhead; }

static bool startRec(const char *folder, const char *take, int bits, bool quick) {
    auto &e = E(); if (e.rec.load() || e.mode != TP_MODE_RECORD) return false; auto s = std::make_unique<RecSession>(); s->quick = quick;
    for (auto *t : e.strips) if (t && t->kind == TP_TRACK && t->arm) {
        auto r = std::make_unique<RecTrack>(); r->strip = t->id;
        for (int c = 0; c < (t->stereo ? 2 : 1); c++) { char p[2048]; snprintf(p, sizeof p, "%s/%s_%03d%s.wav", folder, take, t->id + 1, t->stereo ? (c ? "_R" : "_L") : ""); r->in[c] = t->in[c]; if (!r->wav[c].open(p, e.rate, bits, 1)) { e.writeErrors++; return false; } auto f = openWav(p); if (!f) return false; r->file[c] = f; r->fileId[c] = (int)e.files.size(); e.fileIndex[p] = r->fileId[c]; e.files.push_back(f); r->ring[c].assign(kRing, 0); }
        s->tracks.push_back(std::move(r));
    }
    if (s->tracks.empty()) return false; const int n = 2; s->writersLeft = n; for (int i = 0; i < n; i++) std::thread(writerLoop, s.get(), i, n).detach();
    e.session = std::move(s); if (!quick && e.playing && e.map.loop) e.seek(e.playhead, false); e.punched = !quick; e.rec = e.session.get(); if (!quick && !e.playing) tp_play(); return true;
}
bool tp_record_start(const char *f, const char *t, int bits) { return startRec(f, t, bits, false); }
bool tp_capture_start(const char *f, const char *t, int bits) { return startRec(f, t, bits, true); }
int64_t tp_punch(bool on) { auto &e = E(); RecSession *s = e.rec.load(); if (!s) return -1; e.punched = on; return s->total; }
bool tp_is_capturing(void) { return E().rec.load() != nullptr; }
int tp_record_spans(TPSpan *o, int max) {
    auto &s = E().session; if (!s) return 0; const int n = std::min<int>(s->segs, max); const int64_t all = s->total;
    for (int i = 0; i < n; i++) o[i] = {s->seg[i].file, s->seg[i].at, (i + 1 < s->segs ? s->seg[i + 1].file : all) - s->seg[i].file}; return n;
}
void tp_record_stop(void) { auto &e = E(); RecSession *s = e.rec.exchange(nullptr); if (!s) return; e.punched = false; e.waitAudio(); s->finishing = true; while (s->writersLeft > 0) usleep(1000); }
bool tp_is_recording(void) { return E().rec.load() != nullptr && E().punched; }
int tp_record_count(void) { auto &s = E().session; return s ? (int)s->tracks.size() : 0; }
void tp_record_take(int i, TPTake *o) { auto &s = E().session; const auto &t = *s->tracks[i]; *o = {t.strip, {t.fileId[0], t.fileId[1]}, s->startPos.load(), t.file[0]->frames.load()}; }

static void swapClick(const std::function<void(ClickSet &)> &f) { auto &e = E(); const ClickSet *was = e.clicks.load(); auto *n = was ? new ClickSet(*was) : new ClickSet; f(*n); ClickSet *old = e.clicks.exchange(n); e.waitAudio(); delete old; }
void tp_click_set(const TPClickHit *h, int n) { swapClick([&](ClickSet &c) { c.beats.assign(h, h + n); }); }
void tp_click_sound(int kind, const float *x, int n) { if (kind >= 0 && kind < 3) swapClick([&](ClickSet &c) { c.sound[kind].assign(x, x + n); }); }
void tp_count_in(const TPClickHit *h, int n, int64_t length) { auto &e = E(); if (e.playing) return; swapClick([&](ClickSet &c) { c.count.assign(h, h + n); }); e.countLen = length; }
int64_t tp_count_left(void) { auto &e = E(); return e.playing ? std::max<int64_t>(0, e.countLeft) : 0; }
void tp_strip_set_click(int id, bool on) { if (Strip *s = S(id)) s->click = on; }
void tp_clear_errors(void) { auto &e = E(); e.overloads = 0; e.underruns = 0; e.recOverflow = 0; e.writeErrors = 0; }

// ---------------------------------------------------------------- offline
void tp_offline_rate(double r) { auto &e = E(); if (e.rate == r) return; e.rate = r; for (auto *s : e.strips) if (s) for (auto *p : s->ins) if (p) { std::vector<float> v; for (auto &x : p->par) v.push_back(x); const bool b = p->bypass; p->init(r); for (int i = 0; i < kMaxParams; i++) p->par[i] = v[i]; p->bypass = b; p->changed(); } e.rebuild(); }
void tp_offline_process(const float *const *in, int nin, float *const *out, int nout, int n) { flushDenormals(); E().process(in, nin, out, nout, n); }
}
