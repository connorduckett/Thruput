<img src="docs/logo.svg" width="96" alt="">

# Thruput

A multitrack recorder and mixer for macOS, built for live sound. Record up to 128 channels from the console, then switch to Virtual Playback and send every channel back to it to practise the mix.

![Mix page](docs/mix.jpg)

## Install

1. Download **Thruput.zip** from the [latest release](https://github.com/connorduckett/Thruput/releases/latest) and unzip it.
2. Drag **Thruput** to your Applications folder.
3. Open it. The first time, macOS says it can't check the app, because Thruput isn't notarized by Apple. Go to **System Settings > Privacy & Security**, scroll down, and click **Open Anyway**. You only do this once.
4. Allow microphone access when asked. macOS uses that one permission for every audio input, including consoles and interfaces.

Needs macOS 14 or later. Runs on Apple silicon and Intel.

**Updates:** open **Settings** and click **Check for Updates**. If there is a new version, **Update** downloads it, replaces the app and reopens it. macOS may ask for microphone access again afterwards.

## The two modes

The switch at the top left changes what Thruput does with the audio device.

- **Recording:** armed tracks record from their inputs. The mix plays through the LR faders.
- **Virtual Playback:** each track plays straight out of its own output, back into the console, at the level it was recorded. Faders and pans in Thruput don't affect it; mutes and solos do. The LR mix is held back so it can't land on the console's channels. Settings has an option to send the signal after trim and plugins instead.

Track 1 records from input 1 and returns on output 1, and so on. Click the box at the top of a strip to change either one.

## Pages

- **Mix** (Command-1): faders, inserts, sends, pans and meters. **Faders only** hides the inserts and sends.
- **Edit** (Command-2): waveforms and automation on a timeline. Move, trim, split, fade and duplicate clips. **Link clips** keeps a multitrack take in sync by editing it as one. Double-click a clip for exact fades, crossfades and gain.
- **Colors** follow the grouping: a folder and its tracks share one, and other tracks go by name. Right-click a strip and choose **Color** to pick your own.
- **Clip list:** click **Clips** at the top right (or press Command-3) to see every clip down the right side. See below.
- **Settings** (Command-comma): audio device, recording format, playback options and updates.

![Edit page](docs/edit.jpg)

## Clip list

![Clip list](docs/clip-list.png)

Every separate piece of audio counts as a clip, so a vocal cut in three is three clips. The list has two parts: clips that aren't on a track, and clips that are.

- **Add audio without making a track:** click **+ Audio**, or drop files on the list.
- **Use a clip:** drag it onto a track on the Edit page, or below the tracks to make a new one. A clip that is already on a track is copied.
- **Delete a clip** from a track and it stays in the list, so you can bring it back. Right-click to rename it, find its file or remove it from the list. Audio files are never deleted.

## Click, count-off and tempo

![Tempo lane and click](docs/click.png)

The **metronome** beside the transport turns the click on. The first time, it adds a Click channel, which has a fader, pan, sends and an output like any other, so it can go to headphones only. The click never ends up in an exported mix.

- **Tempo:** drag the number up or down, click it to type, or tap **T** along with the music. While a song plays and has one tempo, tapping also lines the beat up.
- **Click and Count-Off** (Command-K, or right-click the metronome): pick one of seven sounds or import your own, add clicks between beats, and choose a count-off before recording, before playing, or both.
- **Tempo changes:** the lane under the timeline shows bars, beats and every tempo. Double-click it to add a change, drag one to move it, Option-click to delete it. Right-click one to set beats per bar or make it glide to the next.
- **Follow the song:** in the same window, pick what to listen to and Thruput maps the click to the playing, tempo changes included. A recorded click works best, then drums. If it picks half or double time, tap the tempo first. If the accent is on the wrong beat, press **Move Beat 1**.

## Record modes

Right-click the record button to choose.

- **Normal:** record starts a take and stops it.
- **Quick Punch:** arm the tracks, press play, then press record to drop in and again to drop out, as often as you like. Each punch lands on top of what was there. The audio around a punch is kept, so you can drag its edges out later. If you never punch, nothing is kept.

## Separate a song into stems

Right-click a finished song, on its clip, its track or in the clip list, and choose **Separate into Stems**. Pick how far to go: vocals and music, or any of lead vocal, BGVs, drums, bass and everything else. The stems arrive on new tracks in a folder, lined up with the original, which is muted. Added together they equal the original exactly.

- It runs on your Mac; nothing is uploaded. Expect about 10 seconds of work for each 100 seconds of music on an Apple silicon Mac, longer on Intel.
- Guitars, keys and strings stay together, and the drum kit stays one stem.
- Lead and BGVs are told apart by where they sit: the lead in the middle, BGVs to the sides. Some of each is left in the other.
- Up to 20 minutes at a time. Longer recordings need splitting into songs first.

The separation model is [Demucs](https://github.com/adefossez/demucs) by Meta Platforms, under the MIT license in [Models](Models/LICENSE-Demucs.txt).

## Tracks, auxes and folders

A new session is blank apart from one LR fader. Click **+ Add** (or press Command-T) and type how many you want of each kind: mono tracks, stereo tracks, auxes, group folders, DCA folders and LR faders. To start from existing recordings, drag audio files into the window.

| Type | What it's for |
|---|---|
| Track | Mono or stereo recording and playback |
| Aux | A destination for sends, such as a reverb |
| Group folder | Audio from everything inside it passes through, so you can process it together |
| DCA folder | A fader, mute and solo for everything inside it, with no audio of its own |
| LR fader | A stereo output. Add more than one for separate mixes |

Drag strips onto a folder to put them in. Every strip except a DCA has two banks of four insert slots, A and B. Click **A** or **B** above the slots to switch every strip at once; a dot marks a bank that has plugins in it. Sound goes through A, then B. **Settings > Display** can show both banks together. Tracks, auxes and groups also have 10 sends, before or after the fader, to any aux or group.

**Moving plugins and sends:** drag a plugin up, down or to another strip to move it. Hold **Option** while you drag to copy it with all its settings. To move one to the other bank, drag it over that bank's button first. Sends work the same way, except that dragging along a send sets its level, so pull it up or down out of its slot first.

## Automation

Volume, pan, mute, send levels, plugin controls and plugin bypass can all change over time, on every kind of strip.

**Write it live.** Pick a mode from the **Auto** button on a strip, or for several strips from the **Automation** menu. Then play, and move the controls.

| Mode | What it does |
|---|---|
| Off | Ignores automation |
| Read | Plays it back (the default) |
| Touch | Writes while you hold a control, then returns to what was there |
| Latch | Writes from your first move until you stop |
| Write | Overwrites everything it plays over, then switches to Touch |

One undo removes a whole pass.

**Draw it.** On the Edit page, click **Automation** on a track and choose what to show. Click to add a point, drag to move it, Option-click to delete it, and Command-drag to draw freehand.

**Delete it.** Drag across an automation line to highlight part of it, on one track or several, then press Delete. Hold Shift to start on top of a point. To remove everything, right-click a track and choose **Clear Automation**. With several tracks selected it clears them all. To select every track on the Edit page, click one track name, then press Command-A.

Moving an automated fader, pan, send or knob outside a writing pass raises or lowers its whole line, so you can rebalance without losing the moves. Right-click a plugin control to show or clear its automation. Names turn green when a control is automated.
## Fix Drum Timing

Finds the hits on every drum mic, works out the beat, then cuts and moves the drums onto it with short crossfades. Every mic moves together, so phase between them is kept.

1. Select the drum tracks and choose **Edit > Fix Drum Timing** (Command-8). Thruput suggests the drum tracks if nothing is selected.
2. Pick the note to snap to, from quarter notes to 1/32, with triplets.
3. Choose where the beat comes from: a steady tempo, a tempo that follows the drummer, or a click track.
4. Check the lines on the Edit page. Orange hits will move, green ones are already in time, and grey ones aren't near the grid.
5. Click **Fix Timing**. One undo puts it all back, and changing a setting starts again from the original playing.

It is set to sound natural: hits move 80% of the way, hits already within 8 ms stay put, and fills and grace notes move with the hits around them. Against a click it keeps how far ahead of or behind it the drummer plays. Work on one song at a time, and listen to the result. Other open mics still hear the drums at their old timing.

![Drum timing](docs/drums.jpg)

## Working with Claude

[Claude Code](https://claude.com/claude-code) can work in your open session: create it, import audio from a folder you name, build a mix, act on your notes, fix drum timing and export.

1. In Thruput, turn on **Settings > Claude > Let Claude work in Thruput**. It is off until you do.
2. Open Claude Code in a copy of this repository, or copy `.claude/skills/thruput` to `~/.claude/skills` to use it anywhere.
3. Ask for what you want, such as "Make a session from the 9:30 recording and mix the second song", then give notes such as "snare up a little, less reverb on the choir".

Claude measures levels, loudness and tone, but it can't hear the mix, so your notes matter. Changes to a session can be undone. It can't start a recording. Only programs running under your own Mac account can use this, but that means any of them, so turn it off if you don't need it. `Thruput ctl help` lists the commands.

## Options

The **Options** button beside **+ Add** holds quick settings:

- **When playback stops:** leave the playhead where it stopped, so the next play carries on from there, or go back to where it started playing, so you can hear the same part again. If you move the playhead while it plays, that becomes the new starting point. Recording works the same way.
- **While playing:** scroll the Edit page with the playhead.

## Shortcuts

| Key | Action |
|---|---|
| Space | Play or stop |
| Command-R | Record |
| Return | Back to the start |
| L | Loop |
| M | Add a marker (or right-click the timeline) |
| K | Click on or off |
| T | Tap the tempo |
| Command-K | Click and count-off window |
| , and . | Previous and next marker |
| Command-= | Switch between Mix and Edit |
| Command-E, Command-D | Split at the playhead, duplicate |
| Click near the beginning or end of a clip | Highlight that end |
| Option-drag over clips | Highlight a range, including the ends inside it |
| F | Add a 1 second fade to the highlighted end, or to both ends of the selected clips |
| Delete | Remove the fade on a highlighted end, or delete the selected clips |
| Double-click a clip, or Command-F | Fades and clip gain window |
| Drag the small fader on a clip | Clip gain, 0.1 dB at a time. Hold Command for finer, or Shift to move every selected clip |
| Double-click that fader | Clip gain back to 0 dB |
| Command-T | Add channels |
| Command-8 | Fix Drum Timing |
| Drag a plugin or send | Move it to another slot or strip |
| Option-drag a plugin or send | Copy it with its settings |
| Option-click R, I, S or M | Change every track at once |
| Double-click a fader or knob | Reset it |
| Command-drag | Fine adjustment |
| Command-click an insert | Bypass it |

## Plugins

Thruput has 70 built-in plugins that work on every track, aux, group and LR fader. They are original designs that cover the same jobs as well-known tools. They aren't copies and won't sound identical. You can search by either name. Third-party plugins (AU, VST) aren't supported.

![Dynamic EQ](docs/plugin.jpg)

Two plugin windows can be open side by side; opening a third closes the one opened first. Compressors, gates and limiters show their curve with a threshold line you can drag, and most other plugins show what they are doing to the sound.

### EQ

| Plugin | Similar to | What it does |
|---|---|---|
| Float 6 Dynamic EQ | F6 Floating-Band Dynamic EQ | Six floating bands, each a full parametric EQ with its own threshold and range. |
| Para 10 | Q10 Equalizer | Ten-band parametric for detailed or surgical work. |
| Heritage EQ | Renaissance Equalizer | Six smooth bands with drag-to-shape display. |
| Stage EQ 4 | eMo Q4 Equalizer | Four-band paragraphic EQ with cut filters. Zero latency. |
| Linear EQ | Linear Phase EQ | Six bands with no phase shift, for buses and masters. |
| Stage Filter | eMo F2 Filter | High-pass and low-pass, up to 48 dB/oct. |
| Passive Tube EQ | PuigTec EQs | Program EQ with simultaneous low boost and cut, plus a mid-range section. |
| Console EQ 73 | V-EQ3 (1066/1073) | Three-band British console EQ with transformer drive. |
| Console EQ 81 | V-EQ4 (1081) | Four-band British console EQ with Hi-Q mids and transformer drive. |

### Channel

| Plugin | Similar to | What it does |
|---|---|---|
| Track Strip | AudioTrack | Four-band EQ, compressor and gate in one window. |
| Heritage Channel | Renaissance Channel | Full channel strip with EQ, gate, compressor, limiter and external key. |

### Multiband

| Plugin | Similar to | What it does |
|---|---|---|
| Multi Dynamics 6 | C6 Multiband Compressor | Four crossover bands plus two floating bands, with external key. |
| Multi Dynamics 4 | C4 Multiband Compressor | Four bands of compression, expansion and dynamic EQ. |
| Linear Multi Dynamics | Linear Phase Multiband Compressor | Five bands split by linear-phase crossovers. |

### Dynamics

| Plugin | Similar to | What it does |
|---|---|---|
| Bus Glue G | SSL G-Master Buss Compressor | Console-style stereo bus compressor. |
| Source Expander | PSE Primary Source Expander | Lowers stage bleed around a vocal or instrument. Key it from the band to duck when the stage is loud. |
| Level Rider | Vocal Rider | Rides a vocal to a target level. Key it from the music bus to stay on top of the mix. |
| Dyn One | C1 Compressor | Compressor and gate with a filtered key. |
| Heritage Comp | Renaissance Compressor | Opto or electro behaviour with automatic release. |
| String Comp | Renaissance Axx | Three-control compressor for guitars and other strings. |
| Voice Comp | Renaissance Vox | One-fader vocal compression with a gentle gate and limiter. |
| Hybrid Comp | H-Comp Hybrid Compressor | Transistor, tube and opto flavours with punch and parallel mix. |
| Diode Comp 54 | V-Comp (2254) | Diode-bridge style compressor with transformer warmth. |
| Two Level | MV2 | Raise quiet detail and hold back peaks with two controls. |
| Quad Level | MaxxVolume | Gate, low-level lift, leveler and high-level compression together. |
| De-Ess Classic | DeEsser | Straightforward sibilance control. |
| De-Ess Heritage | Renaissance DeEsser | Phase-matched split or wideband de-essing. |
| De-Ess Adaptive | Sibilance | Tracks sibilance relative to the voice, so it works the same at any level. |
| Transient Shaper | Smack Attack | Shape attack and sustain of drums and percussion. |
| One Pump | OneKnob Pumper | Rhythmic ducking from tempo, or from an external key. |

### Limiter

| Plugin | Similar to | What it does |
|---|---|---|
| Peak Limit 1 | L1 Ultramaximizer | Look-ahead peak limiter with output quantising. |
| Peak Limit 2 | L2 Ultramaximizer | Brick-wall limiter with automatic release control. |
| Multi Limit | L3 Ultramaximizer | Five-band peak limiter with a final brick wall. |
| Multi Limit LL | L3-LL Ultramaximizer | The same limiter with a short look-ahead for live use. |

### Harmonics

| Plugin | Similar to | What it does |
|---|---|---|
| Psycho Bass | MaxxBass | Creates upper harmonics so bass is heard on small speakers. |
| Heritage Bass | Renaissance Bass | Simple, rich low-end enhancement. |
| Sub Air | LoAir | Adds an octave below existing low end. |
| Deep Sub | Submarine | Two sub generators, one and two octaves down. |
| Band Exciter | Vitamin Sonic Enhancer | Five-band harmonic enhancer blended with the direct signal. |
| One Drive | OneKnob Driver | From light overdrive to full distortion. |
| Tone Warmth | Greg Wells ToneCentric | Tube-style harmonics with gentle tone shaping. |
| Retro Lo-Fi | Retro Fi | Drive, noise, wobble, bandwidth and bit reduction. |

### Guitar

| Plugin | Similar to | What it does |
|---|---|---|
| Amp Room | GTR3 Amps | Guitar and bass amps with cabinets, gate and room. |
| Quick Amps | Voltage Amps | Seven amps with only the controls you need. |
| Stomp Board | GTR3 Stomps | Compressor, auto-wah, overdrive, phaser, chorus, tremolo and delay. |

### Suites

| Plugin | Similar to | What it does |
|---|---|---|
| Acoustic Suite | CLA Unplugged | One page of treatment for acoustic instruments and vocals. |
| Drum Suite | Eddie Kramer Drum Channel | One page of treatment for drums. |
| Keys Suite | Greg Wells PianoCentric | One page of treatment for piano and keys. |

### Reverb

| Plugin | Similar to | What it does |
|---|---|---|
| Heritage Verb | Renaissance Reverb | Twelve smooth algorithmic spaces. |
| Room Verb | TrueVerb | Room size and source distance set the balance of direct, early and tail. |
| Impulse Verb | IR-L Convolution Reverb | Convolution reverb. Use a built-in space or load your own impulse response. |
| Spring Verb | Magma Springs | Seven spring tanks. |
| Lo-Fi Space | Lofi Space | Worn-out reverb and delay. |

### Delay

| Plugin | Similar to | What it does |
|---|---|---|
| Hybrid Delay | H-Delay Hybrid Delay | From slap to ping-pong, with filters, modulation and analog color. |
| Tap Delay 6 | SuperTap | Six taps with their own time, level, pan and tone. |

### Modulation

| Plugin | Similar to | What it does |
|---|---|---|
| Quad Doubler | Doubler | Up to four detuned, delayed voices around the original. |
| Flyby | Doppler | Moves the source past the listener with pitch, level and pan. |
| Riddle | Enigma | Swept notches inside a short feedback delay. |
| Motion Filter | MetaFilter | Resonant filter with LFO, envelope and delay. |
| Tape Flanger | MetaFlanger | Tape flanging, phasing and chorus. |
| Mod Trio | MondoMod | Amplitude, frequency and rotation modulation. |

### Pitch

| Plugin | Similar to | What it does |
|---|---|---|
| Harmonizer | UltraPitch | Three pitch-shifted voices. |
| Vocal Tune | Waves Tune Real-Time | Real-time pitch correction to a key and scale. Low Amount and slow Speed stay natural. |

### Stereo

| Plugin | Similar to | What it does |
|---|---|---|
| Stereo Field | S1 Stereo Imager | Width, asymmetry, rotation and bass width. |
| Stereo Maker | PS22 Stereo Maker | Creates width from mono. Folds back to the original in mono. |

### Utility

| Plugin | Similar to | What it does |
|---|---|---|
| Stereo Analyzer | PAZ Analyzer | Spectrum, stereo position, peak, RMS and correlation. |
| VU | VU Meter | Average level meter with adjustable headroom. |
| Tuner | GTR3 Tuner | Chromatic tuner. |
| Key Finder | Key Detector | Estimates the musical key of whatever is playing. |
| Signal Generator | eMo Generator | Sine, pink noise, white noise and sweep for system checks. |

## Good to know

- Sessions are folders: a `.thruput` file plus an `Audio` folder of ordinary WAV files.
- If the app or the Mac stops during a take, the audio up to that moment is recovered the next time you open the session.
- Automation stays where it is on the timeline. Moving a clip doesn't move the automation under it.
- In Virtual Playback, automation isn't written, and it doesn't change what goes back to the console unless you send the processed signal, where plugin automation applies.
- Before relying on it for a service or show, test your own interface at your full channel count.

## Building it

You need the Xcode Command Line Tools. No other dependencies.

```bash
scripts/build-app.sh --fast --install
```

`scripts/test.sh` checks the audio engine. `scripts/check-app.sh` drives the real app through loopback audio devices. `scripts/release.sh 1.2.0 "What changed"` publishes an update.

## Trademarks

Thruput isn't affiliated with or endorsed by Waves Audio, Solid State Logic, Avid or any other company. Product names in the "Similar to" columns belong to their owners and are there only to help you find what you need.
