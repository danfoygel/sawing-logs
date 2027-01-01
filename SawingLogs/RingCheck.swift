import CoreBluetooth
import Observation

/// Whether an O2Ring is around right now. It only looks: it never connects to the ring, so it can't get in ViHealth's
/// way, and it can't tell whether the ring is on a finger or recording.
@MainActor @Observable
final class RingCheck: NSObject {
    enum State: Equatable {
        case notAsked, refused, bluetoothOff, unavailable, searching, notFound, nearby, connected
    }

    private(set) var state = State.searching

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private var searchingSince = Date.now
    @ObservationIgnored private var lastSeen: Date?

    override init() {
        super.init()
        #if DEBUG
        if let screen = SampleNight.screen { state = screen == .homeNoRing ? .notFound : .nearby; return }
        #endif
        update()
    }

    /// Call from a tap: the first time, iOS asks for Bluetooth access.
    func ask() { makeCentral() }

    /// Keeps `state` current until `stop()`. Never makes iOS ask for access.
    func start() {
        #if DEBUG
        if SampleNight.screen != nil { return }
        #endif
        stop()
        if CBCentralManager.authorization == .allowedAlways { makeCentral() }
        searchingSince = .now
        polling = Task { [weak self] in
            while !Task.isCancelled {
                self?.update()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func stop() {
        polling?.cancel()
        polling = nil
        if central?.state == .poweredOn { central?.stopScan() }
    }

    private func makeCentral() {
        guard central == nil else { return }
        // The row says when Bluetooth is off, so iOS needn't put up an alert too.
        central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    private func update() {
        let new = currentState()
        if state != new { state = new }
    }

    private func currentState() -> State {
        switch CBCentralManager.authorization {
        case .notDetermined: return .notAsked
        case .denied, .restricted: return .refused
        default: break
        }
        guard let central else { return .searching }
        switch central.state {
        case .poweredOn: break
        case .poweredOff: return .bluetoothOff
        case .unsupported: return .unavailable
        case .unauthorized: return .refused
        default: return .searching
        }
        if polling != nil, !central.isScanning {
            // No service filter: some rings may give only their name. Duplicates show that the ring is still there.
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        }
        // Includes a ring that another app, such as ViHealth, is connected to. Those may not show up in a scan.
        let isConnected = !central.retrieveConnectedPeripherals(withServices: Self.services).isEmpty
        return Self.state(isConnected: isConnected, lastSeen: lastSeen, searchingSince: searchingSince, now: .now)
    }

    // MARK: Rules

    /// The makers' own services, from open-source O2Ring projects: the O2Ring's, then the O2Ring-S's. Other Viatom
    /// devices use them too, but a ring can be renamed, so either a service or a name is enough.
    nonisolated static var services: [CBUUID] {
        ["14839AC4-7D7E-415C-9A42-167340CF2339", "E8FB0001-A14B-98F9-831B-4E2941D01248"].map(CBUUID.init(string:))
    }

    nonisolated static func isRing(names: [String], services: [CBUUID]) -> Bool {
        names.contains { name in ["o2ring", "s8-aw", "t8520_"].contains { name.lowercased().hasPrefix($0) } }
            || services.contains(where: Self.services.contains)
    }

    nonisolated static func state(isConnected: Bool, lastSeen: Date?, searchingSince: Date, now: Date) -> State {
        if isConnected { return .connected }
        if let lastSeen, now.timeIntervalSince(lastSeen) < 30 { return .nearby }
        return now.timeIntervalSince(searchingSince) < 15 ? .searching : .notFound
    }
}

// Called on the main queue, as asked for in `makeCentral`.
extension RingCheck: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        lastSeen = nil
        searchingSince = .now
        update()
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        let names = [advertisementData[CBAdvertisementDataLocalNameKey] as? String, peripheral.name].compactMap(\.self)
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        guard Self.isRing(names: names, services: services) else { return }
        lastSeen = .now
        update()
    }
}
