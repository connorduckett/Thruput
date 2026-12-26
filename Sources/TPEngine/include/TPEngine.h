// Thruput engine: public C API used by the Swift app.
// Call everything from one control thread (the main thread) unless noted otherwise.
#pragma once
#include <stdint.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif

#define TP_MAX_TRACKS 128
#define TP_MAX_STRIPS 256
#define TP_MAX_INSERTS 10
#define TP_MAX_SENDS 10
#define TP_MAX_BLOCK 4096
#define TP_MAX_IO 256

// ---------------------------------------------------------------- strips
enum { TP_TRACK = 0, TP_AUX = 1, TP_GROUP = 2, TP_DCA = 3, TP_MASTER = 4 };
// Output routing. >= 0 is a strip id.
enum { TP_OUT_FOLLOW = -1,   // nearest group folder, otherwise the first LR
       TP_OUT_NONE = -2,
       TP_OUT_HW = -100 };   // TP_OUT_HW - n  =  hardware pair starting at output n (0-based)
enum { TP_MODE_RECORD = 0, TP_MODE_VIRTUAL = 1 };

void tp_init(void);
void tp_begin(void);                       // batch several routing edits...
void tp_commit(void);                      // ...into one graph rebuild
void tp_reset(void);                       // remove every strip and close every file

int  tp_strip_add(int kind, bool stereo);  // id, or -1 when full
void tp_strip_remove(int id);
void tp_strip_set_stereo(int id, bool stereo);
void tp_strip_set_parent(int id, int parent);
void tp_strip_set_output(int id, int out);
void tp_strip_set_fader(int id, float db); // <= -100 is off
void tp_strip_set_trim(int id, float db);
void tp_strip_set_phase(int id, bool invert);
void tp_strip_set_pan(int id, float pan);  // -1..1
void tp_strip_set_mute(int id, bool on);
void tp_strip_set_solo(int id, bool on);
void tp_strip_set_arm(int id, bool on);
void tp_strip_set_monitor(int id, bool on);
void tp_strip_set_click(int id, bool on);                  // a track that plays the click instead of audio
void tp_strip_set_input(int id, int left, int right);      // 0-based device inputs, -1 = none
void tp_strip_set_playback_out(int id, int left, int right);
void tp_strip_meter(int id, float *left, float *right);    // peak since the last call, linear
void tp_send_set(int id, int slot, int dest, float db, bool pre, bool on); // dest -1 clears
bool tp_would_cycle(int src, int dst);     // true when routing src -> dst would create feedback

// ---------------------------------------------------------------- plugins
enum { TP_UI_KNOBS = 0, TP_UI_EQ = 1, TP_UI_COMP = 2, TP_UI_MULTI = 3, TP_UI_ANALYZER = 4,
       TP_UI_VU = 5, TP_UI_TUNER = 6, TP_UI_KEY = 7, TP_UI_LIMITER = 8 };
enum { TP_P_LINEAR = 0, TP_P_LOG = 1, TP_P_CHOICE = 2, TP_P_TOGGLE = 3 };

typedef struct {
    const char *name, *unit, *group;
    const char *choices;                   // "A|B|C" for TP_P_CHOICE
    float min, max, def;
    int type;
} TPParamInfo;

typedef struct {
    const char *uid, *name, *category, *inspired, *info;
    int paramCount, ui;
    bool stereoOut, sidechain;
    // Draggable-node layout for EQ / multiband displays
    int bandBase, bandStride, bandCount;
    int bandOn, bandType, bandFreq, bandGain, bandQ;   // offsets inside a band, -1 = none
} TPPluginInfo;

int  tp_plugin_count(void);
void tp_plugin_info(int index, TPPluginInfo *out);
void tp_plugin_param(int index, int param, TPParamInfo *out);
int  tp_plugin_find(const char *uid);

