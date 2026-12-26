// Engine internals. Threads:
//   control  - the app's main thread; owns strips, plugins and routing
//   audio    - CoreAudio IO thread plus mix workers; never locks, allocates or touches disk
//   readers  - fill playback rings from disk      writers - drain record rings to disk
// The audio side sees immutable Graph / RecSession snapshots through atomic pointers. After swapping one,
// the control thread waits for the audio callback to pass (waitAudio) before freeing the old one.
#pragma once
#include "plugin.h"
#include <condition_variable>
#include <map>
#include <mutex>
#include <thread>

namespace tp {

// ---------------------------------------------------------------- files
struct AudioFile {
    int fd = -1; std::string path; std::atomic<int64_t> frames{0}; double rate = 48000; int bytes = 3; bool isFloat = false; int64_t dataAt = 0;
    static constexpr int kBase = 512, kStep = 16, kLevels = 3;
    std::mutex pm; std::vector<int8_t> peaks[kLevels]; std::atomic<bool> peaksReady{false};
    float accMin = 0, accMax = 0; int accN = 0;
    ~AudioFile();
    int read(int64_t at, float *dst, int n, std::vector<uint8_t> &tmp) const;   // zero-fills past the end
    void addPeaks(const float *x, int n);                                       // sequential, while recording or scanning
    void finishPeaks();
    void savePeaks(); bool loadPeaks();
};
using FilePtr = std::shared_ptr<AudioFile>;
FilePtr openWav(const std::string &path);

struct WavWriter {
    int fd = -1; int bytes = 3; bool isFloat = false; int channels = 1; double rate = 48000; int64_t frames = 0; bool failed = false; std::vector<uint8_t> tmp;
    bool open(const std::string &path, double rate, int bits, int channels);
    void write(const float *interleaved, int64_t n);
    void header(); void close(); ~WavWriter() { close(); }
};

// ---------------------------------------------------------------- playback
constexpr int kRing = 1 << 17, kChunk = 8192;
struct ClipRef { FilePtr f[2]; int64_t start, offset, length, fadeIn, fadeOut; float gain; };
using ClipList = std::vector<ClipRef>;
struct Stream {
    std::vector<float> ring[2]; std::atomic<int64_t> filled{0}; std::atomic<bool> active{false};
    std::mutex m; std::shared_ptr<const ClipList> clips;   // control <-> reader only
};
struct TimeMap {   // stream position (monotonic since the last locate) -> timeline position
    int64_t start = 0, ls = 0, le = 0; bool loop = false;
    int64_t at(int64_t s) const { int64_t t = start + s; if (loop && t >= le) t = ls + (t - le) % (le - ls); return t; }
};

// ---------------------------------------------------------------- recording
struct RecTrack {
    int strip = -1, in[2] = {-1, -1}; std::vector<float> ring[2]; std::atomic<int64_t> w{0}; int64_t r = 0;
    WavWriter wav[2]; FilePtr file[2]; int fileId[2] = {-1, -1};
};
struct RecSeg { int64_t file, at; };   // from this frame of the recording on, the timeline was here
struct RecSession {
    static constexpr int kSegs = 8192; RecSeg seg[kSegs]; std::atomic<int> segs{0}; std::atomic<int64_t> total{0}; int64_t next = -1; bool quick = false;
    std::vector<std::unique_ptr<RecTrack>> tracks; std::atomic<int64_t> startPos{-1}; std::atomic<bool> finishing{false}; std::atomic<int> writersLeft{0}; };

// ---------------------------------------------------------------- mixer
struct AutoLane {
    int target, slot, param; bool step = false, log = false; float mn = 0, mx = 1; std::vector<TPAutoPoint> p;
    float at(int64_t t) const {   // position along the control's travel
        auto b = std::upper_bound(p.begin(), p.end(), t, [](int64_t x, const TPAutoPoint &q) { return x < q.at; }); if (b == p.begin()) return b->v; const auto &a = *(b - 1); if (step || b == p.end()) return a.v;
        return a.v + (b->v - a.v) * (float)((double)(t - a.at) / (double)(b->at - a.at));
    }
    float scaled(float v) const { return log ? mn * std::pow(mx / mn, v) : mn + (mx - mn) * v; }
};
struct ClickSet { std::vector<TPClickHit> beats, count; std::vector<float> sound[3]; };
struct AutoSet { std::vector<AutoLane> lanes; };
struct Send { std::atomic<int> dest{-1}; std::atomic<float> gain{0}; std::atomic<bool> pre{false}, on{true}; };
struct Strip {
    int id = 0, kind = 0; bool stereo = true;
    // control-side routing
    int parent = -1, output = TP_OUT_FOLLOW; Plugin *ins[TP_MAX_INSERTS] = {}; int sc[TP_MAX_INSERTS];
    bool solo = false;
    // read by the audio thread
    std::atomic<float> fader{1}, trim{1}, pan{0}; std::atomic<bool> click{false}, mute{false}, dcaMute{false}, arm{false}, monitor{false}, audible{true}, soloed{false}, invert{false};
    std::atomic<int> in[2], vpOut[2]; std::atomic<float> peak[2];
    Send send[TP_MAX_SENDS]; Stream stream;
    std::atomic<AutoSet *> autos{nullptr}; std::atomic<int> inLatency{0};
    // this block's values, automation included; written by the audio thread before the mix is handed out
    float eFader = 1, ePan = 0, eSend[TP_MAX_SENDS] = {}; bool eMute = false, muteLane = false;
    // audio-thread state
    std::vector<float> work[2], pre[2], post[2]; float gNow = 0, trimNow = 1, panL = 1, panR = 1, muteNow = 1, vpNow = 0;
    std::atomic<int> outLatency{0};
    Strip() { for (int &s : sc) s = -1; for (auto &i : in) i = -1; for (auto &i : vpOut) i = -1; for (auto &p : peak) p = 0; }
};
struct EdgeState { float g = 0; int delay = 0; Delay d[2]; };
struct Edge { Strip *src; int slot; std::shared_ptr<EdgeState> st; };       // slot -1 = main output
struct Slot { Plugin *p; Strip *sc; int k; };
struct Node { Strip *s; std::vector<Edge> in; std::vector<int> deps; std::vector<Slot> plugs; std::vector<Strip *> dcas; int hw = -1; };
struct Graph { std::vector<Node> nodes; std::vector<Strip *> dcas; std::unique_ptr<std::atomic<uint32_t>[]> done; bool hasPlugins = false; };

struct Engine {
    double rate = 48000;
    Strip *strips[TP_MAX_STRIPS] = {};
    std::atomic<Graph *> live{nullptr}; std::atomic<uint64_t> epoch{0};
    std::map<uint64_t, std::shared_ptr<EdgeState>> edges;
    std::atomic<int> automated{0};   // strips with lanes
    int batch = 0; bool dirty = false;
    std::vector<FilePtr> files; std::map<std::string, int> fileIndex;

