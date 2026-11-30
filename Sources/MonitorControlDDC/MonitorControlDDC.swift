//  Public API for the vendored MonitorControl DDC engine.
//
//  Wraps upstream's `Arm64DDC` (internal) and `IntelDDC` (public) behind a small,
//  stable surface so `FeatureMonitorControl` never references upstream types
//  directly. Upstream naming/refactors stay contained here; the vendored files
//  themselves are compiled unmodified (see PrivateSymbols.swift, SYNC.md).

#if os(macOS)
import CoreGraphics

// MARK: - Apple Silicon (IOAVService) path

/// A live DDC handle for one external display on Apple Silicon, matched by
/// upstream MonitorControl's IORegistry scoring (`Arm64DDC.getServiceMatches`).
public final class MonitorArm64DDCService {
    private let service: IOAVService
    private let reader: MonitorDDCVCPReader
    public let displayID: CGDirectDisplayID
    /// Upstream heuristics: `dummy` = a known fake/adapter EDID (e.g. some AOC
    /// dongles); `discouraged` = a service upstream would rather not drive.
    public let dummy: Bool
    public let discouraged: Bool

    fileprivate init(service: IOAVService, displayID: CGDirectDisplayID, dummy: Bool, discouraged: Bool) {
        self.service = service
        self.reader = MonitorDDCVCPReader(bus: MonitorIOAVServiceDDCBus(service: service))
        self.displayID = displayID
        self.dummy = dummy
        self.discouraged = discouraged
    }

    /// The control's value, or nil when the monitor has no such control or gave no
    /// well-formed reply. Our read, not upstream's (MonitorDDCVCPRead.swift says why).
    /// Blocking for up to 450 ms: call it off the main thread.
    public func read(command: UInt8) -> (current: UInt16, maximum: UInt16)? {
        guard case let .value(current, maximum) = readVCP(command: command) else { return nil }
        return (current, maximum)
    }

    /// The read with "unsupported" and "no reply" kept apart.
    public func readVCP(command: UInt8) -> MonitorDDCReadResult {
        reader.read(command: command)
    }

    @discardableResult
    public func write(command: UInt8, value: UInt16) -> Bool {
        Arm64DDC.write(service: service, command: command, value: value)
    }
}

public enum MonitorArm64DDC {
    /// Match the given external display IDs to IOAVServices using upstream's
    /// full IORegistry scoring, returning a handle per display that has one.
    public static func services(displayIDs: [CGDirectDisplayID]) -> [MonitorArm64DDCService] {
        Arm64DDC.getServiceMatches(displayIDs: displayIDs).compactMap { match in
            guard let service = match.service else { return nil }
            return MonitorArm64DDCService(
                service: service,
                displayID: match.displayID,
                dummy: match.dummy,
                discouraged: match.discouraged
            )
        }
    }
}

// MARK: - Intel (IOFramebuffer I2C) path

/// A DDC handle for one external display on Intel Macs, backed by upstream's
/// `IntelDDC` (IOFramebufferI2CInterface).
public final class MonitorIntelDDCService {
    private let ddc: IntelDDC
    public let displayID: CGDirectDisplayID

    public init?(displayID: CGDirectDisplayID) {
        guard let ddc = IntelDDC(for: displayID) else { return nil }
        self.ddc = ddc
        self.displayID = displayID
    }

    public func read(command: UInt8) -> (current: UInt16, maximum: UInt16)? {
        guard let values = ddc.read(command: command) else { return nil }
        return (values.0, values.1)
    }

    @discardableResult
    public func write(command: UInt8, value: UInt16) -> Bool {
        ddc.write(command: command, value: value)
    }
}
#endif