bool tp_insert_set(int id, int slot, int pluginIndex);     // -1 clears
void tp_insert_swap(int id, int slotA, int slotB);
void tp_insert_bypass(int id, int slot, bool on);
bool tp_insert_sidechain(int id, int slot, int srcStrip);  // -1 clears, false = would feed back
void tp_param_set(int id, int slot, int param, float value);
float tp_param_get(int id, int slot, int param);
float tp_insert_meter(int id, int slot, int index);        // plugin-defined, index 0..15
int  tp_insert_latency(int id, int slot);
void tp_insert_response(int id, int slot, const float *hz, float *db, int n);
void tp_insert_tap(int id, int slot, bool enable);         // capture output for the editor display
int  tp_insert_tap_read(int id, int slot, float *l, float *r, int n); // latest n samples
void tp_insert_level(int id, int slot, float *left, float *right);    // input peak since the last call, linear; needs the tap on
void tp_insert_transfer(int id, int slot, const float *in, float *out, int n);   // settled output level for each input level, in dB
/// A separate copy of an insert for drawing what it does to a test signal. Make it on the control thread; run it once, anywhere: that frees it.
void *tp_probe_new(int id, int slot);
void tp_probe_run(void *probe, float *left, float *right, int n);     // in place, with the plugin's own delay removed; n = 0 just frees
bool tp_insert_load_ir(int id, int slot, int fileL, int fileR);

// ---------------------------------------------------------------- automation
// Lanes replace the matching control's value whenever they hold at least one point. Values are 0..1 along the
// control's own travel (fader law, pan left to right, parameter range), straight lines between points.
// Mutes, bypasses, toggles and choices step instead.
enum { TP_AUTO_FADER = 0, TP_AUTO_PAN = 1, TP_AUTO_MUTE = 2, TP_AUTO_SEND = 3, TP_AUTO_PARAM = 4, TP_AUTO_BYPASS = 5 };
typedef struct { int64_t at; float v; } TPAutoPoint;
typedef struct { int target, slot, param; const TPAutoPoint *points; int count; } TPAutoLane;
void  tp_auto_set(int id, const TPAutoLane *lanes, int n);  // replaces all of a strip's lanes
float tp_fader_db(float position);

// ---------------------------------------------------------------- audio files
int     tp_file_open(const char *path);    // WAV / RF64, mono, 16/24/32-bit. -1 on failure
int     tp_file_lookup(const char *path);  // id of an already-open file, or -1
int64_t tp_file_frames(int file);
double  tp_file_rate(int file);
void    tp_file_peaks(int file, double start, double framesPerPixel, float *mn, float *mx, int n);
bool    tp_file_peaks_ready(int file);
int     tp_wav_write(const char *path, const float *const *ch, int channels, int64_t frames, double rate, int bits);

// Streaming mono writer. Safe on any thread.
void   *tp_writer_open(const char *path, double rate, int bits);
void    tp_writer_write(void *writer, const float *x, int n);
void    tp_writer_close(void *writer);

typedef struct {
    int file[2];                           // second is -1 for mono
    int64_t start, offset, length;         // timeline position, offset into file, frames
    int64_t fadeIn, fadeOut;
    float gain;                            // linear
} TPClip;
void tp_track_set_clips(int id, const TPClip *clips, int n);

// ---------------------------------------------------------------- drum timing
// Open on the control thread; the rest may run on any one thread.
typedef struct { int64_t at; float strength; } TPHit;
typedef struct { int perBeat; float strength, swing, leaveMs, fadeMs; } TPQuantize;   // strength and swing 0..1
typedef struct { int64_t at, shift, fade; } TPSlice;     // from `at` on, play what was `shift` frames earlier; crossfade centred on `at`
enum { TP_BEAT_STEADY = 0, TP_BEAT_FOLLOW = 1, TP_BEAT_CLICK = 2 };
void *tp_beat_open(const TPClip *clips, const int *counts, int tracks, double rate);
void  tp_beat_close(void *beat);
int   tp_beat_hits(void *beat, int64_t start, int64_t end, float sensitivity, TPHit *out, int max, volatile float *progress, volatile bool *cancel);
// Beat positions covering [start,end). bpm 0 = find it. spread = typical distance of hits from the beat, ms.
// The same for music that changes tempo, by steps or gradually. bpm 0 = find it; otherwise a hint for where to begin looking.
int   tp_beat_map(const TPHit *hits, int n, int64_t start, int64_t end, double rate, double bpm, int64_t *beats, int max);
// Simplifies beats to the bar lines where the tempo really changes: beat `index[i]` belongs at `at[i]`, evenly spaced between.
int   tp_tempo_fit(const TPHit *hits, int n, const int64_t *beats, int nb, int perBar, int first, double rate, int *index, int64_t *at, int max);
int   tp_beat_grid(const TPHit *hits, int n, int64_t start, int64_t end, double rate, double bpm, int mode, int64_t *beats, int max, double *bpmOut, float *spread);
// How far the drummer sits from the beat overall: negative is ahead. Shift the beats by this to keep the pocket.
int64_t tp_beat_pocket(const TPHit *hits, int n, const int64_t *beats, int nb, int perBeat);
// target[i] = where hit i belongs, or -1 when it isn't meant for the grid
int   tp_beat_plan(void *beat, const TPHit *hits, int n, const int64_t *beats, int nb, int64_t start, int64_t end, const TPQuantize *q, int64_t *target, TPSlice *out, int max);

