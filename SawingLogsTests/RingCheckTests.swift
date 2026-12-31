import CoreBluetooth
import Foundation
import Testing
@testable import SawingLogs

struct RingCheckTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func state(isConnected: Bool = false, seen: Double? = nil, now: Double) -> RingCheck.State {
        RingCheck.state(isConnected: isConnected, lastSeen: seen.map { base + $0 }, searchingSince: base, now: base + now)
    }

    @Test func knowsARingByNameOrService() {
        #expect(RingCheck.isRing(names: ["O2Ring 1234"], services: []))
        #expect(RingCheck.isRing(names: ["S8-AW 1234"], services: []))
        #expect(RingCheck.isRing(names: ["Renamed"], services: [CBUUID(string: "14839ac4-7d7e-415c-9a42-167340cf2339")]))
        #expect(!RingCheck.isRing(names: ["AirPods"], services: [CBUUID(string: "180F")]))
        #expect(!RingCheck.isRing(names: [], services: []))
    }

    @Test func givesTheSearchTimeBeforeSayingNotFound() {
        #expect(state(now: 14) == .searching)
        #expect(state(now: 15) == .notFound)
    }

    @Test func aRingThatGoesQuietStopsCountingAsNearby() {
        #expect(state(seen: 20, now: 49) == .nearby)
        #expect(state(seen: 20, now: 50) == .notFound)
    }

    @Test func connectedNeedsNoSighting() { #expect(state(isConnected: true, now: 60) == .connected) }
}
