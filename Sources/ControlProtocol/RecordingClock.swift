import Foundation

/// Maps capture time (host-clock seconds) onto the recording's own timeline,
/// which excludes every paused stretch. Video and audio both go through this
/// one mapping, so they stay aligned however often the user pauses.
public struct RecordingClock: Sendable {
    /// Total paused seconds up to the most recent resume.
    public private(set) var pausedTotal: Double = 0
    public private(set) var pauseBegan: Double?
    private var resumedAt: Double?
    private var anchor: Double?

    public init() {}

    public var isPaused: Bool { pauseBegan != nil }

    /// `now` is when the first video frame was captured: time zero. Pauses before it don't count.
    public mutating func start(at now: Double) {
        anchor = now
        pausedTotal = 0
        resumedAt = nil
        if pauseBegan != nil { pauseBegan = now }
    }

    public mutating func pause(at now: Double) {
        guard pauseBegan == nil else { return }
        pauseBegan = now
    }

    public mutating func resume(at now: Double) {
        guard let began = pauseBegan else { return }
        pausedTotal += max(0, now - began)
        pauseBegan = nil
        resumedAt = now
    }

    /// Recorded seconds so far, frozen while paused.
    public func elapsed(at now: Double) -> Double {
        guard let anchor else { return 0 }
        return max(0, (pauseBegan ?? now) - anchor - pausedTotal)
    }

    /// Seconds to subtract from the timestamp of a sample captured at `time`,
    /// or nil when it was captured during a pause and must be dropped. Samples
    /// arrive slightly late, so one from the pause can turn up after resuming.
    public func offset(forSampleAt time: Double) -> Double? {
        guard pauseBegan == nil else { return nil }
        if let resumedAt, time < resumedAt { return nil }
        return pausedTotal
    }
}
