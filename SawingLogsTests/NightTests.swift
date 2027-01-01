import AVFAudio
import Foundation
import Testing
@testable import SawingLogs

private let base = Date(timeIntervalSince1970: 1_800_000_000)
private func at(_ s: Double) -> Date { base.addingTimeInterval(s) }

struct DetectorTests {
    private func slots(_ scores: [Double], from start: Double = 0) -> [Slot] {
        scores.enumerated().map { Slot(start: at(start + Double($0.offset) * 1.5), snoring: $0.element, level: -30) }
    }

    @Test func emptyNightHasNoEpisodes() { #expect(Detector().episodes(in: []).isEmpty) }

    @Test func usesALowerThresholdToStop() {
        let found = Detector().episodes(in: slots([0.4, 0.6, 0.4, 0.35, 0.1]))
        #expect(found.count == 1)
        #expect(found.first?.start == at(1.5))
        #expect(found.first?.snoringSeconds == 4.5)
    }

    @Test func mergesShortPausesButNotLongOnes() {
        #expect(Detector().episodes(in: slots([0.9, 0, 0, 0, 0.9])).count == 1)
        #expect(Detector().episodes(in: slots([0.9] + Array(repeating: 0, count: 8) + [0.9])).count == 2)
    }

    @Test func mergedPausesDontCountAsSnoring() {
        #expect(Detector().episodes(in: slots([0.9, 0, 0, 0.9])).first?.snoringSeconds == 3)
    }

    @Test func neverMergesAcrossMissingAudio() {
        #expect(Detector().episodes(in: slots([0.9]) + slots([0.9], from: 6)).count == 2)
    }
}

struct HeatmapTests {
    private let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    /// `base` is on the hour.
    private func slots(from start: Double, count: Int, snoring: (Int) -> Bool) -> [Slot] {
        (0..<count).map { Slot(start: at(start + Double($0) * 1.5), snoring: snoring($0) ? 0.9 : 0, level: -30) }
    }

    private func rows(_ slots: [Slot], _ range: ClosedRange<Double>) -> [Heatmap.Hour] {
        Heatmap(slots: slots, detector: Detector(), range: at(range.lowerBound)...at(range.upperBound), calendar: utc).hours
    }

    @Test func rowsAreClockHoursOfTwelveSquares() {
        let hours = rows([], 1800...4000)
        #expect(hours.map(\.start) == [at(0), at(3600)])
        #expect(hours.allSatisfy { $0.squares.count == 12 })
        #expect(hours[0].squares[5].state == .outside && hours[0].squares[6].state == .unrecorded)
        #expect(hours[1].squares[1].state == .unrecorded && hours[1].squares[2].state == .outside)
    }

    @Test func aNightEndingOnTheHourHasNoEmptyRow() { #expect(rows([], 0...3600).count == 1) }

    @Test func eachSquareIsTheShareOfItsOwnFiveMinutes() {
        // 200 slots make 5 minutes: a quarter snoring, then quiet.
        let squares = rows(slots(from: 0, count: 400) { $0 < 50 }, 0...900)[0].squares
        #expect(squares[0].state == .recorded(seconds: 300, snoring: 75))
        #expect(squares[0].share == 0.25 && squares[1].share == 0)
        #expect(squares[2].state == .unrecorded && squares[2].share == nil)
    }

    @Test func missingAudioDoesntCountAsQuietButASliverCantLookSevere() {
        #expect(rows(slots(from: 0, count: 100) { $0 < 50 }, 0...300)[0].squares[0].share == 0.5)
        #expect(rows(slots(from: 0, count: 4) { _ in true }, 0...300)[0].squares[0].share == 0.1)
    }

    @Test func aPartlyRecordedSquareShowsItsGap() {
        // Quiet, with 4 of the first 5 minutes missing, then a square cut short by Stop.
        let squares = rows(slots(from: 240, count: 140) { _ in false }, 0...450)[0].squares
        #expect(squares[0].share == 0 && squares[0].missing == 240 && squares[0].hasGap)
        #expect(squares[1].missing == 0 && !squares[1].hasGap)
    }

    @Test func addsUpToTheSameTotalAsTheEpisodes() {
        let slots = slots(from: 0, count: 900) { $0 % 7 < 3 } + slots(from: 1500, count: 300) { $0 % 40 < 9 }
        let total = rows(slots, 0...2000).flatMap(\.squares).reduce(0) { $0 + $1.snoringSeconds }
        #expect(total == Detector().episodes(in: slots).map(\.snoringSeconds).reduce(0, +))
    }

    @Test func levelsStepUpWithTheShare() {
        #expect([0, 0.01, 0.1, 0.25, 0.5, 1].map(Heatmap.level) == [0, 1, 2, 3, 4, 4])
    }
}

struct EpisodeSortTests {
    private func episode(_ start: Double, length: Double, confidence: Double, loudest: Double) -> Episode {
        Episode(start: at(start), end: at(start + length), snoringSeconds: length, peakConfidence: confidence, loudest: loudest)
    }

