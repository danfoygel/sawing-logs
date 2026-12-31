# Sawing Logs

An iPhone app that records the night, finds the snoring, and shows it on one timeline with SpO2 and heart rate from a Wellue O2Ring.

**Not a medical device.** It shows what was recorded and doesn't diagnose anything. It is an early personal project: snore detection hasn't been validated.

## What it does

- Records all night with the phone locked, in 10-minute files that stay readable if the app is killed.
- Runs alongside a podcast or radio app, and keeps no audio until that has been quiet for 2 minutes. After 32 minutes it starts keeping audio anyway.
- Shows on the start screen whether an O2Ring is nearby, or connected to the iPhone by another app such as ViHealth. It can't tell whether the ring is on your finger or recording.
- Finds snoring after you tap Stop, using Apple's built-in sound classifier.
- Sums up the night in a grid with one square for every 5 minutes, colored by how much of that time was snoring.
- Shows snoring, loudness, SpO2 and heart rate on a shared time axis. Drag across it to pick a moment and play it.
- Lists every snoring episode with its waveform, colored by confidence, to play, find on the timeline or hide. Sorts them by time, duration, confidence or loudness, and marks those with a steady rhythm.
- Marks every gap in the recording, with a reason if one is known.
- Estimates its own accuracy with a listening check: a list of short clips with their waveforms and confidence, to mark as snoring or not. The confidence needed to count as snoring is set there.

## Privacy

Everything stays on the phone unless you share a night or send a bug report yourself. The app has no analytics or cloud sync, and its recordings are excluded from device backups. Only Debug builds have any network code, for [bug reports](#bug-reports). It reads Health data and never writes any. It uses Bluetooth only to look for the ring, and never connects to it. A bedroom recording can pick up other people, so tell anyone who shares the room.

## Build

Needs Xcode 27.2, iOS 27.2 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

1. To run on an iPhone, create `Local.xcconfig` with your own `BUNDLE_PREFIX` and `DEVELOPMENT_TEAM`. Git ignores it.
2. Run `xcodegen generate`, then open `SawingLogs.xcodeproj`.

The project uses a private package, [BugFiler](https://github.com/danfoygel/bugfiler), so building it in any configuration needs git access to that repository. Without that, remove it from `project.yml` along with the "Bug reports" script, delete `SawingLogs/BugReports.swift`, and remove `.modifier(BugReportsRoot(…))` and the `.reportsBugs()` lines.

SpO2 and heart rate are read from the overnight series that the ViHealth app saves to Apple Health. Everything else works without a ring.

## Bug reports

Debug builds have a ladybug button on every screen. It opens a form with a picture of the screen, and files what's sent as an issue in the private `danfoygel/sawing-logs-bugs`. Release builds, so the App Store, TestFlight and ad hoc builds, have no button, token or BugFiler code.

- **What a report carries:** what you write, the pictures, the app and iOS versions, the iPhone model, and a few settings and counts. It never adds recordings or Health readings, but a picture of a night shows that night's results, so remove it or cross them out if you'd rather not send them.
- **In the code:** `SawingLogs/BugReports.swift`. A new screen gets `.reportsBugs()` next to its `navigationTitle`.
- **The token:** a fine-grained GitHub token for `danfoygel/sawing-logs-bugs` only, with **Issues: Read and write**. Store it once in the Mac's keychain, and `scripts/bug-reports-build.sh` puts it in Debug builds. Without it the app still builds, and reports wait on the iPhone.

```bash
security add-generic-password -U -a "$USER" -s sawing-logs-bug-reports -w
```
