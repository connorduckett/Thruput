---
name: thruput
description: Work in the Thruput app on this Mac. Use when asked to create or open a Thruput session, import multitracks from a folder, add tracks/auxes/groups, set plugins or automation, mix or master the tracks, act on mix notes, fix drum timing (Beat Detective style), or export.
---

# Working in Thruput

Thruput takes one JSON command at a time:

```bash
/Applications/Thruput.app/Contents/MacOS/Thruput ctl '{"do":"status"}'
```

- `ctl help` lists every command. Read it once per session; it is the reference.
- If it isn't listening, ask the person to open Thruput and turn on **Settings > Claude > Let Claude work in Thruput**. Never switch it on for them.
- Thruput can't be told to record from here, and refuses edits while it records. Leave it alone during a service.
- Every edit is an undo step named "Claude: …". Use `batch` so one request is one undo. `undo` only what you did: check `lastEdit` in `status`.
- Look before you change: `session` first, `"full":true` for plugin settings.
- Don't replace the open session without saying so: `new` and `open` save and close it.

## Finding and importing audio

Give `find` the path as the person typed it. A folder shown in Finder as `12/20/26` is one folder, and `find` works that out. If several match, or a service has more than one (such as 9:30 and 11:00), ask which.

Imports copy into the session; originals are only read. A whole service is long and large, so import just the song with `from` and `to`. To find it, use the plan or running times if you have them, then `measure` a few files (`paths`, with `step` 10) and look for the click, the first instrument and the lead. Check free space on the session's disk before a big import.

## Fixing drum timing

1. `drums` without `apply` only reports: hits, BPM, how far off they are, and the loosest moments. Give `on` every drum mic, including overheads, so they all move together.
2. Pick `grid` from what was asked ("1/16", "1/8", "1/8 triplet"…). Otherwise use the smallest note actually played.
3. `tempo`: a click track's name if there is one, `steady` for a band on a click without one, `follow` for a band that drifts. `bpm` settles half or double time.
4. Defaults stay natural: strength 80, hits within 8 ms left alone, and `pocket` keeps how far the drummer sits ahead of or behind the click. Tighter means strength 90 to 100 and `leave` 3. If it sounds chopped or stiff, lower strength before anything else.
5. Work a song at a time. A range with two tempos gives a bad grid. If `offGrid` is high or the BPM looks wrong, fix that before applying.
6. Apply before mixing if you can. Running it again starts from the original playing, not the last fix. Say how much moved, and suggest listening to the loosest spots.

Bleed matters: other open mics still hold the drums at the old timing. If they are loud there, moves over about 20 ms can flam. Say so.

## Click and tempo

1. `tempo` shows the map. To match a click to a song, use `"follow"` with a recorded click track if there is one, else the kick and snare tracks. A click is accurate to about a millisecond; drums to roughly 10 to 20, and worse where they rest.
2. Give `bpm` a rough tempo if you know it. Without it, songs in 6/8 or with busy drums can come out at half, double or a dotted beat. Set `beats` for the bar, and `from`/`to` for one song in a longer session.
3. Check `slowest` and `fastest`. A steady song should come back as one tempo or a few very close ones. If it doesn't, the pulse is wrong: try another `bpm` or source.
4. Beat 1 is a guess from the kick. Ask the person to listen, and use `shift` to move it.
5. `click` sets the sound, subdivision and count-off. The click is left out of exported mixes.

## Mixing

If the person has their own mixing skill or playbook installed, read it first. Its taste, targets and lessons win over the numbers here. Its tools for other DAWs don't apply; its decisions do.

`scripts/mix.py` (beside this file) does the arithmetic. Run it with no arguments for usage.

1. **Who is what.** `mix.py guess > plan.json`, then correct the roles. Who sings lead is not guessable from a color: if it isn't clear, ask. Reference mixes, click, guide, talkback and speech mics are `mute`.
   Recordings often come from a template, so a channel can hold nothing but room and PA bleed. If an open mic only follows the band (choir mics above all), ask whether anyone was on it before mixing it in. Muting a folder doesn't stop its tracks' reverb sends: mute the tracks.
2. **Who plays when.** `mix.py map 0 240 5`. Open mics that nobody is using are the most audible fault in a live mix, so give choir, backing vocal and orchestra mics `"active": [[12, 58.5], [80, 140]]` in the plan. A mic 8 dB or more under the lead during a solo is bleed. Leave drums whole: no gates, no short clips. Audience mics are for the intro and the applause.
3. **Build, balance, master:** `mix.py build plan.json`, then `balance`, then `master`. The plan takes `from`/`to`, `targets` (LU against the mix), `master` (`lufs`, `peak`, `tone`), and per track `level`, `pan`, `folder` and `sends`. Defaults: -11.5 LUFS, -1 dBTP.
4. **Ride it.** Use `automation` on volume for solos, quiet verses and endings. Keep the song's rise; don't flatten it.
5. **Check.** `mix.py report plan.json`. If the limiter works hard, find the folder that peaks and fix it there.
6. **Deliver.** `export` to a new file name, and leave the session saved.

You can measure but not hear. Say plainly that the mix was checked by meters and not by ear, and ask for notes.

## Acting on notes

Change what the note names and nothing else, as one `batch` named after it. Never rerun `build`, and don't rerun `balance` after hand changes: it would undo them. After level changes run only `master`, or adjust its limiter.

| Note | Start with |
|---|---|
| "X up / down" | `faderBy` 1.5 to 2 (a little 1, a lot 3 or 4). For part of a song, use volume automation |
| Buried | first lower what covers it, by 1 to 2 dB at 1 to 4 kHz, then raise it |
| Harsh | -2 to -3 dB around 2.5 to 4 kHz, or more de-essing for S sounds |
| Muddy, boxy | -2 to -3 dB at 250 to 400 Hz on the part, not the whole mix |
| Thin | lower the low cut, add 1 to 2 dB at 150 to 250 Hz |
| Dull | high shelf +1.5 to 2 dB from 8 kHz |
| Too wet, far away | sends down 3 dB |
| Hearing the room or bleed | tighten that mic's `keep` spans, with long fades |
| Pumping | raise the folder compressor's threshold, or drive the limiter less |
| Drums sound edited | undo the timing fix and use less strength |

Measure before and after, and report each note with what changed: "Snare up 2 dB; the mix is still -11.5 LUFS." If two notes conflict or one is unclear, ask.