    @Test func sortsByEachKeyBothWaysWithTiesLatestFirst() {
        let episodes = [episode(0, length: 30, confidence: 0.9, loudest: -40), episode(100, length: 60, confidence: 0.6, loudest: -20),
                        episode(200, length: 30, confidence: 0.7, loudest: -40)]
        func starts(_ key: EpisodeSort.Key, ascending: Bool) -> [Date] {
            EpisodeSort(key: key, ascending: ascending).sorted(episodes).map(\.start)
        }
        #expect(EpisodeSort().sorted(episodes).map(\.start) == [at(200), at(100), at(0)])
        #expect(starts(.time, ascending: true) == [at(0), at(100), at(200)])
        #expect(starts(.duration, ascending: false) == [at(100), at(200), at(0)])
        #expect(starts(.duration, ascending: true) == [at(200), at(0), at(100)])
        #expect(starts(.confidence, ascending: false) == [at(0), at(200), at(100)])
        #expect(starts(.confidence, ascending: true) == [at(100), at(200), at(0)])
        #expect(starts(.loudness, ascending: false) == [at(100), at(200), at(0)])
        #expect(starts(.loudness, ascending: true) == [at(200), at(0), at(100)])
    }

    @Test func pickingTheCurrentKeyFlipsItAndAnotherStartsDescending() {
        let flipped = EpisodeSort().picking(.time)
        #expect(flipped == EpisodeSort(key: .time, ascending: true))
        #expect(flipped.picking(.duration) == EpisodeSort(key: .duration, ascending: false))
    }
}

struct HiddenEpisodesTests {
    private func episode(_ start: Double, _ end: Double) -> Episode {
        Episode(start: at(start), end: at(end), snoringSeconds: end - start, peakConfidence: 0.9, loudest: -30)
    }

    @Test func staysHiddenWhenTheThresholdMovesItsEdges() {
        var hidden = HiddenEpisodes()
        hidden.add([episode(100, 200)])
        #expect(hidden.contains(episode(100, 200)))
        #expect(hidden.contains(episode(90, 210)))
        #expect(hidden.contains(episode(120, 130)))
    }

    @Test func leavesOtherAndMuchLongerEpisodesAlone() {
        var hidden = HiddenEpisodes()
        hidden.add([episode(100, 200)])
        #expect(!hidden.contains(episode(200, 260)))
        #expect(!hidden.contains(episode(100, 400)))
    }
}

struct TimelinePositionTests {
    private func episode(_ start: Double, _ end: Double) -> Episode {
        Episode(start: at(start), end: at(end), snoringSeconds: end - start, peakConfidence: 0.9, loudest: -30)
    }

    @Test func showsAnEpisodeWithoutLeavingTheNight() {
        var position = TimelinePosition()
        position.show(episode(5000, 5100), in: at(0)...at(10_000))
        #expect(position.zoom == at(4750)...at(5350) && position.selection == at(5000))
        position.show(episode(10, 40), in: at(0)...at(10_000))
        #expect(position.zoom == at(0)...at(600))
        position.show(episode(10, 40), in: at(0)...at(300))
        #expect(position.zoom == at(0)...at(300))
    }

    @Test func pinchingKeepsTheTimeBetweenTheFingers() {
        var position = TimelinePosition()
        let night = at(0)...at(10_000)
        position.pinch(from: night, at: 0.25, to: 0.25, scale: 4, in: night)
        #expect(position.zoom == at(1875)...at(4375))
        // The fingers also moved from a quarter to half of the way across.
        position.pinch(from: night, at: 0.25, to: 0.5, scale: 4, in: night)
        #expect(position.zoom == at(1250)...at(3750))
        // Never past the edges.
        position.pinch(from: night, at: 0, to: 0.5, scale: 4, in: night)
        #expect(position.zoom == at(0)...at(2500))
        position.pinch(from: at(7500)...at(10_000), at: 0.5, to: 0.5, scale: 0.5, in: night)
        #expect(position.zoom == at(5000)...at(10_000))
    }

    @Test func pinchingStopsAtAMinuteAndAtTheWholeNight() {
        var position = TimelinePosition()
        let night = at(0)...at(10_000)
        position.pinch(from: at(1000)...at(1100), at: 0.5, to: 0.5, scale: 10, in: night)
        #expect(position.zoom == at(1020)...at(1080))
        // The button goes closer. Pinching doesn't jump back out from there.
        position.pinch(from: at(1000)...at(1020), at: 0.5, to: 0.5, scale: 2, in: night)
        #expect(position.zoom == at(1000)...at(1020))
        position.pinch(from: at(1000)...at(1020), at: 0.5, to: 0.5, scale: 0.5, in: night)
        #expect(position.zoom == at(990)...at(1030))
        position.pinch(from: at(1000)...at(4000), at: 0.5, to: 0.5, scale: 0.1, in: night)
        #expect(position.zoom == nil)
        // A night shorter than a minute is always all in view.
        position.pinch(from: at(0)...at(30), at: 0.5, to: 0.5, scale: 3, in: at(0)...at(30))
        #expect(position.zoom == nil)
    }

