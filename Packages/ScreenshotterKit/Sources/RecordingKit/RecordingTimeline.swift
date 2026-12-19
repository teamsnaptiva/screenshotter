import CoreMedia
import os

/// Maps host-clock timestamps of captured samples onto the recording's own timeline, which starts at zero with the
/// first video frame and skips paused stretches so the movie plays continuously.
public struct RecordingTimeline: Sendable {
    /// Host time of the first video frame.
    public private(set) var origin: CMTime?
    /// Total paused time so far.
    public private(set) var pausedDuration: CMTime = .zero
    /// Host time at which the current pause started.
    public private(set) var pauseStartedAt: CMTime?
    /// Host time at which recording ended.
    public private(set) var endedAt: CMTime?

    public init() {}

    public var hasStarted: Bool { origin != nil }
    public var isPaused: Bool { pauseStartedAt != nil }

    /// Anchors the timeline to the host time of the first video frame.
    public mutating func start(at hostTime: CMTime) {
        guard origin == nil else { return }
        origin = hostTime
    }

    public mutating func pause(at hostTime: CMTime) {
        guard pauseStartedAt == nil, endedAt == nil else { return }
        pauseStartedAt = hostTime
    }

    public mutating func resume(at hostTime: CMTime) {
        guard let started = pauseStartedAt else { return }
        // A pause that began before the first frame does not count: the movie had not started yet.
        let effectiveStart = origin.map { CMTimeMaximum(started, $0) } ?? hostTime
        if hostTime > effectiveStart {
            pausedDuration = pausedDuration + (hostTime - effectiveStart)
        }
        pauseStartedAt = nil
    }

    /// Marks the end of the recording; later samples are ignored.
    public mutating func end(at hostTime: CMTime) {
        if pauseStartedAt != nil { resume(at: hostTime) }
        endedAt = hostTime
    }

    /// The movie time of a sample captured at `hostTime`, or nil when it falls before the start, inside a pause or
    /// after the end.
    public func movieTime(forHostTime hostTime: CMTime) -> CMTime? {
        guard let origin, hostTime >= origin else { return nil }
        if let pauseStartedAt, hostTime >= pauseStartedAt { return nil }
        if let endedAt, hostTime > endedAt { return nil }
        return hostTime - origin - pausedDuration
    }

    /// Recorded (unpaused) time at `hostTime`.
    public func recordedDuration(at hostTime: CMTime) -> CMTime {
        guard let origin else { return .zero }
        let reference = endedAt ?? pauseStartedAt ?? hostTime
        let elapsed = CMTimeMaximum(.zero, CMTimeMinimum(reference, hostTime) - origin)
        return CMTimeMaximum(.zero, elapsed - pausedDuration)
    }
}

/// The host clock all sources are stamped with.
public enum HostClock {
    public static var now: CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

    /// Converts a timestamp from `clock` to the host clock.
    public static func convert(_ time: CMTime, from clock: CMClock?) -> CMTime {
        guard let clock, time.isValid else { return time }
        let host = CMClockGetHostTimeClock()
        if CFEqual(clock, host) { return time }
        return CMSyncConvertTime(time, from: clock, to: host)
    }
}

/// A timeline shared by every writer and the event recorder of one recording, safe to use from any thread.
public final class SharedTimeline: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: RecordingTimeline())

    public init() {}

    public var hasStarted: Bool { state.withLock { $0.hasStarted } }
    public var isPaused: Bool { state.withLock { $0.isPaused } }

    /// Anchors the timeline if it has not started and is not paused; returns whether it is running.
    @discardableResult
    public func startIfNeeded(at hostTime: CMTime) -> Bool {
        state.withLock { timeline in
            if !timeline.hasStarted {
                guard !timeline.isPaused else { return false }
                timeline.start(at: hostTime)
            }
            return true
        }
    }

    public func pause(at hostTime: CMTime) { state.withLock { $0.pause(at: hostTime) } }
    public func resume(at hostTime: CMTime) { state.withLock { $0.resume(at: hostTime) } }
    public func end(at hostTime: CMTime) { state.withLock { $0.end(at: hostTime) } }

    public func movieTime(forHostTime hostTime: CMTime) -> CMTime? {
        state.withLock { $0.movieTime(forHostTime: hostTime) }
    }

    public func recordedDuration(at hostTime: CMTime) -> CMTime {
        state.withLock { $0.recordedDuration(at: hostTime) }
    }
}
