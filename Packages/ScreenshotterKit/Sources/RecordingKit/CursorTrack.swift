import CoreGraphics
import Foundation

/// The pointer path of a studio recording, resampled at a fixed rate and smoothed.
///
/// Smoothing is a critically damped spring run once over the whole recording, so it is deterministic: the preview and
/// every export draw exactly the same path. Around clicks the path is pulled back onto the real position so a click
/// never lands next to the button it pressed.
public struct CursorTrack: Sendable {
    /// Samples per second of the resampled path.
    public static let rate: Double = 120

    /// Normalized positions (0…1), one per 1/rate seconds from 0.
    public let raw: [CGPoint]
    public let smoothed: [CGPoint]
    /// A much slower path that zooms follow, so the view drifts instead of chasing every movement.
    public let focus: [CGPoint]
    /// Seconds since the pointer last moved, per sample (for hiding an idle pointer).
    public let idle: [Double]
    public let duration: Double

    /// - Parameters:
    ///   - smoothing: 0 follows raw movement; 1 glides very smoothly.
    public init(events: [RecordingEvent], duration: Double, smoothing: CGFloat) {
        self.duration = max(0, duration)
        let count = max(1, Int((self.duration * Self.rate).rounded(.up)) + 1)
        let positional: Set<RecordingEvent.Kind> = [.pointer, .click, .release]
        let pointerEvents = events.filter { (event: RecordingEvent) -> Bool in
            positional.contains(event.kind) && event.point != nil
        }
        .sorted { (a: RecordingEvent, b: RecordingEvent) -> Bool in a.t < b.t }
        var raw = [CGPoint](repeating: pointerEvents.first?.point ?? CGPoint(x: 0.5, y: 0.5), count: count)
        var idle = [Double](repeating: 0, count: count)
        var eventIndex = 0
        var current = raw[0]
        var lastMove = 0.0
        for index in 0..<count {
            let t = Double(index) / Self.rate
            while eventIndex < pointerEvents.count, pointerEvents[eventIndex].t <= t {
                if let point = pointerEvents[eventIndex].point {
                    if point != current { lastMove = pointerEvents[eventIndex].t }
                    current = point
                }
                eventIndex += 1
            }
            raw[index] = current
            idle[index] = t - lastMove
        }
        self.raw = raw
        self.idle = idle

        let clickTimes: [Double] = events.compactMap { (event: RecordingEvent) -> Double? in event.kind == .click ? event.t : nil }
        smoothed = Self.spring(raw, frequency: Self.frequency(for: smoothing), anchorTimes: clickTimes)
        focus = Self.spring(raw, frequency: 0.9, anchorTimes: [])
    }

    /// Natural frequency (Hz) of the smoothing spring: higher follows more tightly.
    static func frequency(for smoothing: CGFloat) -> Double {
        let clamped = Double(min(1, max(0, smoothing)))
        return 30 - clamped * 27
    }

    /// Runs a critically damped spring over `points`. Within 120 ms of an anchor time the output blends back onto
    /// the input so it matches exactly at the anchor.
    static func spring(_ points: [CGPoint], frequency: Double, anchorTimes: [Double]) -> [CGPoint] {
        guard let first = points.first else { return [] }
        let dt = 1 / rate
        let omega = 2 * Double.pi * frequency
        var position = first
        var velocity = CGPoint.zero
        var output = [CGPoint]()
        output.reserveCapacity(points.count)
        let anchors = anchorTimes.sorted()
        var anchorIndex = 0
        for (index, target) in points.enumerated() {
            // Exact step of a critically damped spring toward `target` (stable for any frequency).
            let (x, vx) = step(position.x, velocity.x, target: target.x, omega: omega, dt: dt)
            let (y, vy) = step(position.y, velocity.y, target: target.y, omega: omega, dt: dt)
            position = CGPoint(x: x, y: y)
            velocity = CGPoint(x: vx, y: vy)
            let t = Double(index) * dt
            while anchorIndex < anchors.count, anchors[anchorIndex] < t - 0.12 { anchorIndex += 1 }
            var blended = position
            if anchorIndex < anchors.count {
                let distance = abs(anchors[anchorIndex] - t)
                if distance < 0.12 {
                    let weight = 1 - distance / 0.12
                    let eased = weight * weight * (3 - 2 * weight)
                    blended = CGPoint(x: position.x + (target.x - position.x) * eased, y: position.y + (target.y - position.y) * eased)
                }
            }
            output.append(blended)
        }
        return output
    }

