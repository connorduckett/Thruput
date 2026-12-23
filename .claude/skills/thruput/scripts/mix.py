#!/usr/bin/env python3
"""Mix a Thruput session from a small plan, by the meters. Needs only Python 3 and the open app.

  mix.py guess                       print a starting plan from the track names (edit it, then save it)
  mix.py map FROM TO [STEP] [ON...]  level of each raw track over time, to see who is playing when
  mix.py build PLAN                  folders, reverbs, gain staging, EQ, compression, cuts, sends
  mix.py balance PLAN                set folder and reverb faders to the plan's targets
  mix.py master PLAN                 tone, glue and limiting on the LR fader
  mix.py report PLAN                 measure everything again
Each step is a few undos in Thruput, named "Claude: …". Run build once; balance and master can be repeated, but they reset those faders."""
import json, math, os, re, subprocess, sys
APP = os.environ.get("THRUPUT") or next((p for p in ("/Applications/Thruput.app/Contents/MacOS/Thruput", os.path.expanduser("~/Applications/Thruput.app/Contents/MacOS/Thruput")) if os.path.exists(p)), "Thruput")

def ctl(**j):
    r = subprocess.run([APP, "ctl", "-"], input=json.dumps(j), capture_output=True, text=True)
    try: a = json.loads(r.stdout)
    except ValueError: sys.exit("Thruput didn't answer: " + (r.stdout or r.stderr))
    if not a.get("ok"): sys.exit("Thruput: " + a.get("error", "failed"))
    for w in a.get("warnings", []): print("warning:", w)
    return a

