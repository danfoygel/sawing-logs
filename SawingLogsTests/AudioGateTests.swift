import Testing
@testable import SawingLogs

struct AudioGateTests {
    @Test func keepsImmediatelyWhenNothingIsPlaying() {
        #expect(AudioGate(playingAtStart: false).keeping == .nothingPlaying)
    }

    @Test func waitsForTheFullQuietPeriod() {
        var gate = AudioGate(playingAtStart: true, quietNeeded: 120, fallbackAfter: 2700)
        let started1 = gate.update(at: 1, otherAudioPlaying: true)
        #expect(!started1)
        let started2 = gate.update(at: 100, otherAudioPlaying: false)
        #expect(!started2)
        let started3 = gate.update(at: 219, otherAudioPlaying: false)
        #expect(!started3)
        #expect(gate.keeping == nil)
        let started4 = gate.update(at: 220, otherAudioPlaying: false)
        #expect(started4)
        #expect(gate.keeping == .otherAudioStopped)
    }

    @Test func aPauseBetweenSegmentsResetsTheWait() {
        var gate = AudioGate(playingAtStart: true, quietNeeded: 120, fallbackAfter: 2700)
        _ = gate.update(at: 10, otherAudioPlaying: false)
        _ = gate.update(at: 100, otherAudioPlaying: true)
        _ = gate.update(at: 110, otherAudioPlaying: false)
        let started5 = gate.update(at: 229, otherAudioPlaying: false)
        #expect(!started5)
        let started6 = gate.update(at: 230, otherAudioPlaying: false)
        #expect(started6)
    }

    @Test func fallsBackIfOtherAudioNeverStops() {
        var gate = AudioGate(playingAtStart: true, quietNeeded: 120, fallbackAfter: 2700)
        let started7 = gate.update(at: 2699, otherAudioPlaying: true)
        #expect(!started7)
        let started8 = gate.update(at: 2700, otherAudioPlaying: true)
        #expect(started8)
        #expect(gate.keeping == .fallback)
    }

    @Test func fallsBackAfter32MinutesByDefault() {
        var gate = AudioGate(playingAtStart: true)
        let startedEarly = gate.update(at: 32 * 60 - 1, otherAudioPlaying: true)
        #expect(!startedEarly)
        let started = gate.update(at: 32 * 60, otherAudioPlaying: true)
        #expect(started)
        #expect(gate.keeping == .fallback)
    }

    @Test func startsOnlyOnceAndNeverGoesBack() {
        var gate = AudioGate(playingAtStart: true, quietNeeded: 5, fallbackAfter: 2700)
        _ = gate.update(at: 1, otherAudioPlaying: false)
        let started9 = gate.update(at: 6, otherAudioPlaying: false)
        #expect(started9)
        let started10 = gate.update(at: 7, otherAudioPlaying: true)
        #expect(!started10)
        #expect(gate.keeping == .otherAudioStopped)
    }
}