    // transport
    std::atomic<int> mode{TP_MODE_RECORD}; std::atomic<bool> vpProcessed{false}, vpMaster{false};
    std::atomic<bool> playing{false}, seeking{false}, offline{false};
    std::atomic<int64_t> streamPos{0}, playhead{0}; TimeMap map; bool loopOn = false; int64_t loopS = 0, loopE = 0;
    std::atomic<RecSession *> rec{nullptr}; std::unique_ptr<RecSession> session; std::atomic<bool> punched{false};   // punched: what comes in is being kept
    // click and count-off
    std::atomic<ClickSet *> clicks{nullptr}; std::atomic<int64_t> countLeft{0}; int64_t countLen = 0, countNext = 0; std::vector<float> clickBuf = std::vector<float>(TP_MAX_BLOCK, 0.f); struct { int kind = -1, pos = 0; } voice[4]; int voiceAt = 0;
    void makeClick(int n);

    // status
    std::atomic<float> load{0}; std::atomic<int> overloads{0}, underruns{0}, recOverflow{0}, writeErrors{0};

    // readers
    static constexpr int kReaders = 4; std::vector<std::thread> readers; std::mutex rm; std::condition_variable rcv; std::atomic<uint64_t> gen{0}; std::mutex readerGuard[kReaders]; int readersDone = 0; TimeMap nextMap; bool quit = false;

    void init();
    void waitAudio();
    void rebuild(); void changed() { if (batch) dirty = true; else rebuild(); }
    void updateGains();
    int resolveOutput(const Strip *s, bool *hw) const;
    bool reaches(int from, int to) const;
    void seek(int64_t frame, bool allowLoop = true);
    void process(const float *const *in, int nin, float *const *out, int nout, int n);
    void block(const float *const *in, int nin, float *const *out, int nout, int n);
    void evaluate(Strip *s, const Node *nd, int n);
    void processNode(const Graph &g, int i, uint32_t stamp, const float *const *in, int nin, int n);
    void readerLoop(int idx);
    void fill(Strip *s, const TimeMap &m, int64_t from, int n);

    // mix workers
    struct Job { const Graph *g; const float *const *in; int nin, n; } job{};
    std::atomic<uint64_t> claim{0}; std::atomic<int> finished{0}; uint32_t stamp = 0; bool rolling = false; int64_t blockPos = 0; RecSession *blockRec = nullptr;
    void startWorkers(void *workgroup); void stopWorkers(); bool workOne();
    std::vector<std::thread> workers; std::atomic<bool> workersQuit{false}; unsigned int sema = 0;
};
Engine &E();
void flushDenormals();
} // namespace tp
