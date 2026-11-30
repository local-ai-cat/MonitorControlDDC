#if os(macOS)
import Testing
@testable import MonitorControlDDC

/// 30 Nov 2026, a read-only probe on the M5 against an MSI MPG321UX OLED: a one-byte VCP read
/// whose checksum starts from 0x6E got no valid reply in 12 tries; the DDC/CI standard 0x6E ^ 0x51
/// got one every time (volume 50/100, mute 2/2, brightness 73/100). After a rejected request the
/// monitor answered with its PREVIOUS reply, checksum intact, so a checksum-only check could
/// return the volume as mute.
@Suite("Arm64 DDC VCP read")
struct MonitorDDCVCPReadTests {
    /// The volume reply the probe got back, byte for byte.
    static let volumeReply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x62, 0x00, 0x00, 0x64, 0x00, 0x32, 0x80]
    /// Mute 2 of 2 and brightness 73 of 100 in the same shape, checksums from the DDC/CI rule.
    static let muteReply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x8D, 0x00, 0x00, 0x02, 0x00, 0x02, 0x39]
    static let brightnessReply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x49, 0x89]
    /// Result code 1: the monitor has no such control.
    static let unsupportedVolumeReply: [UInt8] = [0x6E, 0x88, 0x02, 0x01, 0x62, 0x00, 0x00, 0x00, 0x00, 0x00, 0xD7]

    static let volume: UInt8 = 0x62
    static let mute: UInt8 = 0x8D
    static let brightness: UInt8 = 0x10

    /// A monitor on a fake I2C bus: answers a request whose checksum it accepts, and repeats its
    /// last reply (as the MSI did) to one it rejects.
    final class FakeMonitor: MonitorDDCBus {
        var accepts: (MonitorDDCGetRequest) -> Bool
        var replies: [UInt8: [UInt8]]
        var lastReply: [UInt8]
        /// Replies handed out in order instead of `replies`, when set.
        var scripted: [[UInt8]?]?
        var writeFails = false
        private(set) var requests: [MonitorDDCGetRequest] = []
        private(set) var reads = 0
        private(set) var slept: UInt64 = 0

        init(accepts: @escaping (MonitorDDCGetRequest) -> Bool = { $0.checksum == .standard },
             replies: [UInt8: [UInt8]] = [:], lastReply: [UInt8] = Array(repeating: 0, count: 11)) {
            self.accepts = accepts
            self.replies = replies
            self.lastReply = lastReply
        }

        func send(_ request: MonitorDDCGetRequest) -> Bool {
            requests.append(request)
            if !writeFails, accepts(request), let reply = replies[request.command] {
                lastReply = reply
            }
            return !writeFails
        }

        func readReply(count: Int) -> [UInt8]? {
            reads += 1
            if var scripted {
                let next = scripted.isEmpty ? nil : scripted.removeFirst()
                self.scripted = scripted
                return next
            }
            return lastReply
        }

        func sleep(microseconds: UInt32) {
            slept += UInt64(microseconds)
        }
    }

    // MARK: Request

    @Test("the request is a Get VCP Feature packet, standard checksum first")
    func requestBytes() {
        #expect(MonitorDDCGetRequest(command: Self.volume, checksum: .standard).bytes == [0x82, 0x01, 0x62, 0xDE])
        #expect(MonitorDDCGetRequest(command: Self.volume, checksum: .legacy).bytes == [0x82, 0x01, 0x62, 0x8F])
        #expect(MonitorDDCGetRequest(command: Self.brightness, checksum: .standard).bytes == [0x82, 0x01, 0x10, 0xAC])
        #expect(MonitorDDCChecksum.allCases == [.standard, .legacy])
    }

    // MARK: Reply

    @Test("the probe's real volume reply parses: 50 of 100")
    func realVolumeReply() {
        #expect(MonitorDDCReply.parse(Self.volumeReply, command: Self.volume) == .value(current: 50, maximum: 100))
        #expect(MonitorDDCReply.parse(Self.muteReply, command: Self.mute) == .value(current: 2, maximum: 2))
        #expect(MonitorDDCReply.parse(Self.brightnessReply, command: Self.brightness) == .value(current: 73, maximum: 100))
    }

    @Test("unsupported is unsupported, not 0")
    func unsupported() {
        #expect(MonitorDDCReply.parse(Self.unsupportedVolumeReply, command: Self.volume) == .unsupported)
    }

    @Test("a reply for another control (the stale volume reply read as mute) is no reply")
    func wrongVCPCode() {
        #expect(MonitorDDCReply.parse(Self.volumeReply, command: Self.mute) == nil)
    }

    @Test("short, corrupt, all-zero, wrong source, wrong length, wrong op and unknown result codes are no reply")
    func invalidReplies() {
        #expect(MonitorDDCReply.parse(Array(Self.volumeReply.prefix(10)), command: Self.volume) == nil)
        #expect(MonitorDDCReply.parse([], command: Self.volume) == nil)
        var corrupt = Self.volumeReply
        corrupt[9] = 0x33
        #expect(MonitorDDCReply.parse(corrupt, command: Self.volume) == nil)
        #expect(MonitorDDCReply.parse(Array(repeating: 0, count: 11), command: Self.volume) == nil)
        #expect(MonitorDDCReply.parse(Self.resealed(Self.volumeReply, at: 0, to: 0x6F), command: Self.volume) == nil)
        #expect(MonitorDDCReply.parse(Self.resealed(Self.volumeReply, at: 1, to: 0x87), command: Self.volume) == nil)
        #expect(MonitorDDCReply.parse(Self.resealed(Self.volumeReply, at: 2, to: 0x01), command: Self.volume) == nil)
        #expect(MonitorDDCReply.parse(Self.resealed(Self.volumeReply, at: 3, to: 0x02), command: Self.volume) == nil)
        #expect(MonitorDDCReply.parse(Self.volumeReply + [0x00], command: Self.volume) == nil)
    }

    /// `reply` with one byte changed and its checksum made valid again, so only that byte is wrong.
    static func resealed(_ reply: [UInt8], at index: Int, to value: UInt8) -> [UInt8] {
        var bytes = reply
        bytes[index] = value
        bytes[bytes.count - 1] = bytes.dropLast().reduce(UInt8(0x50), ^)
        return bytes
    }

    // MARK: Reading

    @Test("the MSI: the standard checksum reads volume, mute and brightness on the first try")
    func standardChecksumReads() {
        let monitor = FakeMonitor(replies: [Self.volume: Self.volumeReply, Self.mute: Self.muteReply,
                                            Self.brightness: Self.brightnessReply])
        let reader = MonitorDDCVCPReader(bus: monitor)
        #expect(reader.read(command: Self.volume) == .value(current: 50, maximum: 100))
        #expect(reader.read(command: Self.mute) == .value(current: 2, maximum: 2))
        #expect(reader.read(command: Self.brightness) == .value(current: 73, maximum: 100))
        #expect(monitor.requests.allSatisfy { $0.checksum == .standard })
        #expect(monitor.reads == 3)
    }

    @Test("a monitor that answers only the old checksum still reads, after the standard one gets no valid reply")
    func legacyFallback() {
        let monitor = FakeMonitor(accepts: { $0.checksum == .legacy }, replies: [Self.volume: Self.volumeReply])
        let reader = MonitorDDCVCPReader(bus: monitor)
        #expect(reader.read(command: Self.volume) == .value(current: 50, maximum: 100))
        let standard = monitor.requests.filter { $0.checksum == .standard }
        #expect(standard.count == MonitorDDCVCPReader.attempts(for: .standard) * MonitorDDCVCPReader.writeCycles)
        #expect(monitor.requests.last?.checksum == .legacy)
    }

    @Test("a stale reply after a rejected request is never taken for the control asked")
    func staleReplyIsRejected() {
        // The last thing the monitor said was the volume; it rejects every mute request.
        let monitor = FakeMonitor(accepts: { $0.command != Self.mute }, replies: [Self.volume: Self.volumeReply],
                                  lastReply: Self.volumeReply)
        let reader = MonitorDDCVCPReader(bus: monitor)
        #expect(reader.read(command: Self.mute) == .noReply)
    }

    @Test("unsupported stops at once and does not try the old checksum")
    func unsupportedStops() {
        let monitor = FakeMonitor(replies: [Self.volume: Self.unsupportedVolumeReply])
        let reader = MonitorDDCVCPReader(bus: monitor)
        #expect(reader.read(command: Self.volume) == .unsupported)
        #expect(monitor.requests.count == MonitorDDCVCPReader.writeCycles)
        #expect(monitor.requests.allSatisfy { $0.checksum == .standard })
    }

    @Test("a corrupt reply is retried; the next good one is used")
    func corruptThenGood() {
        var corrupt = Self.volumeReply
        corrupt[10] ^= 0xFF
        let monitor = FakeMonitor(replies: [Self.volume: Self.volumeReply])
        monitor.scripted = [corrupt, Array(repeating: 0, count: 11), Self.volumeReply]
        let reader = MonitorDDCVCPReader(bus: monitor)
        #expect(reader.read(command: Self.volume) == .value(current: 50, maximum: 100))
        #expect(monitor.reads == 3)
    }

    @Test("a short or failed bus read is no reply")
    func shortAndFailedReads() {
        let short = FakeMonitor()
        short.scripted = Array(repeating: Array(Self.volumeReply.prefix(6)), count: 10)
        #expect(MonitorDDCVCPReader(bus: short).read(command: Self.volume) == .noReply)
        let failed = FakeMonitor()
        failed.scripted = Array(repeating: nil, count: 10)
        #expect(MonitorDDCVCPReader(bus: failed).read(command: Self.volume) == .noReply)
    }

    @Test("a read sends only Get VCP Feature requests, never a Set")
    func readNeverWrites() {
        let monitor = FakeMonitor(accepts: { _ in false })
        _ = MonitorDDCVCPReader(bus: monitor).read(command: Self.volume)
        #expect(!monitor.requests.isEmpty)
        #expect(monitor.requests.allSatisfy { $0.bytes[0] == 0x82 && $0.bytes[1] == 0x01 && $0.bytes[2] == Self.volume })
    }

    /// Today (upstream `Arm64DDC.read` with its defaults): 5 attempts, each two writes 10 ms
    /// apart, a 50 ms wait for the reply and 20 ms after a miss: 450 ms of waiting for a
    /// monitor that never answers. The fallback shares that budget instead of adding to it.
    @Test("a monitor that never answers: bounded attempts and no longer than today")
    func boundedWorstCase() {
        let silent = FakeMonitor()
        silent.scripted = Array(repeating: nil, count: 100)
        let reader = MonitorDDCVCPReader(bus: silent)
        #expect(reader.read(command: Self.volume) == .noReply)
        #expect(silent.reads == 5)
        #expect(silent.requests.count == 10)
        #expect(silent.slept == MonitorDDCVCPReader.upstreamWorstCaseMicroseconds)
        #expect(MonitorDDCVCPReader.upstreamWorstCaseMicroseconds == 450_000)

        let deaf = FakeMonitor()
        deaf.writeFails = true
        deaf.scripted = Array(repeating: nil, count: 100)
        #expect(MonitorDDCVCPReader(bus: deaf).read(command: Self.volume) == .noReply)
        #expect(deaf.slept <= MonitorDDCVCPReader.upstreamWorstCaseMicroseconds)
    }
}
#endif
