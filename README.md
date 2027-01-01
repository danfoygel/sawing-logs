# Sawing Logs

An iPhone app that records the night, finds the snoring, and shows it on one timeline with sleep stages from an Apple Watch and SpO2 and heart rate from a Wellue O2Ring.

**Not a medical device.** It shows what was recorded and doesn't diagnose anything. It is an early personal project: snore detection hasn't been validated.

## What it does

- Records all night with the phone locked, in 10-minute files that stay readable if the app is killed.
- Runs alongside a podcast or radio app, and keeps no audio until that has been quiet for 2 minutes. After 32 minutes it starts keeping audio anyway.
- Shows on the start screen whether an O2Ring is nearby, or connected to the iPhone by another app such as ViHealth. It can't tell whether the ring is on your finger or recording.
- Finds snoring after you tap Stop, using Apple's built-in sound classifier.
- Sums up the night in a grid with one square for every 5 minutes, colored by how much of that time was snoring.
- Shows how long you spent in each sleep stage and how much of it was snoring, with the Watch's breathing disturbances result, respiratory rate, heart rate variability and wrist temperature.
- Shows snoring, sleep stages, loudness, SpO2, heart rate, respiratory rate and heart rate variability on a shared time axis. Tap or drag across it to pick a moment, and play from there to the end of what's in view. Pinch to zoom in, then swipe to move; zoomed in, tap, or hold and then drag, to pick a moment.
- Turn the phone sideways on a night to put them all on one chart. Each line is stretched to its own scale, a button for each turns it on or off, and the buttons show the readings at the moment you picked.
- Shades the timeline red where the ring's SpO2 fell 4 or more points at least 10 times in a row, at a steady 16 to 30 seconds apart. That describes the readings, not their cause.
- Lists every snoring episode with its waveform, colored by confidence, to play, find on the timeline or hide. Sorts them by time, duration, confidence or loudness, and marks those with a steady rhythm.
- Marks every gap in the recording, with a reason if one is known.
- Shares a whole night as one zip: audio, logs, results and Health readings, to [analyze on a computer](#analyze-a-night-on-a-computer).
- Estimates its own accuracy with a listening check: a list of short clips with their waveforms and confidence, to mark as snoring or not. The confidence needed to count as snoring is set there.

## Privacy

Everything stays on the phone unless you share a night, copy it to your Mac or send a bug report yourself. The app has no analytics or cloud sync, and its recordings are excluded from device backups. Only Debug builds have any network code, for [bug reports](#bug-reports). It reads Health data and never writes any. Debug builds keep a copy of each night's readings in the app's cache, for [copying to the Mac](#analyze-a-night-on-a-computer); it isn't backed up, and goes when the night is deleted. It uses Bluetooth only to look for the ring, and never connects to it. A bedroom recording can pick up other people, so tell anyone who shares the room.

## Build

Needs Xcode 27.2, iOS 27.2 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

1. To run on an iPhone, create `Local.xcconfig` with your own `BUNDLE_PREFIX` and `DEVELOPMENT_TEAM`. Git ignores it.
2. Run `xcodegen generate`, then open `SawingLogs.xcodeproj`.

The project uses a private package, [BugFiler](https://github.com/danfoygel/bugfiler), so building it in any configuration needs git access to that repository. Without that, remove it from `project.yml` along with the "Bug reports" script, delete `SawingLogs/BugReports.swift`, and remove `.modifier(BugReportsRoot(…))` and the `.reportsBugs()` lines.

SpO2 and heart rate are read from the overnight series that the ViHealth app saves to Apple Health. Everything else works without a ring.

Sleep stages, respiratory rate, breathing disturbances, heart rate variability and wrist temperature are read from what Apple Watch saves to Apple Health when it's worn to bed with sleep tracking on. They appear after the Watch has synced, which can be some time after waking up. Breathing disturbances needs a Series 9, Ultra 2, SE 3 or later. Wrist temperature is compared with the average of the 30 days before, once there are 5 nights. The Watch's heart rate and SpO2 are used only on nights with none from the ring, because it measures them far less often.

## Analyze a night on a computer

With a Debug build on an iPhone paired with the Mac, this copies every night to `~/Dev/sawing-logs-nights`, with nothing to tap:

```bash
scripts/pull-nights.py
```

It opens the app to save fresh Health readings, which needs the iPhone unlocked. When it's locked, you get the ones saved last, or add `--wait 30` to wait up to 30 minutes for it to be unlocked. Nights deleted on the iPhone stay on the Mac until you delete them there.

Then `scripts/analyze-night.py FOLDER` counts drops in SpO2 and measures how sound, SpO2 and heart rate move together, for each half hour. It needs Python with numpy and scipy.

With any build, tap **Prepare to share** at the bottom of a night, then **Share night**, and AirDrop the zip to the Mac.

Either way, keep the files out of this repository: they're bedroom audio and health data. Each night has:

| File | What it holds |
|---|---|
| `health.json` | SpO2, heart rate and the rest of the Health data shown for the night, from the ring and the Watch. `ring` or `watch` is missing if Health couldn't be read. |
| `part-….aac` | The audio, in 10-minute files |
| `chunks.jsonl` | When each audio file starts |
| `part-….windows.json` | Snoring confidence, other sounds and loudness for every 3-second window, with its offset in seconds from the start of that file |
| `events.jsonl` | The night's log |
| `review.json`, `hidden.json` | Your listening check and hidden episodes, if any |

Dates in `health.json`, `chunks.jsonl` and `events.jsonl` are in milliseconds since 1970. The ring keeps its own clock, so its readings can be offset from the audio. Copying the night's folder with Finder over a cable also works, but leaves out `health.json`.

## Bug reports

Debug builds have a ladybug button on every screen. It opens a form with a picture of the screen, and files what's sent as an issue in the private `danfoygel/sawing-logs-bugs`. Release builds, so the App Store, TestFlight and ad hoc builds, have no button, token or BugFiler code.

- **What a report carries:** what you write, the pictures, the app and iOS versions, the iPhone model, and a few settings and counts. It never adds recordings or Health readings, but a picture of a night shows that night's results, so remove it or cross them out if you'd rather not send them.
- **In the code:** `SawingLogs/BugReports.swift`. A new screen gets `.reportsBugs()` next to its `navigationTitle`.
- **The token:** a fine-grained GitHub token for `danfoygel/sawing-logs-bugs` only, with **Issues: Read and write**. Store it once in the Mac's keychain, and `scripts/bug-reports-build.sh` puts it in Debug builds. Without it the app still builds, and reports wait on the iPhone.

```bash
security add-generic-password -U -a "$USER" -s sawing-logs-bug-reports -w
```