    @Test func swipingMovesTheViewWithinTheNight() {
        var position = TimelinePosition()
        let night = at(0)...at(10_000), start = at(4000)...at(5000)
        position.pan(from: start, by: 0.5, in: night)
        #expect(position.zoom == at(3500)...at(4500))
        position.pan(from: start, by: -0.25, in: night)
        #expect(position.zoom == at(4250)...at(5250))
        position.pan(from: start, by: 20, in: night)
        #expect(position.zoom == at(0)...at(1000))
        position.pan(from: start, by: -20, in: night)
        #expect(position.zoom == at(9000)...at(10_000))
    }

    @Test func picksATimeInView() {
        var position = TimelinePosition()
        position.pick(at: 0.25, in: at(0)...at(10_000))
        #expect(position.selection == at(2500) && position.zoom == nil)
        position.zoom = at(4000)...at(5000)
        position.pick(at: 0.25, in: at(0)...at(10_000))
        #expect(position.selection == at(4250))
    }
}

struct WaveformConfidenceTests {
    @Test func eachWindowColorsItsOwnTime() {
        let slots = [Slot(start: at(97), snoring: 0.2, level: -30), Slot(start: at(100), snoring: 0.9, level: -30),
                     Slot(start: at(162.5), snoring: 0.4, level: -30), Slot(start: at(500), snoring: 0.7, level: -30)]
        // It starts at 97 s, with 5 columns a second.
        let found = Waveform.confidences(in: slots, around: at(100))
        #expect(found.count == Waveform.Span.episode.columnCount)
        #expect(found[0] == 0.2 && found[6] == 0.2)
        #expect(found[9] == nil)
        #expect(found[15] == 0.9 && found[21] == 0.9 && found[24] == nil)
        #expect(found[329] == 0.4 && !found.contains(0.7))
    }
}

struct RhythmTests {
    /// Levels at 5 a second: a 1.4-second snore at each time, over a quiet room.
    private func levels(snoresAt times: [Double], seconds: Double) -> [Double] {
        (0..<Int(seconds * 5)).map { i in times.contains { (0..<1.4).contains(Double(i) / 5 - $0) } ? -30 : -60 }
    }

    @Test func findsASteadyInterval() throws {
        let found = try #require(Rhythm.interval(in: levels(snoresAt: (0..<14).map { Double($0) * 4.2 }, seconds: 60), perSecond: 5))
        #expect(abs(found - 4.2) < 0.21)
    }

    @Test func ignoresUnevenConstantAndDriftingSound() {
        #expect(Rhythm.interval(in: levels(snoresAt: [1, 4, 13, 15.5, 27, 38, 41.5, 55], seconds: 60), perSecond: 5) == nil)
        #expect(Rhythm.interval(in: Array(repeating: -40, count: 300), perSecond: 5) == nil)
        #expect(Rhythm.interval(in: (0..<300).map { -60 + Double($0) / 10 }, perSecond: 5) == nil)
    }

    @Test(arguments: [1.6, 2.0, 2.5]) func neverShowsAMultipleOfAFasterBeat(interval: Double) {
        let snores = stride(from: 0, to: 60, by: interval)
        let levels = (0..<300).map { i in snores.contains { (0..<0.8).contains(Double(i) / 5 - $0) } ? -30.0 : -60 }
        #expect(Rhythm.interval(in: levels, perSecond: 5) == nil)
    }

    @Test(arguments: [3.0, 3.6, 4.4, 5.0, 6.0]) func findsEveryIntervalInRange(interval: Double) throws {
        let found = try #require(Rhythm.interval(in: levels(snoresAt: Array(stride(from: 0, to: 60, by: interval)), seconds: 60), perSecond: 5))
        #expect(abs(found - interval) < 0.21)
    }

    @Test func needsAboutThreeBreaths() {
        let snores = (0..<14).map { Double($0) * 4 }
        #expect(Rhythm.interval(in: levels(snoresAt: snores, seconds: 14), perSecond: 5) == nil)
        #expect(Rhythm.interval(in: levels(snoresAt: snores, seconds: 20), perSecond: 5) != nil)
    }

    @Test func readsOnlyItsPartOfAWaveform() {
        var columns: [Waveform.Column?] = levels(snoresAt: (0..<8).map { Double($0) * 4 }, seconds: 66).map {
            let level = Float(pow(10, $0 / 20))
            return Waveform.Column(peak: level, rms: level)
        }
        columns[200] = nil
        let waveform = Waveform(columns: columns)
        #expect(waveform.rhythm(from: 0, to: 30, span: .episode) != nil)
        // Missing audio is never treated as quiet.
        #expect(waveform.rhythm(from: 0, to: 60, span: .episode) == nil)
    }
}

struct CoverageTests {
    private func event(_ s: Double, _ kind: NightEvent.Kind, _ text: String = "") -> NightEvent { NightEvent(date: at(s), kind: kind, text: text) }
    private func chunk(_ s: Double, _ length: Double) -> Chunk { Chunk(file: "\(s)", start: at(s), seconds: length) }

