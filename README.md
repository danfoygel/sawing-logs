# Sawing Logs

An iPhone app that records the night, finds the snoring, and shows it on one timeline with SpO2 and heart rate from a Wellue O2Ring.

**Not a medical device.** It shows what was recorded and doesn't diagnose anything. It is an early personal project: snore detection hasn't been validated.

## What it does

- Records all night with the phone locked, in 10-minute files that stay readable if the app is killed.
- Runs alongside a podcast or radio app, and keeps no audio until that has been quiet for 2 minutes. After 45 minutes it starts keeping audio anyway.
- Finds snoring after you tap Stop, using Apple's built-in sound classifier.
- Shows snoring, loudness, SpO2 and heart rate on a shared time axis. Drag across it to pick a moment and play it.
- Marks every gap in the recording, with a reason if one is known.
- Estimates its own accuracy with a blind listening check.

## Privacy

Everything stays on the phone unless you share a night yourself. The app has no network code, analytics or cloud sync, and its recordings are excluded from device backups. It reads Health data and never writes any. A bedroom recording can pick up other people, so tell anyone who shares the room.

## Build

Needs Xcode 27.2, iOS 27.2 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

1. To run on an iPhone, create `Local.xcconfig` with your own `BUNDLE_PREFIX` and `DEVELOPMENT_TEAM`. Git ignores it.
2. Run `xcodegen generate`, then open `SawingLogs.xcodeproj`.

SpO2 and heart rate are read from the overnight series that the ViHealth app saves to Apple Health. Everything else works without a ring.
