//  Our Apple Silicon DDC/CI VCP read, in place of upstream's `Arm64DDC.read`.
//
//  Why it is ours (30 Nov 2026): upstream starts a one-byte read request's checksum from
//  0x6E alone (`performDDCCommunication`, `send.count == 1`), where DDC/CI starts it from the
//  destination 0x6E XOR the source 0x51, as its writes do. An MSI MPG321UX OLED ignored every
//  such request (0 valid replies in 12) and answered every standard one (12 of 12, at 50, 120
//  and 250 ms waits). After a rejected request it repeated its PREVIOUS reply, checksum intact,
//  and upstream checks only the checksum, so the volume could come back as mute. Upstream also
//  reads an "unsupported" reply as the value 0.
//
//  The vendored files stay byte-identical (SYNC.md): this file and the wrapper carry the delta.
//  Writes still go through upstream's `Arm64DDC.write`; Intel's `IntelDDC.read` already uses
//  the standard checksum and refuses an unsupported reply, so it is unchanged.

#if os(macOS)

/// Which checksum seed a Get VCP Feature request starts from.
enum MonitorDDCChecksum: CaseIterable, Sendable {
    /// DDC/CI: destination 0x6E XOR source 0x51.
    case standard
    /// Upstream's one-byte read seed, kept for monitors that answer only it.
    case legacy

    var seed: UInt8 {
        switch self {
        case .standard: MonitorDDCVCPReader.displayAddress ^ MonitorDDCVCPReader.hostAddress
        case .legacy: MonitorDDCVCPReader.displayAddress
        }
    }
}

/// One Get VCP Feature request: the only packet a read can put on the bus, so a read can never
/// set a value.
struct MonitorDDCGetRequest: Equatable, Sendable {
    static let opcode: UInt8 = 0x01

    let command: UInt8
    let checksum: MonitorDDCChecksum

    /// Length (0x80 | 2), the Get VCP Feature opcode, the VCP code and the checksum; the
    /// source byte 0x51 goes as the I2C data address.
    var bytes: [UInt8] {
        let body: [UInt8] = [0x80 | 2, Self.opcode, command]
        return body + [body.reduce(checksum.seed, ^)]
    }
}

/// A Get VCP Feature reply, checked in full: source, length, opcode, result code, VCP code
/// and checksum.
enum MonitorDDCReply: Equatable, Sendable {
    case value(current: UInt16, maximum: UInt16)
    /// The monitor answered that it has no such control.
    case unsupported

    static let length = 11
    static let source: UInt8 = 0x6E
    static let lengthByte: UInt8 = 0x80 | 8
    static let opcode: UInt8 = 0x02
    static let checksumSeed: UInt8 = 0x50
    static let noError: UInt8 = 0x00
    static let unsupportedCode: UInt8 = 0x01

    /// Nil for anything that is not a well-formed reply to `command`: short, corrupt, all
    /// zeros, another control's stale reply, or an unknown result code.
    static func parse(_ reply: [UInt8], command: UInt8) -> Self? {
        guard reply.count == length,
              reply[0] == source, reply[1] == lengthByte, reply[2] == opcode, reply[4] == command,
              reply.dropLast().reduce(checksumSeed, ^) == reply[length - 1] else { return nil }
        switch reply[3] {
        case noError:
            let maximum = UInt16(reply[6]) << 8 | UInt16(reply[7])
            let current = UInt16(reply[8]) << 8 | UInt16(reply[9])
            return .value(current: current, maximum: maximum)
        case unsupportedCode:
            return .unsupported
        default:
            return nil
        }
    }
}

/// What a read came back with.
public enum MonitorDDCReadResult: Equatable, Sendable {
    case value(current: UInt16, maximum: UInt16)
    case unsupported
    /// No well-formed reply within the attempts.
    case noReply
}

/// The I2C bus one display's reads go over: the display's IOAVService, or a fake in tests.
protocol MonitorDDCBus: AnyObject {
    /// Puts the request on the bus; false when the bus refused it.
    func send(_ request: MonitorDDCGetRequest) -> Bool
    /// The reply bytes, or nil when the bus read failed.
    func readReply(count: Int) -> [UInt8]?
    func sleep(microseconds: UInt32)
}