    @Test func fullNightPasses() throws {
        let c = try #require(Coverage(events: [event(0, .start), event(100, .keep), event(1300, .stop)], chunks: [chunk(100, 600.05), chunk(700, 600.05)]))
        #expect(c.passes && c.gaps.isEmpty)
        #expect(c.expected == 1200)
    }

    @Test func explainsAGapFromTheLog() throws {
        let events = [event(0, .keep), event(300, .problem, "Interrupted."), event(1000, .stop)]
        let c = try #require(Coverage(events: events, chunks: [chunk(0, 300), chunk(400, 600)]))
        #expect(c.gaps == [Gap(start: at(300), end: at(400), reason: "Interrupted.")])
        #expect(abs(c.fraction - 0.9) < 0.001)
        #expect(!c.passes)
    }

    @Test func anUnexplainedGapFails() throws {
        let c = try #require(Coverage(events: [event(0, .keep), event(10_000, .stop)], chunks: [chunk(0, 5000), chunk(5010, 4990)]))
        #expect(c.fraction > 0.95 && !c.passes)
        #expect(c.gaps.first?.reason == nil)
    }

    @Test func missingAudioAtTheEndIsAGap() throws {
        let c = try #require(Coverage(events: [event(0, .keep), event(1000, .stop)], chunks: [chunk(0, 400)]))
        #expect(c.longestGap == 600)
    }

    @Test func aKilledAppNeverPasses() throws {
        let c = try #require(Coverage(events: [event(0, .keep)], chunks: [chunk(0, 600)]))
        #expect(!c.stoppedNormally && !c.passes)
    }

    @Test func clockChangeDoesNotMakeAGap() throws {
        // 1 November 2026, 01:59:50 PDT, ten seconds before the clocks go back.
        let start = Date(timeIntervalSince1970: 1_793_523_590)
        let chunks = [Chunk(file: "a", start: start, seconds: 600), Chunk(file: "b", start: start.addingTimeInterval(600), seconds: 600)]
        let c = try #require(Coverage(events: [NightEvent(date: start, kind: .keep, text: ""), NightEvent(date: start.addingTimeInterval(1200), kind: .stop, text: "")], chunks: chunks))
        #expect(c.passes && c.expected == 1200)
    }
}

struct ReviewTests {
    @Test func weightsGroupsByHowCommonTheyAre() {
        // 100 detected, 900 not. All detections right; 1 in 10 of the rest is a missed snore.
        let windows = (0..<1000).map { (start: at(Double($0)), confidence: $0 < 100 ? 0.9 : 0.1) }
        var review = Review(windows: windows, threshold: 0.5, detected: 50, others: 100)
        #expect(review.items.count == 150)
        var others = 0
        for i in review.items.indices {
            if review.items[i].wasDetected { review.items[i].answer = .snore }
            else { others += 1; review.items[i].answer = others <= 10 ? .snore : .notSnore }
        }
        let score = review.score(threshold: 0.5)
        #expect(abs((score.correct ?? 0) - 1) < 0.001)
        #expect(abs((score.caught ?? 0) - 100.0 / 190) < 0.001)
    }

    @Test func answersCanBeChangedAndCleared() {
        let review = Review(windows: (0..<3).map { (start: at(Double($0)), confidence: 0.9) }, threshold: 0.5)
        let marked = review.picking(.snore, at: 1)
        #expect(marked.items[1].answer == .snore && marked.checked == 1 && marked.next == 0)
        #expect(marked.picking(.notSnore, at: 1).items[1].answer == .notSnore)
        #expect(marked.picking(.snore, at: 1).checked == 0)
    }

    @Test func answersFromOlderBuildsStillOpen() throws {
        let saved = #"{"items":[{"start":0,"confidence":0.9,"wasDetected":true,"answer":"unsure"},{"start":3,"confidence":0.1,"wasDetected":false}],"detectedTotal":1,"otherTotal":1}"#
        let review = try JSONDecoder().decode(Review.self, from: Data(saved.utf8))
        #expect(review.items[0].answer == .unsure && review.checked == 1 && review.next == 1)
        #expect(review.score(threshold: 0.5).answered == 0)
    }

    @Test func nothingToMeasureIsNotZero() {
        let score = Review(windows: [], threshold: 0.5).score(threshold: 0.5)
        #expect(score.caught == nil && score.correct == nil)
    }
}

struct WatchTests {
    private func span(_ start: Double, _ end: Double, _ stage: SleepStage) -> SleepSpan { SleepSpan(start: at(start), end: at(end), stage: stage) }
    private func slots(from start: Double, count: Int, snoring: Bool) -> [Slot] {
        (0..<count).map { Slot(start: at(start + Double($0) * 1.5), snoring: snoring ? 0.9 : 0, level: -30) }
    }

