import Foundation

/// Turns recognized words into readable caption lines and writes subtitle files.
public enum CaptionBuilder {
    /// Longest line in characters (the common broadcast limit).
    public static let maximumLineLength = 42
    /// Lines per caption.
    public static let maximumLines = 2
    /// A silence this long ends a caption.
    public static let pauseThreshold = 0.6
    /// Captions stay at least this long so they can be read.
    public static let minimumDuration = 0.9

    /// Groups words into captions: a caption ends at a pause, at sentence end when it is half full, or when it would
    /// not fit in two lines.
    public static func captions(from words: [CaptionWord]) -> [Caption] {
        let sorted = words.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }.sorted { $0.start < $1.start }
        var captions: [Caption] = []
        var current: [CaptionWord] = []
        func flush() {
            guard let first = current.first, let last = current.last else { return }
            let text = lines(for: current.map(\.text)).joined(separator: "\n")
            captions.append(Caption(start: first.start, end: max(last.end, first.start + minimumDuration), text: text, words: current))
            current.removeAll()
        }
        for word in sorted {
            if let last = current.last {
                let pause = word.start - last.end
                let candidate = current.map(\.text) + [word.text]
                let endsSentence = [".", "?", "!"].contains { last.text.hasSuffix($0) }
                let length = current.map(\.text).joined(separator: " ").count
                if pause > pauseThreshold || lines(for: candidate).count > maximumLines
                    || (endsSentence && length > maximumLineLength / 2)
                {
                    flush()
                }
            }
            current.append(word)
        }
        flush()
        // Make sure captions never overlap after the minimum duration stretch.
        for index in captions.indices.dropLast() where captions[index].end > captions[index + 1].start {
            captions[index].end = captions[index + 1].start
        }
        return captions
    }

    /// Breaks words into lines of at most `maximumLineLength` characters.
    static func lines(for words: [String]) -> [String] {
        var lines: [String] = []
        var line = ""
        for word in words {
            let candidate = line.isEmpty ? word : line + " " + word
            if candidate.count > maximumLineLength, !line.isEmpty {
                lines.append(line)
                line = word
            } else {
                line = candidate
            }
        }
        if !line.isEmpty { lines.append(line) }
        return lines
    }

    // MARK: - Files

    /// Captions on the edited movie's timeline (cut parts dropped, speed changes and cards applied).
    public static func movieCaptions(_ captions: [Caption], timeline: EditTimeline) -> [(start: Double, end: Double, text: String)] {
        captions.compactMap { caption in
            // A caption that starts inside a cut moves to the next kept moment.
            let start =
                timeline.movieTime(forSourceTime: caption.start)
                ?? timeline.pieces.first { $0.sourceStart > caption.start && $0.sourceStart < caption.end }.map(\.movieStart)
            guard let start else { return nil }
            let end =
                timeline.movieTime(forSourceTime: caption.end)
                ?? timeline.pieces.last { $0.sourceEnd < caption.end && $0.sourceEnd > caption.start }.map(\.movieEnd)
                ?? start + minimumDuration
            return end > start ? (start, end, caption.text) : nil
        }
    }

    /// SubRip (.srt).
    public static func srt(_ captions: [(start: Double, end: Double, text: String)]) -> String {
        captions.enumerated().map { index, caption in
            "\(index + 1)\n\(timestamp(caption.start, separator: ",")) --> \(timestamp(caption.end, separator: ","))\n\(caption.text)\n"
        }.joined(separator: "\n")
    }

    /// WebVTT (.vtt).
    public static func webVTT(_ captions: [(start: Double, end: Double, text: String)]) -> String {
        "WEBVTT\n\n"
            + captions.map { caption in
                "\(timestamp(caption.start, separator: ".")) --> \(timestamp(caption.end, separator: "."))\n\(caption.text)\n"
            }.joined(separator: "\n")
    }

    static func timestamp(_ seconds: Double, separator: String) -> String {
        let milliseconds = Int((max(0, seconds) * 1000).rounded())
        let hours = milliseconds / 3_600_000
        let minutes = (milliseconds / 60_000) % 60
        let secs = (milliseconds / 1000) % 60
        return String(format: "%02d:%02d:%02d%@%03d", hours, minutes, secs, separator, milliseconds % 1000)
    }

    /// Chapter list for video descriptions ("0:00 Intro").
    public static func chapterList(_ chapters: [Chapter], timeline: EditTimeline) -> String {
        var lines: [(Double, String)] = chapters.compactMap { chapter in
            timeline.movieTime(forSourceTime: chapter.time).map { ($0, chapter.title) }
        }
        lines.sort { $0.0 < $1.0 }
        // Video sites expect the list to start at 0:00.
        if let first = lines.first, first.0 > 0.5 { lines.insert((0, "Intro"), at: 0) }
        return lines.map { time, title in
            let total = Int(time)
            let label =
                total >= 3600
                ? String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60) : String(format: "%d:%02d", total / 60, total % 60)
            return "\(label) \(title)"
        }.joined(separator: "\n")
    }
}

/// Finds stretches where nothing happens, for speeding them up.
public enum PauseDetector {
    /// Quiet, motionless stretches of at least `minimumLength` seconds (recording seconds).
    ///
    /// - Parameters:
    ///   - levels: audio peaks (0…1) spread evenly over the recording; empty when it has no audio.
    public static func pauses(events: [RecordingEvent], levels: [Float], duration: Double, minimumLength: Double = 2) -> [ClosedRange<Double>] {
        guard duration > minimumLength else { return [] }
        // Activity: every pointer move, click or key keeps the half second around it busy.
        var busy: [ClosedRange<Double>] = events.compactMap { event in
            switch event.kind {
            case .pointer, .click, .release, .key: max(0, event.t - 0.5)...min(duration, event.t + 0.5)
            case .cursor: nil
            }
        }
        if !levels.isEmpty {
            let sorted = levels.sorted()
            let noiseFloor = sorted[sorted.count / 10]
            let threshold = max(0.08, noiseFloor * 3)
            let step = duration / Double(levels.count)
            for (index, level) in levels.enumerated() where level > threshold {
                busy.append(max(0, Double(index) * step - 0.3)...min(duration, Double(index + 1) * step + 0.3))
            }
        }
        busy.sort { $0.lowerBound < $1.lowerBound }
        var pauses: [ClosedRange<Double>] = []
        var cursor = 0.0
        for range in busy {
            if range.lowerBound - cursor >= minimumLength { pauses.append(cursor...range.lowerBound) }
            cursor = max(cursor, range.upperBound)
        }
        if duration - cursor >= minimumLength { pauses.append(cursor...duration) }
        // Keep a short lead-in and lead-out so speed changes do not feel abrupt.
        return pauses.compactMap { pause in
            let trimmed = (pause.lowerBound + 0.3)...(pause.upperBound - 0.3)
            return trimmed.upperBound - trimmed.lowerBound >= minimumLength - 0.6 ? trimmed : nil
        }
    }
}
