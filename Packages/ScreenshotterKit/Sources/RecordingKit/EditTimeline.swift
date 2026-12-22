import Foundation

/// Maps between the edited movie's time and the recording's own time.
///
/// The movie is: an optional intro card, then the kept parts of the recording in order (each possibly played faster
/// or slower), then an optional outro card. Everything that belongs to the recording (pointer events, zooms, captions,
/// overlays) keeps recording time; only this type knows how the movie is assembled.
public struct EditTimeline: Equatable, Sendable {
    /// A continuous piece of the recording played at one rate.
    public struct Piece: Equatable, Sendable {
        /// Recording seconds.
        public var sourceStart: Double
        public var sourceEnd: Double
        public var rate: Double
        /// Movie seconds at which the piece starts.
        public var movieStart: Double

        public var sourceDuration: Double { sourceEnd - sourceStart }
        public var movieDuration: Double { sourceDuration / rate }
        public var movieEnd: Double { movieStart + movieDuration }
    }

    /// Where a movie time falls.
    public enum Position: Equatable, Sendable {
        /// Inside the intro card; progress 0…1.
        case intro(Double)
        /// Inside the recording at this recording time.
        case content(Double)
        /// Inside the outro card; progress 0…1.
        case outro(Double)
    }

    public let pieces: [Piece]
    public let introDuration: Double
    public let outroDuration: Double

    public init(keptRanges: [ClosedRange<Double>], speedSegments: [SpeedSegment], introDuration: Double, outroDuration: Double) {
        self.introDuration = max(0, introDuration)
        self.outroDuration = max(0, outroDuration)
        let speeds = speedSegments.filter { $0.end > $0.start && $0.rate > 0 }.sorted { $0.start < $1.start }
        var pieces: [Piece] = []
        var cursor = self.introDuration
        for range in keptRanges {
            // Split the kept range wherever a speed segment starts or ends.
            var boundaries: [Double] = [range.lowerBound, range.upperBound]
            for speed in speeds {
                if speed.start > range.lowerBound, speed.start < range.upperBound { boundaries.append(speed.start) }
                if speed.end > range.lowerBound, speed.end < range.upperBound { boundaries.append(speed.end) }
            }
            boundaries = Array(Set(boundaries)).sorted()
            for (start, end) in zip(boundaries, boundaries.dropFirst()) where end - start > 0.0005 {
                let middle = (start + end) / 2
                let rate = speeds.last { middle >= $0.start && middle < $0.end }?.rate ?? 1
                let piece = Piece(sourceStart: start, sourceEnd: end, rate: rate, movieStart: cursor)
                pieces.append(piece)
                cursor = piece.movieEnd
            }
        }
        self.pieces = pieces
    }

    /// Length of the recording part of the movie.
    public var contentDuration: Double { pieces.reduce(0) { $0 + $1.movieDuration } }

    /// Length of the whole movie.
    public var duration: Double { introDuration + contentDuration + outroDuration }

    public func position(atMovieTime time: Double) -> Position {
        if time < introDuration { return .intro(introDuration > 0 ? max(0, time) / introDuration : 1) }
        let contentEnd = introDuration + contentDuration
        if time >= contentEnd, outroDuration > 0 { return .outro(min(1, (time - contentEnd) / outroDuration)) }
        return .content(sourceTime(forMovieTime: time) ?? (pieces.last?.sourceEnd ?? 0))
    }

    /// The recording time shown at movie time `time`, or nil during a title card.
    public func sourceTime(forMovieTime time: Double) -> Double? {
        guard let first = pieces.first, let last = pieces.last else { return nil }
        if time < first.movieStart { return introDuration > 0 ? nil : first.sourceStart }
        for piece in pieces where time < piece.movieEnd {
            return piece.sourceStart + (time - piece.movieStart) * piece.rate
        }
        // At or past the end of the content (rounding, or the outro).
        return time <= last.movieEnd + 0.0005 || outroDuration == 0 ? last.sourceEnd : nil
    }

    /// The movie time at which recording time `source` plays, or nil when it was trimmed or cut.
    public func movieTime(forSourceTime source: Double) -> Double? {
        for piece in pieces where source >= piece.sourceStart && source <= piece.sourceEnd {
            return piece.movieStart + (source - piece.sourceStart) / piece.rate
        }
        return nil
    }

    /// The piece containing a recording time, if it is kept.
    public func piece(containingSourceTime source: Double) -> Piece? {
        pieces.first { source >= $0.sourceStart && source <= $0.sourceEnd }
    }
}