    @Test func staysInsideTheNightAndCountsNoTimeTwice() {
        let tidy = WatchData.tidy([span(500, 900, .rem), span(-100, 300, .core), span(200, 600, .deep), span(250, 280, .awake), span(2000, 2100, .core)],
                                  in: DateInterval(start: at(0), end: at(800)))
        #expect(tidy == [span(0, 300, .core), span(300, 600, .deep), span(600, 800, .rem)])
        #expect(WatchData(sleep: tidy).asleep == 800)
    }

    @Test func snoringGoesToTheStageItHappenedIn() {
        // Snoring through 300 s of deep sleep and the first half of 600 s of REM. Nothing was recorded in core.
        let sleep = [span(0, 300, .deep), span(300, 900, .rem), span(1000, 1600, .core)]
        let audio = slots(from: 0, count: 400, snoring: true) + slots(from: 600, count: 200, snoring: false) + slots(from: 900, count: 60, snoring: true)
        let found = StageSnoring.all(sleep: sleep, slots: audio, detector: Detector())
        #expect(found == [StageSnoring(stage: .rem, seconds: 600, recorded: 600, snoring: 300),
                          StageSnoring(stage: .core, seconds: 600), StageSnoring(stage: .deep, seconds: 300, recorded: 300, snoring: 300)])
        #expect(found.map(\.share) == [0.5, nil, 1])
    }

    @Test func wristTemperatureIsComparedOnlyAfterEnoughNights() {
        let us = Locale(identifier: "en_US")
        let usual = [35.0, 35, 35, 35, 35]
        #expect(WristTemperature(value: 35.5, earlier: Array(usual.dropLast())).text(unit: .celsius, locale: us) == "35.5°C")
        #expect(WristTemperature(value: 35.5, earlier: usual).text(unit: .celsius, locale: us) == "35.5°C (+0.5 from usual)")
        // A change converts by scale only, without Fahrenheit's 32.
        #expect(WristTemperature(value: 34.5, earlier: usual).text(unit: .fahrenheit, locale: us) == "94.1°F (-0.9 from usual)")
        #expect(WristTemperature(value: 35.01, earlier: usual).text(unit: .celsius, locale: us) == "35.0°C (same as usual)")
    }

    @Test func timeInBedIsNotAStage() {
        #expect((0...6).map(SleepStage.init(health:)) == [nil, .unspecified, .awake, .core, .deep, .rem, nil])
    }
}

struct PlotSeriesTests {
    @Test func scalesEachLineToItsOwnLowestAndHighest() {
        let values = [90.0, 94, 98], scale = PlotScale(values)
        #expect(scale.domain == 89...99)
        #expect(values.map { (scale.fraction($0) * 10).rounded() } == [1, 5, 9])
    }