# Every track is trimmed to REF first, so thresholds below are dB above or below the part's own level.
REF = -20.0
def eq(cut=None, high=None, *bands): return dict(cut=cut, high=high, bands=bands)
B, HS = "Bell", "High Shelf"
ROLES = {  # folder, level inside the folder, EQ, compressor (threshold, ratio, attack, release), de-esser (freq, threshold, range), sends
 "kick":      ("Drums", 0,   eq(32, 9000, (B,62,4,1.4), (B,380,-6,1.6), (B,4000,3,1.5)),              (4,4,15,120), None, {}),
 "snare":     ("Drums", 1,   eq(80, None, (B,200,2.5,1), (B,600,-3,1.2), (B,5000,3,1), (HS,10000,1.5,.7)), (4,4,10,120), None, {"Plate":-18}),
 "hihat":     ("Drums", -14, eq(350, None, (B,1000,-2,1), (HS,9000,1.5,.7)),                          None, None, {}),
 "tom":       ("Drums", -2,  eq(60, None, (B,110,2,1.2), (B,420,-5,1.4), (B,4000,3,1.2)),             (4,3,15,150), None, {"Hall":-22}),
 "oh":        ("Drums", -7,  eq(160, None, (B,450,-3,1), (B,3200,-1.5,1), (HS,10000,2,.7)),           (4,2,25,200), None, {"Hall":-22}),
 "perc":      ("Drums", -8,  eq(60),                                                                   None, None, {"Hall":-22}),
 "bass":      ("Bass", 0,    eq(35, 5500, (B,80,2,1), (B,320,-3,1.2), (B,1100,1.5,1)),                (2,4,20,250), None, {}),
 "guitar":    ("Guitars", 0, eq(90, 9500, (B,300,-2.5,1.2), (B,2500,-1.5,1.2)),                       (4,2.5,20,250), None, {"Hall":-18}),
 "acoustic":  ("Guitars", 0, eq(100, None, (B,250,-4,1), (HS,12000,3,.7)),                            (4,2.5,20,250), None, {"Hall":-18}),
 "keys":      ("Keys", -2,   eq(90, None, (B,350,-2,1)),                                               (5,2,30,300), None, {"Hall":-15}),
 "piano":     ("Keys", 0,    eq(55, None, (B,280,-2.5,.9), (B,3000,1,.8), (HS,9000,2,.7)),            (5,2,30,300), None, {"Hall":-15}),
 "organ":     ("Keys", -4,   eq(70, 8000, (B,400,-2,1)),                                               (5,2,30,300), None, {"Hall":-16}),
 "strings":   ("Orchestra", 0,  eq(180, None, (B,450,-2.5,1), (B,2600,-1.5,1.5), (HS,9000,2,.7)),     (5,2,30,300), None, {"Hall":-10}),
 "brass":     ("Orchestra", -2, eq(120, None, (B,350,-3,1), (B,2500,-1.5,1.2), (HS,8000,1,.7)),       (5,2,20,250), None, {"Hall":-12}),
 "woodwinds": ("Orchestra", -2, eq(150, None, (B,350,-3,1), (HS,9000,2,.7)),                          (5,2,20,250), None, {"Hall":-12}),
 "orch":      ("Orchestra", 0,  eq(40, None, (B,300,-1.5,.8)),                                         None, None, {"Hall":-16}),
 "lead":      ("Lead", 0,    eq(95, None, (B,280,-3,1.2), (B,1050,-2.5,1), (B,5000,3,.9), (HS,10000,3,.7)), (2,3,5,150), (6500,-14,6), {"Plate":-13,"Hall":-20}),
 "bgv":       ("BGV", 0,     eq(130, None, (B,300,-3.5,1.2), (B,3500,1,1), (HS,11000,2,.7)),          (2,4,5,150), (6000,-12,8), {"Plate":-12,"Hall":-14}),
 "choir":     ("Choir", 0,   eq(140, None, (B,350,-3.5,1), (B,1000,-1,1.2), (B,4500,1.5,1), (HS,10000,2,.7)), (4,2,20,250), (6500,-10,5), {"Hall":-10}),
 "audience":  ("Audience", 0, eq(90, None, (B,300,-2,1), (B,3000,-2,1), (HS,9000,-1,.7)),             (4,4,1,80), None, {}),
 "leave":     (None, 0, None, None, None, {}),   # keep as it is
 "mute":      (None, 0, None, None, None, {}),   # not part of the mix
}
GLUE = {"Drums":(4,"4:1","30","0.1",60), "Choir":(3,"2:1","30","0.3",100), "BGV":(3,"2:1","30","0.3",100), "Orchestra":(3,"2:1","30","0.3",100)}
TARGETS = {"Lead":-3.5,"Choir":-6,"BGV":-10.5,"Keys":-8.5,"Drums":-9,"Bass":-9,"Orchestra":-12,"Guitars":-13.5,"Audience":-18,"Plate":-18,"Hall":-18}  # LU against the whole mix
MASTER = dict(lufs=-11.5, peak=-1.0, tone={"63":0,"125":0,"250":0,"500":1.5,"2k":-3,"4k":-4,"8k":-8,"16k":-18})
FADES = {"choir":(1,2),"bgv":(.75,1.5),"lead":(.4,1.2),"audience":(.5,3),"kick":(.15,.6),"snare":(.15,.6),"tom":(.15,.8)}
WORDS = [("mute","click|guide|timecode|smpte|ltc|talkback|\\btb\\b|\\bmd\\b|foh|bc mix|broadcast|baptistry|\\blav|print|vocal stem"),("audience","audience|crowd|applause"),("kick","kick|\\bbd\\b"),("snare","snare|\\bsn\\b"),("hihat","hi.?hat|\\bhh\\b(?! )|\\bhat"),("tom","\\btom"),("oh","\\boh|overhead|cymbal|ride"),
 ("bass","bass"),("acoustic","\\bag\\b|acoustic"),("guitar","\\beg\\b|guitar|gtr"),("piano","grand|piano"),("organ","\\bb3\\b|organ|hammond"),("keys","nord|key|synth|pad|spd"),("strings","violin|viola|viiola|cello|string"),("woodwinds","flute|clarinet|oboe|sax|wood"),("brass","trumpet|trombone|horn|brass|\\bxy\\b"),
 ("orch","orch"),("perc","perc|timp|shaker|conga|loop"),("choir","choir"),("bgv","bgv|\\bbv|harmony|alto|tenor|soprano|hand ?held| hh\\b"),("lead","lead|vocal|vox")]