// ---------------------------------------------------------------- transport
void    tp_set_mode(int mode);
void    tp_set_virtual_options(bool processed, bool keepMaster);
void    tp_play(void);
void    tp_stop(void);
void    tp_locate(int64_t frame);
void    tp_refresh(void);                  // re-read the timeline after clip edits
void    tp_set_loop(bool on, int64_t start, int64_t end);
bool    tp_is_playing(void);
int64_t tp_position(void);

// The click plays through tracks marked with tp_strip_set_click. kind: 0 first beat of a bar, 1 other beats, 2 in between.
typedef struct { int64_t at; int kind; } TPClickHit;
void    tp_click_set(const TPClickHit *hits, int n);       // on the timeline, in order
void    tp_click_sound(int kind, const float *x, int n);
void    tp_count_in(const TPClickHit *hits, int n, int64_t length);   // plays before the next start of the transport, once
int64_t tp_count_left(void);

// Quick punch: capture every armed track from the start of play, and keep only what falls between punches.
bool    tp_capture_start(const char *folder, const char *take, int bits);
bool    tp_is_capturing(void);
int64_t tp_punch(bool on);                                 // the frame of the recording where it happened, or -1
typedef struct { int64_t file, at, length; } TPSpan;       // which part of the recording lies where on the timeline
int     tp_record_spans(TPSpan *out, int max);             // valid while recording and after stop

bool tp_record_start(const char *folder, const char *take, int bits); // records every armed track
void tp_record_stop(void);
bool tp_is_recording(void);
int  tp_record_count(void);                // valid while recording and after stop
typedef struct { int strip; int file[2]; int64_t start, length; } TPTake;
void tp_record_take(int index, TPTake *out);

typedef struct {
    bool running;
    double rate;
    int buffer, inputs, outputs, inLatency, outLatency, mixLatency;
    float load;                            // 0..1 of the available time
    int overloads, diskUnderruns, recordOverflows, writeErrors;
} TPStatus;
void tp_status(TPStatus *out);
void tp_clear_errors(void);

// ---------------------------------------------------------------- devices
typedef struct { char uid[256]; char name[256]; int inputs, outputs; double rate; } TPDevice;
int  tp_devices(TPDevice *out, int max);
int  tp_device_rates(const char *uid, double *out, int max);
bool tp_default_output(char *uid, int max);
const char *tp_audio_start(const char *inUID, const char *outUID, double rate, int buffer); // NULL = ok
void tp_audio_stop(void);

// ---------------------------------------------------------------- offline
void tp_offline_rate(double rate);         // set the engine rate with no device (tests, bounces)
// Drive the engine by hand with no device running.
void tp_offline_process(const float *const *in, int nin, float *const *out, int nout, int n);
// Render [start,end) of a strip to a stereo WAV. Device must be stopped. May run on any thread.
bool tp_bounce(int strip, const char *path, int64_t start, int64_t end, int bits, volatile float *progress, volatile bool *cancel);

// Loudness, peak and tone. Feed a meter by hand, or let tp_render fill one per strip.
typedef struct { float peak, truePeak, correlation, octave[10]; } TPReading;  // dB; octaves 31.5 Hz to 16 kHz relative to 1 kHz
void *tp_meter_new(double rate);
void  tp_meter_free(void *meter);
void  tp_meter_add(void *meter, const float *l, const float *r, int n);      // r NULL = mono
int   tp_meter_read(void *meter, TPReading *out, float *weighted, float *plain, int max); // mean squares per 0.1 s; returns how many exist
void  tp_beat_meter(void *beat, int track, int64_t start, int64_t end, void *meter);  // a track's clips, before the mixer
// Several strips in one pass, each to a stereo WAV, a meter, or both. Same rules as tp_bounce.
typedef struct { int strip; const char *path; void *meter; bool preFader; } TPRender;
bool  tp_render(const TPRender *jobs, int count, int64_t start, int64_t end, int bits, volatile float *progress, volatile bool *cancel);

#ifdef __cplusplus
}
#endif