    @Test func steadyReadingsStayInTheMiddle() { #expect(PlotScale([60, 60]).fraction(60) == 0.5) }

    @Test func aFixedScaleIgnoresTheValues() { #expect(PlotScale([0.01, 0.1], fixed: 0...1).fraction(0.1) == 0.1) }

    @Test func picksTheNearestRealReadingButNoneInAGap() {
        let readings = [0.0, 4, 8, 100].map { Reading(date: at($0), value: $0) }
        func value(_ time: Double) -> Double? { readings.nearest(to: at(time), within: 30, date: \.date)?.value }
        #expect(value(-5) == 0 && value(5) == 4 && value(7) == 8 && value(8) == 8 && value(110) == 100)
        #expect(value(-31) == nil && value(50) == nil && value(131) == nil)
        #expect([Reading]().nearest(to: at(0), within: 30, date: \.date) == nil)
    }

    @Test func remembersWhatIsHidden() throws {
        var hidden = HiddenSeries()
        #expect(PlotSeries.allCases.allSatisfy { hidden[shows: $0] })
        hidden[shows: .spo2] = false
        hidden[shows: .sleep] = false
        hidden[shows: .sleep] = true
        let read = try #require(HiddenSeries(rawValue: hidden.rawValue))
        #expect(read == hidden && !read[shows: .spo2] && read[shows: .sleep])
        // A name from another version is left out.
        #expect(try #require(HiddenSeries(rawValue: "gone,spo2")) == hidden)
    }
}

struct ThinningTests {
    @Test func keepsTheLowestRealReadingAndGaps() {
        var readings = (0..<5000).map { Reading(date: at(Double($0) * 4), value: 95) }
        readings[2345] = Reading(date: readings[2345].date, value: 81)
        readings.removeSubrange(3000..<3100)
        let result = Thinning.thin(readings, in: at(0)...at(20_000), buckets: 200, breakAfter: 30)
        #expect(result.thinned && result.points.count <= 402)
        #expect(result.points.contains { $0.value == 81 && $0.date == at(2345 * 4) })
        #expect(result.points.last?.segment == 1)
    }

    @Test(arguments: [15.0, 60, 100, 1000, 7000, 20_000]) func coversMoreThanIsInView(span: Double) {
        for start in stride(from: 0, through: span * 3, by: span * 0.17) {
            let area = Thinning.Area(around: at(start)...at(start + span), from: at(0), buckets: 200)
            // At least a third of the view on each side.
            #expect(area.range.lowerBound <= at(start - span / 3) && area.range.upperBound >= at(start + span * 4 / 3))
            let inView = Double(area.buckets) * span / area.range.upperBound.timeIntervalSince(area.range.lowerBound)
            #expect((199.9...283).contains(inView))
        }
    }

    @Test func keepsTheLowestInViewAtItsEdges() {
        var readings = (0..<5000).map { Reading(date: at(Double($0)), value: 95) }
        // Lower still just outside the view.
        for (second, value) in [(1009, 70.0), (1010, 85), (1990, 84), (1991, 70)] { readings[second] = Reading(date: at(Double(second)), value: value) }
        let view = at(1010)...at(1990)
        let area = Thinning.Area(view: view, isMoving: false, in: at(0)...at(5000), buckets: 20)
        let points = Thinning.thin(readings, in: area.range, buckets: area.buckets, breakAfter: 30).points.filter { view.contains($0.date) }
        #expect(points.contains { $0.value == 85 } && points.contains { $0.value == 84 } && !points.contains { $0.value == 70 })
    }

    @Test func movingALittleKeepsTheSamePoints() {
        // A step is half of 1024 seconds.
        func area(_ start: Double) -> Thinning.Area { Thinning.Area(view: at(start)...at(start + 1024), isMoving: true, in: at(0)...at(20_000), buckets: 200) }
        #expect(area(1030) == area(1500))
        #expect(area(1030) != area(1540))
    }
}

struct StretchTests {
    private func chunk(_ s: Double, _ length: Double) -> Chunk { Chunk(file: "\(s)", start: at(s), seconds: length) }

    @Test func runsAcrossFilesToTheEndAskedFor() throws {
        // The first file is padded past the start of the second.
        let parts = try Clip.parts(of: [chunk(0, 600.04), chunk(600, 600), chunk(1200, 600)], around: at(590), from: at(590), to: at(1230))
        #expect(parts.map(\.start) == [at(590), at(600), at(1200)])
        #expect(parts.map(\.end) == [at(600), at(1200), at(1230)])
    }

    @Test func stopsAtAGap() throws {
        let chunks = [chunk(0, 600), chunk(600, 600), chunk(1300, 600)]
        #expect(try Clip.parts(of: chunks, around: at(100), from: at(100), to: at(1900)).last?.end == at(1200))
        #expect(throws: Clip.Missing.self) { try Clip.parts(of: chunks, around: at(1250), from: at(1250), to: at(1900)) }
        #expect(throws: Clip.Missing.self) { try Clip.parts(of: chunks, around: at(100), from: at(100), to: at(100)) }
    }

    @Test func theMomentHeardSkipsWhatIsBetweenFiles() throws {
        // Half a second apart, which isn't a gap.
        let parts = try Clip.parts(of: [chunk(0, 600), chunk(600.5, 600)], around: at(590), from: at(590), to: at(1000))
        #expect(Clip.date(after: -1, in: parts) == at(590))
        #expect(Clip.date(after: 9, in: parts) == at(599))
        #expect(Clip.date(after: 10, in: parts) == at(600.5))
        #expect(Clip.date(after: 5000, in: parts) == at(1000))
    }

    @Test func goesOnFromTheMomentItStoppedAt() throws {
        let parts = try Clip.parts(of: [chunk(0, 600), chunk(600, 600)], around: at(590), from: at(590), to: at(1000))
        #expect(Clip.parts(parts, from: at(595)).map(\.start) == [at(595), at(600)])
        #expect(Clip.parts(parts, from: at(700)).map(\.start) == [at(700)])
        #expect(Clip.parts(parts, from: at(1000)).isEmpty)
    }
}

/// Uses real files, written the way the recorder writes them.
struct AudioTests {
    /// Quiet noise, with a tone 60 ms long at each of the given times.
    private func night(chunkSeconds: [Double], tonesAt tones: [Double]) throws -> (Night, [Chunk]) {
        let night = Night(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory))
        try FileManager.default.createDirectory(at: night.folder, withIntermediateDirectories: true)
        var offset = 0.0
        for (n, seconds) in chunkSeconds.enumerated() {
            let name = "part-\(n).aac"
            let file = try AVAudioFile(forWriting: night.folder.appending(path: name), settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000.0, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000,
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(seconds * 48_000)))
            buffer.frameLength = buffer.frameCapacity
            let samples = try #require(buffer.floatChannelData)[0]
            for i in 0..<Int(buffer.frameLength) {
                let t = offset + Double(i) / 48_000
                let loud = tones.contains { t >= $0 && t < $0 + 0.06 }
                samples[i] = loud ? 0.7 * sinf(Float(i) * 0.13) : Float.random(in: -0.002...0.002)
            }
            try file.write(from: buffer)
            file.close()
            try JSONLines.append(Chunk(file: name, start: at(offset)), to: night.chunksURL)
            offset += seconds
        }
        return (night, night.chunks())
    }