/// Reads one VCP control: the standard checksum first, the legacy one only when the standard
/// one got no well-formed reply. Both share upstream's attempt budget, so a monitor that never
/// answers costs what it did before (``upstreamWorstCaseMicroseconds``). Blocking: callers keep
/// it off the main thread, as `FeatureMonitorControl`'s DDC queue does.
struct MonitorDDCVCPReader {
    static let displayAddress: UInt8 = 0x6E
    static let hostAddress: UInt8 = 0x51

    /// Upstream's defaults (`Arm64DDC.performDDCCommunication`): each attempt sends the request
    /// twice, 10 ms before each send, waits 50 ms for the reply, and 20 ms after a miss.
    static let writeCycles = 2
    static let writeSleepMicroseconds: UInt32 = 10_000
    static let replyWaitMicroseconds: UInt32 = 50_000
    static let retrySleepMicroseconds: UInt32 = 20_000
    /// Upstream makes 5 attempts; the standard checksum takes 3 of them and the fallback 2.
    static let upstreamAttempts = 5
    static let standardAttempts = 3

    static func attempts(for checksum: MonitorDDCChecksum) -> Int {
        switch checksum {
        case .standard: standardAttempts
        case .legacy: upstreamAttempts - standardAttempts
        }
    }

    static var attemptMicroseconds: UInt64 {
        UInt64(writeCycles) * UInt64(writeSleepMicroseconds) + UInt64(replyWaitMicroseconds)
            + UInt64(retrySleepMicroseconds)
    }

    /// What upstream's read waits for a monitor that never answers: 450 ms.
    static var upstreamWorstCaseMicroseconds: UInt64 {
        UInt64(upstreamAttempts) * attemptMicroseconds
    }

    let bus: any MonitorDDCBus

    func read(command: UInt8) -> MonitorDDCReadResult {
        for checksum in MonitorDDCChecksum.allCases {
            let request = MonitorDDCGetRequest(command: command, checksum: checksum)
            for _ in 0..<Self.attempts(for: checksum) {
                if let reply = attempt(request) {
                    switch reply {
                    case let .value(current, maximum): return .value(current: current, maximum: maximum)
                    case .unsupported: return .unsupported
                    }
                }
                bus.sleep(microseconds: Self.retrySleepMicroseconds)
            }
        }
        return .noReply
    }

    /// Listens even when the bus reported the send failed, as upstream does: only a
    /// well-formed reply counts, whatever the bus said.
    private func attempt(_ request: MonitorDDCGetRequest) -> MonitorDDCReply? {
        for _ in 0..<Self.writeCycles {
            bus.sleep(microseconds: Self.writeSleepMicroseconds)
            _ = bus.send(request)
        }
        bus.sleep(microseconds: Self.replyWaitMicroseconds)
        return bus.readReply(count: MonitorDDCReply.length).flatMap { MonitorDDCReply.parse($0, command: request.command) }
    }
}

/// The real bus: the display's IOAVService at DDC/CI's I2C address.
final class MonitorIOAVServiceDDCBus: MonitorDDCBus {
    private let service: IOAVService

    init(service: IOAVService) {
        self.service = service
    }

    func send(_ request: MonitorDDCGetRequest) -> Bool {
        var packet = request.bytes
        return IOAVServiceWriteI2C(service, UInt32(ARM64_DDC_7BIT_ADDRESS), UInt32(MonitorDDCVCPReader.hostAddress),
                                   &packet, UInt32(packet.count)) == 0
    }

    func readReply(count: Int) -> [UInt8]? {
        var reply = [UInt8](repeating: 0, count: count)
        guard IOAVServiceReadI2C(service, UInt32(ARM64_DDC_7BIT_ADDRESS), 0, &reply, UInt32(count)) == 0 else { return nil }
        return reply
    }

    func sleep(microseconds: UInt32) {
        usleep(microseconds)
    }
}
#endif
