@preconcurrency import AVFoundation
import Foundation
@preconcurrency import Speech

/// Transcribes a studio recording's microphone into timed words, entirely on this Mac.
public enum Transcriber {
    public enum TranscriptionError: LocalizedError, Equatable {
        case notAuthorized
        case unavailable(String)
        case noMicrophone

        public var errorDescription: String? {
            switch self {
            case .notAuthorized: "Speech recognition is not allowed."
            case .unavailable(let language): "On-device speech recognition is not available for \(language)."
            case .noMicrophone: "This recording has no microphone audio."
            }
        }
    }

    /// Languages this Mac can transcribe without a network connection.
    public static func availableLocales() -> [Locale] {
        SFSpeechRecognizer.supportedLocales()
            .filter { SFSpeechRecognizer(locale: $0)?.supportsOnDeviceRecognition == true }
            .sorted {
                ($0.localizedString(forIdentifier: $0.identifier) ?? $0.identifier) < ($1.localizedString(forIdentifier: $1.identifier) ?? $1.identifier)
            }
    }

    /// The best on-device language for the user's current language, if any.
    public static func preferredLocale() -> Locale? {
        let available = availableLocales()
        let current = Locale.current
        return available.first { $0.identifier == current.identifier }
            ?? available.first { $0.language.languageCode == current.language.languageCode }
            ?? available.first { $0.identifier.hasPrefix("en") }
    }

    /// Asks for Speech Recognition access the first time; returns whether it is granted.
    public static func requestAuthorization() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
            }
        default: return false
        }
    }

    /// Seconds per recognition request; long recordings are split at quiet moments near these boundaries.
    static let chunkLength = 55.0

    /// Words of the microphone track with recording-time timestamps.
    public static func transcribe(_ project: StudioProject, locale: Locale, progress: (@Sendable (Double) -> Void)? = nil) async throws -> [CaptionWord] {
        guard await requestAuthorization() else { throw TranscriptionError.notAuthorized }
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            throw TranscriptionError.unavailable(locale.localizedString(forIdentifier: locale.identifier) ?? locale.identifier)
        }
        guard let index = project.manifest.audioTracks.firstIndex(of: .microphone) else { throw TranscriptionError.noMicrophone }
        let source = try await microphoneSource(project, trackIndex: index)
        let sampleRate = AudioEnhancer.sampleRate
        let total = max(0.001, project.manifest.duration)
        let target = Int(chunkLength * sampleRate)
        let window = Int(3 * sampleRate)
        var words: [CaptionWord] = []
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Transcription-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Audio streams through a buffer of about a minute: each piece ends at the quietest moment near 55 s.
        var pending: [Float] = []
        var consumed = 0
        func recognizePiece(_ piece: [Float]) async throws {
            try Task.checkCancellation()
            let url = directory.appendingPathComponent("chunk-\(consumed).caf")
            try writeChunk(piece, to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            let offset = Double(consumed) / sampleRate
            words += try await recognize(url, recognizer: recognizer).map {
                CaptionWord(text: $0.text, start: $0.start + offset, end: $0.end + offset)
            }
            consumed += piece.count
            progress?(min(1, Double(consumed) / sampleRate / total))
        }
        let chunks = try source.chunks()
        for samples in chunks {
            pending += samples
            while pending.count >= target + window {
                let split = splitPoint(in: pending, near: target, window: window, sampleRate: sampleRate)
                try await recognizePiece(Array(pending[..<split]))
                pending.removeFirst(split)
            }
        }
        if let error = chunks.error { throw error }
        if !pending.isEmpty { try await recognizePiece(pending) }
        return words
    }

    /// Where to end a piece: the middle of the quietest 50 ms within `window` samples of `target`.
    static func splitPoint(in samples: [Float], near target: Int, window: Int, sampleRate: Double) -> Int {
        let step = max(1, Int(0.05 * sampleRate))
        var best = min(target, samples.count)
        var quietest = Float.greatestFiniteMagnitude
        var position = max(step, target - window)
        while position + step <= min(samples.count, target + window) {
            var energy: Float = 0
            for index in position..<(position + step) { energy += samples[index] * samples[index] }
            if energy < quietest {
                quietest = energy
                best = position + step / 2
            }
            position += step
        }
        return best
    }

    /// The microphone as mono audio, preferring the enhanced voice: less noise means better recognition.
    private static func microphoneSource(_ project: StudioProject, trackIndex: Int) async throws -> TrackSource {
        let enhanced = AudioEnhancer.processedURL(for: .microphone, project: project)
        let asset = AVURLAsset(url: enhanced ?? project.screenMovieURL)
        let tracks = try await asset.loadTracks(withMediaType: .audio).sorted { $0.trackID < $1.trackID }
        let track = enhanced == nil ? (trackIndex < tracks.count ? tracks[trackIndex] : nil) : tracks.first
        guard let track else { throw TranscriptionError.noMicrophone }
        return TrackSource(asset: asset, track: track, channels: 1)
    }

    private static func writeChunk(_ samples: [Float], to url: URL) throws {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioEnhancer.sampleRate, channels: 1, interleaved: false),
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(1, samples.count))), let data = buffer.floatChannelData
        else { throw RecordingError.exportFailed("audio buffer") }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { data[0].update(from: base, count: samples.count) }
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
    }

    private final class RecognitionBox: @unchecked Sendable {
        var task: SFSpeechRecognitionTask?
        var finished = false
    }

    private static func recognize(_ url: URL, recognizer: SFSpeechRecognizer) async throws -> [CaptionWord] {
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.taskHint = .dictation
        let box = RecognitionBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[CaptionWord], Error>) in
                box.task = recognizer.recognitionTask(with: request) { result, error in
                    guard !box.finished else { return }
                    if let result, result.isFinal {
                        box.finished = true
                        let words = result.bestTranscription.segments.map {
                            CaptionWord(text: $0.substring, start: $0.timestamp, end: $0.timestamp + $0.duration)
                        }
                        continuation.resume(returning: words)
                    } else if let error {
                        box.finished = true
                        // A chunk without speech reports "no speech detected"; it simply has no words.
                        let code = (error as NSError).code
                        if code == 1110 || code == 203 { continuation.resume(returning: []) } else { continuation.resume(throwing: error) }
                    }
                }
            }
        } onCancel: {
            box.task?.cancel()
        }
    }
}