    private func firstLoud(in url: URL) throws -> (time: Double?, length: Double) {
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = try #require(buffer.floatChannelData)[0]
        let index = (0..<Int(buffer.frameLength)).first { abs(samples[$0]) > 0.2 }
        return (index.map { Double($0) / 48_000 }, Double(file.length) / 48_000)
    }

    @Test func clipPlaysTheRightMoment() throws {
        let (night, chunks) = try night(chunkSeconds: [30, 30], tonesAt: [47])
        defer { try? night.delete() }
        let clip = try firstLoud(in: Clip.make(from: night, chunks: chunks, around: at(47), before: 3, after: 3))
        #expect(abs((clip.time ?? 0) - 3) < 0.1)
        #expect(abs(clip.length - 6) < 0.1)
    }

    @Test func clipCrossesAChunkBoundary() throws {
        let (night, chunks) = try night(chunkSeconds: [20, 20], tonesAt: [21])
        defer { try? night.delete() }
        let clip = try firstLoud(in: Clip.make(from: night, chunks: chunks, around: at(19), before: 2, after: 4))
        #expect(abs((clip.time ?? 0) - 4) < 0.15)
    }

    @Test func waveformPutsSoundAtTheRightTime() throws {
        let (night, chunks) = try night(chunkSeconds: [30, 60], tonesAt: [47])
        defer { try? night.delete() }
        let columns = try Waveform.load(from: night, chunks: chunks, around: at(20)).columns
        // It starts at 17 s, with 5 columns a second.
        let loudest = try #require(columns.indices.max { (columns[$0]?.peak ?? 0) < (columns[$1]?.peak ?? 0) })
        #expect(abs(loudest - 150) <= 1)
        #expect(columns.allSatisfy { $0 != nil })
    }

    @Test func clipWaveformCoversItsThreeSeconds() throws {
        let (night, chunks) = try night(chunkSeconds: [30], tonesAt: [11])
        defer { try? night.delete() }
        // The clip from 10 s to 13 s, with 50 columns a second.
        let columns = try Waveform.load(from: night, chunks: chunks, around: at(11.5), span: .clip).columns
        #expect(columns.count == 150 && columns.allSatisfy { $0 != nil })
        let loudest = try #require(columns.indices.max { (columns[$0]?.peak ?? 0) < (columns[$1]?.peak ?? 0) })
        // The tone lasts 3 columns, and encoding can shift it a little.
        #expect((47...56).contains(loudest))
    }

    @Test func waveformsCarryConfidenceOnlyWhenAsked() async throws {
        let (night, _) = try night(chunkSeconds: [15], tonesAt: [])
        defer { try? night.delete() }
        try Analyzer.analyze(night) { _ in }
        let report = NightReport.load(night)
        let plain = await WaveformLoader(span: .clip, showsConfidence: false).waveform(at: at(6), in: report)
        let colored = await WaveformLoader(span: .clip, showsConfidence: true).waveform(at: at(6), in: report)
        #expect(plain?.confidences.allSatisfy { $0 == nil } == true)
        #expect(colored?.confidences.contains { $0 != nil } == true)
    }

    @Test func waveformShowsMissingAudioAsMissing() throws {
        let (night, chunks) = try night(chunkSeconds: [20], tonesAt: [])
        defer { try? night.delete() }
        let columns = try Waveform.load(from: night, chunks: chunks, around: at(1)).columns
        // The recording starts 2 s into the waveform and ends 22 s into it.
        #expect(columns[..<9].allSatisfy { $0 == nil })
        #expect(columns[11..<109].allSatisfy { $0 != nil })
        #expect(columns[112...].allSatisfy { $0 == nil })
    }

    @Test func aMissingMomentIsAnError() throws {
        let (night, chunks) = try night(chunkSeconds: [5], tonesAt: [])
        defer { try? night.delete() }
        #expect(throws: (any Error).self) { try Clip.make(from: night, chunks: chunks, around: at(60), before: 1, after: 1) }
    }

    @Test func windowsCoverChunkBoundariesOnceEach() throws {
        let (night, _) = try night(chunkSeconds: [15, 15], tonesAt: [])
        defer { try? night.delete() }
        try Analyzer.analyze(night) { _ in }
        let slots = NightReport.load(night).slots
        let steps = zip(slots.dropFirst(), slots).map { $0.start.timeIntervalSince($1.start) }
        #expect(slots.count >= 18)
        #expect(steps.allSatisfy { abs($0 - 1.5) < 0.1 })
    }

    @Test func levelMatchesTheSignal() throws {
        let (night, chunks) = try night(chunkSeconds: [12], tonesAt: stride(from: 0, to: 12, by: 0.06).map { $0 })
        defer { try? night.delete() }
        let windows = try Analyzer.windows(in: night.url(of: chunks[0]))
        // A sine peaking at 0.7 has an RMS level of about -6 dBFS.
        #expect(windows.dropLast().allSatisfy { abs($0.level + 6.1) < 1 })
    }
}