    /// One exact step of x'' = ω²(target − x) − 2ω x'.
    static func step(_ x: Double, _ v: Double, target: Double, omega: Double, dt: Double) -> (Double, Double) {
        let offset = x - target
        let decay = exp(-omega * dt)
        let temp = (v + omega * offset) * dt
        return (target + (offset + temp) * decay, (v - omega * temp) * decay)
    }

    private func sample(_ values: [CGPoint], at time: Double) -> CGPoint {
        guard !values.isEmpty else { return CGPoint(x: 0.5, y: 0.5) }
        let position = min(Double(values.count - 1), max(0, time * Self.rate))
        let lower = Int(position.rounded(.down))
        let upper = min(values.count - 1, lower + 1)
        let fraction = position - Double(lower)
        let a = values[lower]
        let b = values[upper]
        return CGPoint(x: a.x + (b.x - a.x) * fraction, y: a.y + (b.y - a.y) * fraction)
    }

    public func position(at time: Double) -> CGPoint { sample(smoothed, at: time) }
    public func rawPosition(at time: Double) -> CGPoint { sample(raw, at: time) }
    public func focusPosition(at time: Double) -> CGPoint { sample(focus, at: time) }

    public func idleTime(at time: Double) -> Double {
        guard !idle.isEmpty else { return 0 }
        return idle[min(idle.count - 1, max(0, Int((time * Self.rate).rounded())))]
    }
}

/// Suggests zoom segments from clicks and typing, the way a person editing the video would.
public enum ZoomPlanner {
    /// Default magnification of suggested zooms.
    public static let defaultScale: CGFloat = 1.8

    /// Zoom segments for a recording of `duration` seconds.
    public static func plan(events: [RecordingEvent], duration: Double, scale: CGFloat = defaultScale) -> [ZoomSegment] {
        // Each click asks for a look at the area shortly before and a while after it; typing keeps the view zoomed.
        var windows: [(start: Double, end: Double)] = []
        for event in events {
            switch event.kind {
            case .click: windows.append((event.t - 0.7, event.t + 2.2))
            case .key: windows.append((event.t - 0.5, event.t + 1.6))
            default: break
            }
        }
        guard !windows.isEmpty else { return [] }
        windows.sort { $0.start < $1.start }
        var merged: [(start: Double, end: Double)] = []
        for window in windows {
            if let last = merged.last, window.start - last.end < 1.2 {
                merged[merged.count - 1].end = max(last.end, window.end)
            } else {
                merged.append(window)
            }
        }
        return merged.compactMap { window in
            let start = max(0, window.start)
            let end = min(duration, max(window.end, start + 1.5))
            guard end - start >= 1 else { return nil }
            return ZoomSegment(start: start, end: end, scale: scale)
        }
    }

    /// Seconds a zoom takes to ease in or out.
    public static let transition: Double = 0.55

    /// Magnification at `time`, easing in and out at segment edges.
    public static func scale(at time: Double, segments: [ZoomSegment]) -> (scale: CGFloat, segment: ZoomSegment?) {
        for segment in segments where time >= segment.start && time <= segment.end {
            let ramp = min(transition, segment.duration / 2)
            let progress: Double
            if time < segment.start + ramp {
                progress = (time - segment.start) / ramp
            } else if time > segment.end - ramp {
                progress = (segment.end - time) / ramp
            } else {
                progress = 1
            }
            let eased = progress * progress * progress * (progress * (progress * 6 - 15) + 10)
            return (1 + (segment.scale - 1) * CGFloat(eased), segment)
        }
        return (1, nil)
    }

    /// The visible part of the content (normalized) for a magnification and focus point, kept inside the content.
    public static func viewport(scale: CGFloat, focus: CGPoint) -> CGRect {
        let size = 1 / max(1, scale)
        let x = min(1 - size, max(0, focus.x - size / 2))
        let y = min(1 - size, max(0, focus.y - size / 2))
        return CGRect(x: x, y: y, width: size, height: size)
    }
}
