# Sawing Logs's notes for bugflow

bugflow (github.com/danfoygel/bugflow) triages bug reports, fixes approved ones and reviews PRs. Each `##` section
below goes into one of its prompts, read from main; `.github/bugflow.json` has the values. There's no CLAUDE.md:
`README.md` and the code are the source for how the app works.

## About

Sawing Logs is Dan's personal iPhone app (SwiftUI, Swift 6, no third-party code but BugFiler, in Debug builds only). It
records the night, finds snoring with Apple's sound classifier after Stop, and shows it beside SpO2 and heart rate read
from Apple Health. This code repo is public. Reports are issues in the private danfoygel/sawing-logs-bugs, filed from
Debug builds' bug button or by hand, plus the weekly audit's here, labeled `audit`. The fixer writes the PRs; Dan, or
the risk check, merges them.

## Triage

- Missing or cut-off audio, gaps, other audio stopping: `Recorder.swift`, `AudioGate.swift`, `Coverage.swift`. The
  night's log (its Log screen, or `events.jsonl`) usually says why: ask for the lines around the time.
- Snoring missed or wrongly found: `Analyzer.swift` (the classifier's raw windows) or `Detection.swift` (turning them
  into episodes)? The threshold slider changes only the second.
- Missing ring readings: `HealthReader.swift`. Only ViHealth's overnight series count, and Health never says whether
  reading was refused.
- Not bugs: nothing kept while other audio plays (until it's been quiet for 2 minutes, or 32 minutes pass), the
  recording ending when the app is swiped away, loudness being uncalibrated.
- A combined score, naming a condition, or smoothing or filling in readings goes against what the app is: say so, and
  leave the call to Dan.
- An `audit` issue comes from reading the code, not running it: check the finding against main before planning, and
  leave its `<!-- audit-id: … -->` marker alone.

## Review

- Not a medical device: show what was recorded, and never diagnose, score or label an event as a condition.
- Never alter readings: no smoothing, averaging or gap filling. A thinned chart keeps the lows and highs and says so.
- Missing audio must show as a gap, never as a quiet night.
- Local only: no network code (except BugFiler's bug reports, in Debug builds only), analytics or cloud sync, no writing
  to Health, and recordings stay out of backups.
- Nights already on a phone must still open: `events.jsonl`, `chunks.jsonl`, `*.windows.json` and `review.json` must
  decode what older builds wrote.
- `Recorder`'s mutable state belongs to its `queue`. Files must stay writable while the phone is locked, and readable
  if the app is killed (AAC in ADTS, one JSON object a line).
- `SampleNight.swift`, `BugFilerUI` and whatever uses them stay inside `#if DEBUG`. A new screen gets `.reportsBugs()`.
- `SawingLogs.xcodeproj` is generated, and `Info.plist` and the entitlements are written by XcodeGen: change
  `project.yml`.
- Detection, coverage and thinning logic gets a test that fails without the fix. A change to what README says updates it.

## Risk

Read closely; a sound change here is still low risk:
- `SawingLogs/Recorder.swift` and `AudioGate.swift`: they run unattended all night, and a mistake loses the night.
- `SawingLogs/Night.swift`: the stored formats, the backup exclusion, file protection and deletion.
- `SawingLogs/HealthReader.swift`: which health data is read.
- `prepareExport` in `NightView.swift`, and `Clip.swift`: copies of bedroom audio.

Sensitive areas: `.github/`; and in `project.yml`, permissions, entitlements, background modes and signing.

## Fix

- Simulator only: never install on or touch a physical iPhone, and never open, copy or delete real recordings. Don't
  create or edit `Local.xcconfig`.
- The simulator can't show overnight recording, other apps' audio, interruptions or real ring data. For a fix to those,
  say in the PR what wasn't tested and what to check on the iPhone.
- Screenshots: `-sampleScreen` opens a screen with made-up nights (`SawingLogs/SampleNight.swift`, Debug only): `home`,
  `homeNoRing` (the O2Ring isn't found),
  `recording`, `night` (the summary), `sleep` (Apple Watch's section), `timeline` (the charts), `timelineEnd` (the
  last charts), `timelineNoRing` (Apple Watch's readings in place of the ring's), `timelineCycles` (red areas), `nightEnd` (the last sections), `nightShared` (the same, ready to share),
  `episodes`, `episodesEnd` (its last rows and the note), `log` or `review`. No permission prompts. The app writes `tmp/sample-ready` once the screen is up. After `verify`:

  ```bash
  SIM="bugflow-Sawing Logs"; ID=com.example.sawinglogs; SCREEN=night
  xcrun simctl install "$SIM" build/Build/Products/Debug-iphonesimulator/SawingLogs.app
  READY="$(xcrun simctl get_app_container "$SIM" $ID data)/tmp/sample-ready"; rm -f "$READY"
  xcrun simctl launch --terminate-running-process "$SIM" $ID -sampleScreen $SCREEN
  for _ in $(seq 60); do [ -e "$READY" ] && break; sleep 0.5; done
  xcrun simctl io "$SIM" screenshot $SCREEN.png
  ```

  For a case the sample nights don't cover, or a part of a screen they don't reach, add it to `SampleNight.swift` in
  the fix's PR.
- **To try it** in the "Fix ready" comment: the screen to open and what should now show, or, for recording, what to do
  on the iPhone and for how long.

## Audit

Weekly, and public: this repo is public, so its issues are too.

- Worst for this app: bedroom audio or health readings leaving the phone (backups, shared files, leftover copies); a
  night lost or cut short; a gap shown as quiet; readings altered; a delete that leaves audio behind or removes the
  wrong night.
- Go through: recording and its restarts; files, formats and deletion; analysis across chunk boundaries; Health
  reading; coverage, episodes, thinning and the accuracy estimate; export and playback; memory and battery over a
  whole night; `.github/workflows/`.
- Not bugs: the limits in Triage above, detection not being validated (README says so), needing the newest iOS,
  `SampleNight.swift`'s invented data.
- High: any of the worst cases above. Medium: wrong results or behavior a user would notice, or a real battery or
  storage cost. Low: minor but real.
- Never put a token, device ID, person's name, recording or health reading in an issue.

## Privacy

The code repo is public; the reports are private. Nothing from a report goes into a commit, PR, branch name, code
comment, test or screenshot: no names, dates or times of real nights, health readings, recordings, log lines, device
names, or anything about who sleeps where. Describe problems in neutral terms and test with made-up data.