struct BackupTests {
    @Test func excludesTheFoldersThatExistAndCreatesNone() throws {
        let storage = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: storage) }
        let names = ["Nights", "Runs", "Missing"]
        let folders = names.map { storage.appending(path: $0, directoryHint: .isDirectory) }
        for folder in folders.prefix(2) { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

        Night.excludeRecordingsFromBackup(in: [folders[2], folders[0], folders[1]])

        for folder in folders.prefix(2) {
            #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        }
        #expect(!FileManager.default.fileExists(atPath: folders[2].path))
    }
}

struct ExportTests {
    @Test func zipHoldsTheNightAndItsReadingsButTheNightDoesNot() throws {
        let files = FileManager.default
        let night = Night(folder: files.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory))
        try files.createDirectory(at: night.folder, withIntermediateDirectories: true)
        defer { try? night.delete() }
        try JSONLines.append(NightEvent(date: at(0), kind: .start, text: "Started"), to: night.eventsURL)

        let ring = RingData(spo2: [Reading(date: at(4), value: 91)], heartRate: [Reading(date: at(4), value: 60)], skipped: 2)
        let health = HealthExport(start: at(0), end: at(60), timeZone: "GMT", startThreshold: 0.5, ring: ring, watch: nil)
        let zip = try Data(contentsOf: night.makeExport(health))
        #expect(zip.starts(with: Data("PK".utf8)))
        // File names are stored as plain text in a zip.
        for name in ["events.jsonl", HealthExport.file] { #expect(zip.range(of: Data("\(night.id)/\(name)".utf8)) != nil) }
        #expect(try files.contentsOfDirectory(atPath: night.folder.path) == ["events.jsonl"])
        #expect(try files.contentsOfDirectory(atPath: Night.stagingURL.path).isEmpty)
    }

    @Test func readingsOfADeletedNightAreRemoved() throws {
        let files = FileManager.default, folder = files.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        for name in ["kept.json", "deleted.json", "done"] { try Data().write(to: folder.appending(path: name)) }
        HealthFiles.removeLeftovers(in: folder, keeping: [Night(folder: folder.appending(path: "kept", directoryHint: .isDirectory))])
        #expect(try Set(files.contentsOfDirectory(atPath: folder.path)) == ["kept.json", "done"])
    }

    @Test func saysWhenReadingsAreMissing() {
        func summary(_ ring: RingData?) -> String {
            HealthExport(start: at(0), end: at(60), timeZone: "GMT", startThreshold: 0.5, ring: ring, watch: WatchData()).summary
        }
        #expect(summary(nil).contains("couldn't be read"))
        #expect(summary(RingData()).contains("no ring readings"))
        #expect(summary(RingData(spo2: [Reading(date: at(0), value: 91)])).contains("1 SpO2"))
    }
}

struct SlowCycleTests {
    /// A reading every 4 seconds: 95, falling by `depth` in the middle of each cycle.
    private func readings(cycles: Int, every seconds: Int, depth: Double = 6, from start: Double = 0) -> [Reading] {
        let count = seconds / 4
        return (0...cycles * count).map { n in
            let isLow = n % count == count / 2
            return Reading(date: at(start + Double(n) * 4), value: isLow ? 95 - depth : 95)
        }
    }

    @Test func findsDropsThatKeepRepeating() throws {
        let found = SlowCycle.stretches(in: readings(cycles: 12, every: 24))
        #expect(found.count == 1)
        let stretch = try #require(found.first)
        #expect(stretch.lowerBound == at(8) && stretch.upperBound == at(11 * 24 + 16))
    }

    @Test func ignoresFewShallowAndSlowDrops() {
        #expect(SlowCycle.stretches(in: []).isEmpty)
        #expect(SlowCycle.stretches(in: readings(cycles: 9, every: 24)).isEmpty)
        #expect(SlowCycle.stretches(in: readings(cycles: 20, every: 24, depth: 3)).isEmpty)
        #expect(SlowCycle.stretches(in: readings(cycles: 20, every: 40)).isEmpty)
    }

    @Test func ignoresDropsAtUnevenTimes() {
        // About 24 seconds apart on average, but without a steady pace.
        var values: [Double] = []
        for count in Array(repeating: [3, 9, 5, 10, 4, 8, 3, 6], count: 4).joined() { values += [89] + Array(repeating: 95, count: count - 1) }
        let uneven = values.enumerated().map { Reading(date: at(Double($0.offset) * 4), value: $0.element) }
        #expect(SlowCycle.drops(in: uneven).count > 25)
        #expect(SlowCycle.stretches(in: uneven).isEmpty)
    }

    @Test func neverJoinsAcrossMissingReadings() {
        let first = readings(cycles: 9, every: 24), second = readings(cycles: 9, every: 24, from: 9 * 24 + 36)
        #expect(SlowCycle.drops(in: first + second).count == 18)
        #expect(SlowCycle.stretches(in: first + second).isEmpty)
    }
}