def guess(name):
    n = name.lower()
    if re.search(r"\bhh\b", n) and re.search(r"[a-z]{3,}", n.replace("hh", "")): return "bgv"   # "Red HH" is a handheld, "HH" alone is the hat
    return next((r for r, w in WORDS if re.search(w, n)), "leave")
def load(path):
    p = json.load(open(path)); bad = [f"{n}: {t.get('role')}" for n, t in p["tracks"].items() if t.get("role") not in ROLES]
    if bad: sys.exit("Unknown role for " + ", ".join(bad) + ". Roles: " + ", ".join(ROLES))
    have = {s["name"] for s in ctl(do="session")["strips"]}; gone = [n for n in p["tracks"] if n not in have]
    if gone: sys.exit("Not in the session: " + ", ".join(gone))
    p.setdefault("from", 0); p.setdefault("to", ctl(do="status")["session"]["length"]); p["targets"] = {bus(f): v for f, v in {**TARGETS, **p.get("targets", {})}.items()}; p["master"] = {**MASTER, **p.get("master", {})}; p.setdefault("main", "Main LR"); return p
def measure(on, p, tap="post", **k): return {s["strip"]: s for s in ctl(do="measure", on=on, tap=tap, **{"from": p["from"], "to": p["to"]}, **k)["strips"]}
def batch(name, steps):
    if steps: ctl(do="batch", name=name, steps=steps)
def eq_set(e):
    s = {}
    if e["cut"]: s.update({"Filters/Low Cut": "On", "Filters/LC Freq": e["cut"], "Filters/LC Slope": "12" if e["cut"] < 60 else "24"})
    if e["high"]: s.update({"Filters/High Cut": "On", "Filters/HC Freq": e["high"]})
    for i, (t, f, g, q) in enumerate(e["bands"], 1): s.update({f"Band {i}/Type": t, f"Band {i}/Freq": f, f"Band {i}/Gain": g, f"Band {i}/Q": q})
    return s
def bus(f): return f if f in ("Plate", "Hall") else f + " Bus"   # so a folder never shares a name with a track
def clamp(v, a, b): return max(a, min(b, v))

