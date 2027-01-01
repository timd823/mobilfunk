import Foundation

/// Without Wi-Fi the iPhone's own service only answers while mobile data is off. Once connected,
/// it may be on again. This decides when to ask for what.
public struct MobileDataGuide: Equatable, Sendable {
    public enum Phase: Equatable, Sendable { case turnOff, connecting, turnOn }
    public enum Network: Sendable { case wifi, cellular, none }

    public private(set) var phase: Phase?
    /// When the current phase began.
    public private(set) var since = Date.distantPast

    /// It sometimes works without all this, so give the connection a moment.
    static let patience: TimeInterval = 6
    /// After this the person should hear that something else is wrong.
    static let limit: TimeInterval = 25

    private var waitingSince: Date?
    private var quietUntil = Date.distantPast
    /// The person says that mobile data is off, whatever iOS reports.
    private var insists = false

    public init() {}

    public func isStuck(at now: Date) -> Bool { phase == .connecting && now.timeIntervalSince(since) > Self.limit }

    /// `wanted` = recording is on and LocalDevVPN is connected. Returns true when the connection
    /// should be tried afresh.
    public mutating func step(network: Network, wanted: Bool, connected: Bool, at now: Date) -> Bool {
        guard wanted || phase != nil && phase != .turnOff else {
            finish()
            return false
        }
        switch phase {
        case nil:
            guard !connected, network == .cellular else {
                waitingSince = nil
                if network == .wifi { quietUntil = .distantPast }
                return false
            }
            let begin = waitingSince ?? now
            waitingSince = begin
            if now.timeIntervalSince(begin) >= Self.patience, now >= quietUntil { enter(.turnOff, now) }
            return false
        case .turnOff:
            if connected { finish(); return false }
            if network == .cellular { return false }
            if network == .wifi { finish() } else { enter(.connecting, now) }
            return true
        case .connecting:
            if connected {
                if network == .wifi { finish() } else { enter(.turnOn, now) }
                return false
            }
            if network == .wifi { finish(); return true }
            if network == .cellular, !insists { enter(.turnOff, now) }
            return false
        case .turnOn:
            if !connected, network == .none { enter(.connecting, now); return true }
            // If the connection does not survive, asking again at once would be a loop.
            if network == .wifi || network == .cellular && !insists { close(at: now) }
            return false
        }
    }

    /// Asked for by the person.
    public mutating func open(at now: Date) {
        finish()
        enter(.turnOff, now)
    }

    /// "I turned it off", for when iOS does not report it.
    public mutating func insist(at now: Date) {
        insists = true
        enter(.connecting, now)
    }

    /// Leaves the person alone for a while.
    public mutating func close(at now: Date) {
        finish()
        quietUntil = now.addingTimeInterval(300)
    }

    private mutating func enter(_ new: Phase, _ now: Date) {
        phase = new
        since = now
        if new == .turnOff { insists = false }
    }

    private mutating func finish() {
        phase = nil
        waitingSince = nil
        insists = false
    }
}