def errors(p, m, have):
    """How far each folder is from its target, ignoring whatever all of them share (which is only overall level)."""
    e = {n: p["targets"][n] - m[n]["lufs"] for n in have if m[n]["lufs"] > -69}; mid = sorted(e.values())[len(e) // 2] if e else 0; return {n: v - mid for n, v in e.items()}
def build(p):
    if any(s["name"] in {bus(f) for f in TARGETS} for s in ctl(do="session")["strips"] if s["kind"] != "track"): sys.exit("This session already has mix folders. Undo the last build first, or change things with ctl.")
    T = p["tracks"]; cuts = [dict(do="keep", on=n, spans=t["active"], fadeIn=FADES.get(t["role"], (.5, 1.5))[0], fadeOut=FADES.get(t["role"], (.5, 1.5))[1]) for n, t in T.items() if t.get("active")]
    batch("Cut unused mics", cuts); live = [n for n, t in T.items() if t["role"] not in ("mute", "leave")]; raw = measure(live, p, "clip"); steps = []; dead = []
    folders = {}
    for n, t in T.items():
        if t["role"] == "mute": steps.append(dict(do="set", on=n, mute=True)); continue
        if t["role"] == "leave": continue
        if raw[n]["activeRMS"] < -65: dead.append(n); steps.append(dict(do="set", on=n, mute=True)); continue
        folders.setdefault(t.get("folder") or ROLES[t["role"]][0], []).append(n)
    for f, v in folders.items(): steps.append(dict(do="add", kind="group", names=[bus(f)], around=v))
    steps += [dict(do="add", kind="aux", names=["Plate", "Hall"]), dict(do="plugin", on="Plate", name="Heritage Verb", set={"Reverb/Type": "Plate 1", "Reverb/Time": 1.8, "Reverb/Pre-Delay": 30, "Tone/Low Cut": 200}), dict(do="plugin", on="Hall", name="Heritage Verb", set={"Reverb/Type": "Hall 1", "Reverb/Time": 2.4, "Reverb/Pre-Delay": 25, "Tone/Low Cut": 180, "Tone/High Cut": 9000})]
    for f, v in folders.items():
        for n in v:
            t = T[n]; _, lvl, e, c, d, sends = ROLES[t["role"]]; steps.append(dict(do="set", on=n, trim=round(clamp(REF - raw[n]["activeRMS"], -30, 45), 1), fader=clamp(lvl + t.get("level", 0), -40, 10), **({"pan": t["pan"]} if "pan" in t else {})))
            if e: steps.append(dict(do="plugin", on=n, slot=1, name="Para 10", set=eq_set(e)))
            if d: steps.append(dict(do="plugin", on=n, slot=2, name="De-Ess Heritage", set={"De-Esser/Freq": d[0], "De-Esser/Threshold": REF + d[1], "De-Esser/Max Reduction": d[2]}))
            if c: steps.append(dict(do="plugin", on=n, slot=3, name="Dyn One", set={"Compressor/Threshold": REF + c[0], "Compressor/Ratio": c[1], "Compressor/Attack": c[2], "Compressor/Release": c[3], "Compressor/Knee": 6}))
            for a, l in {**sends, **t.get("sends", {})}.items(): steps.append(dict(do="send", on=n, to=a, level=l))
    batch("Build mix", steps); print("Folders:", ", ".join(f"{f} ({len(v)})" for f, v in folders.items())); print("Silent, muted:", ", ".join(dead) or "none")
    m = measure([bus(f) for f in folders if f in GLUE], p, "pre") if any(f in GLUE for f in folders) else {}; steps = []
    for b, x in m.items():
        f = b[:-4]
        t, r, a, rel, mix = GLUE[f]; steps.append(dict(do="plugin", on=b, slot=1, name="Bus Glue G", set={"Compressor/Threshold": round(clamp(x["activeRMS"] + t, -30, 10), 1), "Compressor/Ratio": r, "Compressor/Attack": a, "Compressor/Release": rel, "Global/Mix": mix}))
        if f in ("Drums", "Audience"): steps.append(dict(do="plugin", on=b, slot=2, name="Peak Limit 1", set={"Limiter/Threshold": 0, "Limiter/Ceiling": round(clamp(x["activeRMS"] + 15, -30, 0), 1)}))
    batch("Group processing", steps)
def balance(p):
    have = [s["name"] for s in ctl(do="session")["strips"] if s["name"] in p["targets"] and s["kind"] in ("group", "aux")]
    for k in range(4):
        m = measure(have + [p["main"]], p); mix = m[p["main"]]["lufs"]; s = {x["name"]: x for x in ctl(do="session", on=have)["strips"]}; steps = []; worst = 0
        if k == 0 and mix < -70: sys.exit("The mix is silent.")
        for n, d in errors(p, m, have).items():
            if s[n]["fader"] == "off": continue
            want = clamp(s[n]["fader"] + d, -60, 10); worst = max(worst, abs(want - s[n]["fader"])); steps.append(dict(do="set", on=n, fader=round(want, 1)))
        # Targets are relative, so also keep the sum near -20 LUFS going into the LR fader.
        if worst < 0.4: break
        shift = -20 - mix if k == 0 else 0
        for x in steps: x["fader"] = round(clamp(x["fader"] + clamp(shift, -20, 6), -60, 10), 1)
        batch("Balance", steps)
    report(p)
def master(p):
    M = p["master"]; main = p["main"]; m = measure(main, dict(p), "pre")[main]; names = ["63", "125", "250", "500", "2k", "4k", "8k", "16k"]; freq = [63, 125, 250, 500, 2000, 4000, 8000, 16000]
    if any(x["slot"] == 1 and x["name"] == "Para 10" for x in ctl(do="session", on=main)["strips"][0].get("plugins", [])): batch("Clear master", [dict(do="plugin", on=main, slot=k, remove=True) for k in (1, 2, 3)]); m = measure(main, p, "pre")[main]
    auto = "Volume" in (ctl(do="session", on=main)["strips"][0].get("automated") or [])   # setting an automated fader shifts its whole line
    batch("Master", ([] if auto else [dict(do="set", on=main, fader=0)]) + [dict(do="plugin", on=main, slot=1, name="Para 10")]); fix = [0.0] * 8
    for _ in range(3):   # most of the way to the target curve, never more than 4 dB at any point
        o = measure(main, p, "pre")[main]["octavesVs1k"]; fix = [clamp(g + .6 * (M["tone"][n] - o[n]), -4, 4) if n in M["tone"] else 0 for n, g in zip(names, fix)]; s = {}
        for i, (f, g) in enumerate(zip(freq, fix), 1): s.update({f"Band {i}/Freq": f, f"Band {i}/Gain": round(g, 1), f"Band {i}/Q": .9})
        ctl(do="plugin", on=main, slot=1, set=s)
    m = measure(main, p, "pre")[main]
    batch("Master dynamics", [dict(do="plugin", on=main, slot=2, name="Bus Glue G", set={"Compressor/Threshold": round(clamp(m["activeRMS"] + 5, -30, 10), 1), "Compressor/Ratio": "2:1", "Compressor/Attack": "30", "Compressor/Release": "Auto", "Sidechain/Key Low Cut": 90}), dict(do="plugin", on=main, slot=3, name="Peak Limit 2", set={"Limiter/Threshold": 0, "Limiter/Ceiling": M["peak"] - .2})]); base = measure(main, p)[main]["lufs"]
    thr, ceil = 0.0, M["peak"] - .2
    for _ in range(6):
        x = measure(main, p)[main]; d = M["lufs"] - x["lufs"]; over = x["truePeak"] - M["peak"]
        if abs(d) < .15 and over <= .05: break
        thr = clamp(thr - d, -30, 0)
        if over > .05: ceil -= over + .05
        ctl(do="plugin", on=main, slot=3, set={"Limiter/Threshold": round(thr, 1), "Limiter/Ceiling": round(clamp(ceil, -12, 0), 1)})
    lost = -thr - (x["lufs"] - base); print(f"Limiter: driven {-thr:.1f} dB, taking off about {lost:.1f} dB on average.")
    if lost > 1.5 or x["lufs"] < M["lufs"] - .5: print("That is a lot of limiting. Find what peaks (measure the folders and compare peak with activeRMS) before mastering louder.")
    report(p)
def report(p):
    have = [s["name"] for s in ctl(do="session")["strips"] if s["name"] in p["targets"] and s["kind"] in ("group", "aux")]; m = measure(have + [p["main"]], p); x = m[p["main"]]
    print(f"Mix: {x['lufs']} LUFS, loudest 3 s {x['loudest3s']}, true peak {x['truePeak']} dBTP, correlation {x['stereoCorrelation']}"); print("Tone against 1 kHz:", "  ".join(f"{k} {x['octavesVs1k'][k]:+}" for k in ("63", "125", "250", "500", "2k", "4k", "8k", "16k")))
    e = errors(p, m, have)
    for n in have: print(f"  {n:14} target {p['targets'][n]:+6.1f}, needs {e.get(n, 0):+5.1f} LU" if n in e else f"  {n:14} silent")
def main():
    a = sys.argv[1:]
    if not a or a[0] not in ("guess", "map", "build", "balance", "master", "report"): sys.exit(__doc__)
    if a[0] == "guess": print(json.dumps({"from": 0, "to": ctl(do="status")["session"]["length"], "targets": {}, "tracks": {s["name"]: {"role": guess(s["name"]), **({"pan": -70 if s["name"].strip()[-1] == "L" else 70} if re.search(r" [LR]$", s["name"].strip()) else {})} for s in ctl(do="session", on="tracks")["strips"]}}, indent=1)); return
    if a[0] == "map":
        step = float(a[3]) if len(a) > 3 else 5; m = ctl(do="measure", on=a[4:] or "tracks", tap="clip", step=step, **{"from": float(a[1]), "to": float(a[2])})["strips"]; print("RMS dBFS every", step, "s from", a[1])
        for s in m: print(f"{s['strip'][:18]:18}", " ".join(f"{max(-99, v):4.0f}" for v in s["levels"]))
        return
    if len(a) != 2: sys.exit(f"mix.py {a[0]} PLAN")
    p = load(a[1]); {"build": build, "balance": balance, "master": master, "report": report}[a[0]](p)
if __name__ == "__main__": main()
