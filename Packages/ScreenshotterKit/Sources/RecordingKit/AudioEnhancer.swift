@preconcurrency import AVFoundation
import Foundation

/// A second-order IIR filter (transposed direct form II), one state per channel.
struct Biquad {
    var b0: Double, b1: Double, b2: Double, a1: Double, a2: Double
    private var z1: [Double]
    private var z2: [Double]

    init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double, channels: Int) {
        self.b0 = b0
        self.b1 = b1
        self.b2 = b2
        self.a1 = a1
        self.a2 = a2
        z1 = [Double](repeating: 0, count: channels)
        z2 = [Double](repeating: 0, count: channels)
    }

    mutating func process(_ x: Double, channel: Int) -> Double {
        let y = b0 * x + z1[channel]
        z1[channel] = b1 * x - a1 * y + z2[channel]
        z2[channel] = b2 * x - a2 * y
        return y
    }

    /// Filters interleaved samples in place.
    mutating func process(_ samples: inout [Float], channels: Int) {
        for index in samples.indices {
            samples[index] = Float(process(Double(samples[index]), channel: index % channels))
        }
    }

    /// Butterworth high-pass.
    static func highPass(frequency: Double, sampleRate: Double, channels: Int) -> Biquad {
        let w = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w) / (2 * 0.7071)
        let a0 = 1 + alpha
        return Biquad(
            b0: (1 + cos(w)) / 2 / a0, b1: -(1 + cos(w)) / a0, b2: (1 + cos(w)) / 2 / a0, a1: -2 * cos(w) / a0, a2: (1 - alpha) / a0, channels: channels)
    }

    /// Peaking EQ (RBJ cookbook).
    static func peaking(frequency: Double, gain: Double, q: Double, sampleRate: Double, channels: Int) -> Biquad {
        let a = pow(10, gain / 40)
        let w = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w) / (2 * q)
        let a0 = 1 + alpha / a
        return Biquad(
            b0: (1 + alpha * a) / a0, b1: -2 * cos(w) / a0, b2: (1 - alpha * a) / a0, a1: -2 * cos(w) / a0, a2: (1 - alpha / a) / a0,
            channels: channels)
    }
}

/// Integrated loudness (LUFS) as specified by ITU-R BS.1770-4, measured as samples stream in: K-weighting, 400 ms
/// blocks with 75 % overlap (built from 100 ms sub-blocks), an absolute gate at −70 LUFS and a relative gate 10 LU
/// below the ungated level.
struct LoudnessMeter {
    private var shelf: Biquad
    private var highPass: Biquad
    private let channels: Int
    private let subBlockFrames: Int
    private var subBlockSum = 0.0
    private var subBlockCount = 0
    private var subBlocks: [Double] = []
    private var totalSum = 0.0
    private var totalFrames = 0

    init(channels: Int, sampleRate: Double) {
        let channels = max(1, channels)
        self.channels = channels
        subBlockFrames = max(1, Int(0.1 * sampleRate))
        // Stage 1: high-shelf (head effects); stage 2: high-pass (RLB weighting).
        let k1 = tan(Double.pi * 1681.974450955533 / sampleRate)
        let vh = pow(10, 3.999843853973347 / 20)
        let vb = pow(vh, 0.4996667741545416)
        let q1 = 0.7071752369554196
        let d1 = 1 + k1 / q1 + k1 * k1
        shelf = Biquad(
            b0: (vh + vb * k1 / q1 + k1 * k1) / d1, b1: 2 * (k1 * k1 - vh) / d1, b2: (vh - vb * k1 / q1 + k1 * k1) / d1, a1: 2 * (k1 * k1 - 1) / d1,
            a2: (1 - k1 / q1 + k1 * k1) / d1, channels: channels)
        let k2 = tan(Double.pi * 38.13547087602444 / sampleRate)
        let q2 = 0.5003270373238773
        let d2 = 1 + k2 / q2 + k2 * k2
        highPass = Biquad(b0: 1, b1: -2, b2: 1, a1: 2 * (k2 * k2 - 1) / d2, a2: (1 - k2 / q2 + k2 * k2) / d2, channels: channels)
    }

    /// Adds interleaved samples.
    mutating func add(_ samples: [Float]) {
        for frame in 0..<(samples.count / channels) {
            var sum = 0.0
            for channel in 0..<channels {
                let x = Double(samples[frame * channels + channel])
                let y = highPass.process(shelf.process(x, channel: channel), channel: channel)
                sum += y * y
            }
            subBlockSum += sum
            subBlockCount += 1
            totalSum += sum
            totalFrames += 1
            if subBlockCount == subBlockFrames {
                subBlocks.append(subBlockSum / Double(subBlockFrames))
                subBlockSum = 0
                subBlockCount = 0
            }
        }
    }

    /// Integrated loudness of everything added, or nil for silence.
    var loudness: Double? {
        func lufs(_ power: Double) -> Double { -0.691 + 10 * log10(power) }
        guard subBlocks.count >= 4 else {
            let mean = totalSum / Double(max(1, totalFrames))
            return mean > 0 ? lufs(mean) : nil
        }
        // 400 ms blocks every 100 ms.
        let blocks = (0...(subBlocks.count - 4)).map { start in subBlocks[start..<(start + 4)].reduce(0, +) / 4 }
        let absolute = blocks.filter { $0 > 0 && lufs($0) > -70 }
        guard !absolute.isEmpty else { return nil }
        let relativeGate = lufs(absolute.reduce(0, +) / Double(absolute.count)) - 10
        let gated = absolute.filter { lufs($0) > relativeGate }
        guard !gated.isEmpty else { return nil }
        return lufs(gated.reduce(0, +) / Double(gated.count))
    }

    /// Loudness of interleaved samples, or nil for silence.
    static func integratedLoudness(_ samples: [Float], channels: Int, sampleRate: Double) -> Double? {
        guard channels > 0, !samples.isEmpty else { return nil }
        var meter = LoudnessMeter(channels: channels, sampleRate: sampleRate)
        meter.add(samples)
        return meter.loudness
    }
}

/// Smoothed peak level across channels, one value per frame.
struct EnvelopeFollower {
    private let attack: Float
    private let release: Float
    private(set) var level: Float = 0

    init(attack: Double, release: Double, sampleRate: Double) {
        self.attack = Float(exp(-1 / (attack * sampleRate)))
        self.release = Float(exp(-1 / (release * sampleRate)))
    }

    mutating func next(_ samples: [Float], frame: Int, channels: Int) -> Float {
        var peak: Float = 0
        for channel in 0..<channels { peak = max(peak, abs(samples[frame * channels + channel])) }
        let coefficient = peak > level ? attack : release
        level = coefficient * level + (1 - coefficient) * peak
        return level
    }
}

func decibels(_ value: Float) -> Float { 20 * log10(max(value, 1e-9)) }

/// The level below which a recording's quietest tenth lies, from a histogram of its envelope in 0.5 dB steps.
struct NoiseFloorEstimator {
    private var follower: EnvelopeFollower
    private var histogram = [Int](repeating: 0, count: 241)
    private var count = 0
    private let channels: Int

    init(channels: Int, sampleRate: Double) {
        self.channels = channels
        follower = EnvelopeFollower(attack: 0.001, release: 0.02, sampleRate: sampleRate)
    }

    mutating func add(_ samples: [Float]) {
        for frame in 0..<(samples.count / channels) {
            let level = decibels(follower.next(samples, frame: frame, channels: channels))
            histogram[min(240, max(0, Int(((level + 120) * 2).rounded())))] += 1
            count += 1
        }
    }

    var noiseFloor: Float {
        var seen = 0
        for (bin, value) in histogram.enumerated() {
            seen += value
            if seen > count / 10 { return Float(bin) / 2 - 120 }
        }
        return -120
    }
}

/// Downward expansion (3:1, at most −30 dB) below a threshold 10 dB above the noise floor, so room noise between
/// phrases ends up about 20 dB quieter. A fast level detector finds the gaps between words; the gain opens within
/// 5 ms, holds for 60 ms after the voice stops so word endings are kept, then closes over 100 ms.
struct NoiseGate {
    private let threshold: Float
    private let holdFrames: Int
    private let opening: Float
    private let closing: Float
    private var follower: EnvelopeFollower
    private var gain: Float = 1
    private var held = 0

    init(noiseFloor: Float, sampleRate: Double) {
        threshold = min(-30, noiseFloor + 10)
        holdFrames = Int(0.06 * sampleRate)
        opening = Float(exp(-1 / (0.005 * sampleRate)))
        closing = Float(exp(-1 / (0.1 * sampleRate)))
        follower = EnvelopeFollower(attack: 0.001, release: 0.02, sampleRate: sampleRate)
    }

    mutating func process(_ samples: inout [Float], channels: Int) {
        for frame in 0..<(samples.count / channels) {
            let level = decibels(follower.next(samples, frame: frame, channels: channels))
            var target: Float = 1
            if level >= threshold {
                held = holdFrames
            } else if held > 0 {
                held -= 1
            } else {
                target = pow(10, max(-30, (level - threshold) * 2) / 20)
            }
            let coefficient = target > gain ? opening : closing
            gain = coefficient * gain + (1 - coefficient) * target
            for channel in 0..<channels { samples[frame * channels + channel] *= gain }
        }
    }
}

/// A gentle feed-forward compressor.
struct Compressor {
    private let threshold: Float
    private let ratio: Float
    private var follower: EnvelopeFollower

    init(threshold: Float, ratio: Float, sampleRate: Double) {
        self.threshold = threshold
        self.ratio = ratio
        follower = EnvelopeFollower(attack: 0.01, release: 0.12, sampleRate: sampleRate)
    }

    mutating func process(_ samples: inout [Float], channels: Int) {
        for frame in 0..<(samples.count / channels) {
            let level = decibels(follower.next(samples, frame: frame, channels: channels))
            guard level > threshold else { continue }
            let gain = pow(10, -(level - threshold) * (1 - 1 / ratio) / 20)
            for channel in 0..<channels { samples[frame * channels + channel] *= gain }
        }
    }
}

/// Applies a fixed gain, then a fast peak limiter, so no sample ends up above `ceiling` dBFS.
struct Limiter {
    private let gain: Float
    private let maximum: Float
    private let release: Float
    private var reduction: Float = 1

    init(gain: Float, ceiling: Float, sampleRate: Double) {
        self.gain = gain
        maximum = pow(10, ceiling / 20)
        release = Float(exp(-1 / (0.05 * sampleRate)))
    }

    mutating func process(_ samples: inout [Float], channels: Int) {
        for frame in 0..<(samples.count / channels) {
            var peak: Float = 0
            for channel in 0..<channels { peak = max(peak, abs(samples[frame * channels + channel] * gain)) }
            let required: Float = peak * reduction > maximum ? maximum / max(peak, 1e-9) : 1
            reduction = required < reduction ? required : release * reduction + (1 - release) * min(1, required)
            for channel in 0..<channels {
                let index = frame * channels + channel
                samples[index] = max(-maximum, min(maximum, samples[index] * gain * reduction))
            }
        }
    }
}

/// The voice chain before levelling: high-pass (rumble), noise gate, compressor and presence lift.
struct VoiceChain {
    private var highPass: Biquad
    private var gate: NoiseGate
    private var compressor: Compressor
    private var presence: Biquad

    init(noiseFloor: Float, channels: Int, sampleRate: Double) {
        highPass = Biquad.highPass(frequency: 80, sampleRate: sampleRate, channels: channels)
        gate = NoiseGate(noiseFloor: noiseFloor, sampleRate: sampleRate)
        compressor = Compressor(threshold: -24, ratio: 3, sampleRate: sampleRate)
        presence = Biquad.peaking(frequency: 3_200, gain: 3, q: 0.9, sampleRate: sampleRate, channels: channels)
    }

    mutating func process(_ samples: inout [Float], channels: Int) {
        highPass.process(&samples, channels: channels)
        gate.process(&samples, channels: channels)
        compressor.process(&samples, channels: channels)
        presence.process(&samples, channels: channels)
    }

    /// The noise floor the gate is set from: the quietest tenth of the high-passed signal.
    static func noiseFloor<S: Sequence>(of chunks: S, channels: Int, sampleRate: Double) -> Float where S.Element == [Float] {
        var highPass = Biquad.highPass(frequency: 80, sampleRate: sampleRate, channels: channels)
        var estimator = NoiseFloorEstimator(channels: channels, sampleRate: sampleRate)
        for var chunk in chunks {
            highPass.process(&chunk, channels: channels)
            estimator.add(chunk)
        }
        return estimator.noiseFloor
    }
}

/// Makes recorded voices sound clean and evenly loud, entirely on this Mac.
///
/// The microphone goes through a high-pass filter (rumble), a downward expander (room noise between words), a gentle
/// compressor (even level), a presence lift (clarity) and loudness normalisation to the chosen target, with a peak
/// limiter last. System audio is only levelled. Audio is processed in chunks, so memory use does not grow with the
/// recording's length. Results are cached next to the recording and rebuilt when the settings change.
public enum AudioEnhancer {
    /// Settings a processed file was made with.
    struct Fingerprint: Codable, Equatable {
        var kind: String
        var targetLoudness: Double
        var version: Int
    }

    static let version = 3
    static let sampleRate = 48_000.0
    /// The loudest boost levelling may apply, so a near-silent track does not turn into amplified room noise.
    static let maximumGain = 24.0

    /// The processed file to play instead of the recorded track, when processing is on and the file is up to date.
    static func processedURL(for kind: AudioTrackKind?, project: StudioProject) -> URL? {
        guard let kind, let url = destination(for: kind, project: project) else { return nil }
        guard let data = try? Data(contentsOf: fingerprintURL(for: url)), let stored = try? JSONDecoder().decode(Fingerprint.self, from: data),
            stored == fingerprint(for: kind, project: project)
        else { return nil }
        return url
    }

    private static func destination(for kind: AudioTrackKind, project: StudioProject) -> URL? {
        switch kind {
        case .microphone: project.edit.audio.enhanceVoice ? project.enhancedMicrophoneURL : nil
        case .system: project.edit.audio.normalizeSystemAudio ? project.normalizedSystemURL : nil
        }
    }

    private static func fingerprint(for kind: AudioTrackKind, project: StudioProject) -> Fingerprint {
        Fingerprint(kind: kind.rawValue, targetLoudness: project.edit.audio.targetLoudness, version: version)
    }

    private static func fingerprintURL(for url: URL) -> URL { url.appendingPathExtension("json") }

    /// Whether `prepare` has work to do for the project's current settings.
    public static func needsPreparation(_ project: StudioProject) -> Bool {
        project.manifest.audioTracks.contains { kind in
            destination(for: kind, project: project) != nil && processedURL(for: kind, project: project) == nil
        }
    }

    /// Creates the processed audio files the project's settings call for (skipping ones that are up to date).
    ///
    /// Calls for the same project run one after another (the editor and an export may both ask), so a file is never
    /// written twice at once; a later call finds the earlier one's files up to date.
    public static func prepare(_ project: StudioProject) async throws {
        try await PreparationQueue.shared.run(for: project.url) { try await prepareNow(project) }
    }

    private static func prepareNow(_ project: StudioProject) async throws {
        let asset = AVURLAsset(url: project.screenMovieURL)
        let tracks = try await asset.loadTracks(withMediaType: .audio).sorted { $0.trackID < $1.trackID }
        for (index, track) in tracks.enumerated() where index < project.manifest.audioTracks.count {
            try Task.checkCancellation()
            let kind = project.manifest.audioTracks[index]
            guard let url = destination(for: kind, project: project), processedURL(for: kind, project: project) == nil else { continue }
            // The old fingerprint goes first, so an interrupted run never leaves a file that looks up to date.
            try? FileManager.default.removeItem(at: fingerprintURL(for: url))
            let source = TrackSource(asset: asset, track: track, channels: try await channelCount(of: track))
            let target = project.edit.audio.targetLoudness
            switch kind {
            case .microphone: try enhanceVoice(source, target: target, to: url)
            case .system: try level(source, target: target, to: url)
            }
            try JSONEncoder().encode(fingerprint(for: kind, project: project)).write(to: fingerprintURL(for: url), options: .atomic)
        }
    }

    private static func channelCount(of track: AVAssetTrack) async throws -> Int {
        let descriptions = try await track.load(.formatDescriptions)
        let channels = descriptions.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame }
        return Int(min(2, max(1, channels ?? 1)))
    }

    /// Microphone: find the noise floor, run the chain into a temporary file while measuring loudness, then level.
    private static func enhanceVoice(_ source: TrackSource, target: Double, to url: URL) throws {
        let channels = source.channels
        var estimator = NoiseFloorEstimator(channels: channels, sampleRate: sampleRate)
        var analysisFilter = Biquad.highPass(frequency: 80, sampleRate: sampleRate, channels: channels)
        try source.forEachChunk { chunk in
            var filtered = chunk
            analysisFilter.process(&filtered, channels: channels)
            estimator.add(filtered)
        }
        let noiseFloor = estimator.noiseFloor
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: temporary) }
        var chain = VoiceChain(noiseFloor: noiseFloor, channels: channels, sampleRate: sampleRate)
        var meter = LoudnessMeter(channels: channels, sampleRate: sampleRate)
        let intermediate = try ChunkWriter(url: temporary, channels: channels, compressed: false)
        try source.forEachChunk { chunk in
            try Task.checkCancellation()
            var processed = chunk
            chain.process(&processed, channels: channels)
            meter.add(processed)
            try intermediate.write(processed)
        }
        intermediate.close()
        try write(try FileChunks(url: temporary, channels: channels), loudness: meter.loudness, target: target, channels: channels, to: url)
    }

    /// System audio: measure, then level.
    private static func level(_ source: TrackSource, target: Double, to url: URL) throws {
        var meter = LoudnessMeter(channels: source.channels, sampleRate: sampleRate)
        try source.forEachChunk { chunk in
            try Task.checkCancellation()
            meter.add(chunk)
        }
        let chunks = try source.chunks()
        try write(chunks, loudness: meter.loudness, target: target, channels: source.channels, to: url)
        if let error = chunks.error { throw error }
    }

    private static func write<S: Sequence>(_ chunks: S, loudness: Double?, target: Double, channels: Int, to url: URL) throws
    where S.Element == [Float] {
        var limiter = Limiter(gain: gain(from: loudness, to: target), ceiling: -1, sampleRate: sampleRate)
        // Written next to the destination and moved into place only when complete.
        let partial = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).partial.m4a")
        defer { try? FileManager.default.removeItem(at: partial) }
        let writer = try ChunkWriter(url: partial, channels: channels, compressed: true)
        for var chunk in chunks {
            try Task.checkCancellation()
            limiter.process(&chunk, channels: channels)
            try writer.write(chunk)
        }
        writer.close()
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: partial, to: url)
    }

    static func gain(from loudness: Double?, to target: Double) -> Float {
        guard let loudness else { return 1 }
        return Float(pow(10, min(maximumGain, target - loudness) / 20))
    }

    // MARK: - In-memory processing (the same stages, for short buffers and tests)

    /// The full voice chain on interleaved samples.
    static func enhanceVoice(_ input: [Float], channels: Int, sampleRate: Double, target: Double) -> [Float] {
        guard !input.isEmpty else { return input }
        var samples = input
        let noiseFloor = VoiceChain.noiseFloor(of: [input], channels: channels, sampleRate: sampleRate)
        var chain = VoiceChain(noiseFloor: noiseFloor, channels: channels, sampleRate: sampleRate)
        chain.process(&samples, channels: channels)
        return normalize(samples, channels: channels, sampleRate: sampleRate, target: target)
    }

    /// Loudness normalisation followed by a peak limiter at −1 dBFS.
    static func normalize(_ input: [Float], channels: Int, sampleRate: Double, target: Double) -> [Float] {
        guard let loudness = LoudnessMeter.integratedLoudness(input, channels: channels, sampleRate: sampleRate) else { return input }
        var samples = input
        var limiter = Limiter(gain: gain(from: loudness, to: target), ceiling: -1, sampleRate: sampleRate)
        limiter.process(&samples, channels: channels)
        return samples
    }
}

/// Runs work for one project at a time, in the order it was asked for.
actor PreparationQueue {
    static let shared = PreparationQueue()
    private var tails: [URL: Task<Void, Never>] = [:]

    func run(for key: URL, _ work: @escaping @Sendable () async throws -> Void) async throws {
        let previous = tails[key]
        let task = Task<Result<Void, Error>, Never> {
            await previous?.value
            do {
                try await work()
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        let tail = Task<Void, Never> { _ = await task.value }
        tails[key] = tail
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if tails[key] == tail { tails[key] = nil }
        try result.get()
    }
}

// MARK: - Streaming input and output

/// Reads an audio track as interleaved 48 kHz float chunks; each call to `chunks()` reads it again from the start.
struct TrackSource {
    let asset: AVURLAsset
    let track: AVAssetTrack
    let channels: Int

    func chunks() throws -> AssetChunks { try AssetChunks(asset: asset, track: track, channels: channels) }

    /// Runs `body` on every chunk and throws if the track could not be read to the end.
    func forEachChunk(_ body: ([Float]) throws -> Void) throws {
        let chunks = try chunks()
        for chunk in chunks { try body(chunk) }
        if let error = chunks.error { throw error }
    }
}

/// Interleaved float chunks from an asset reader, on the asset's timeline: silence fills the time before the first
/// sample (a microphone starts a moment after the video) and any gap between buffers, so processed audio stays in
/// sync with the video. Check `error` once the chunks run out.
final class AssetChunks: Sequence, IteratorProtocol {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private let channels: Int
    private let rate = AudioEnhancer.sampleRate
    /// Frames returned so far, i.e. the timeline position of the next frame.
    private var position = 0
    private var silence = 0
    private var held: [Float]?
    private(set) var error: Error?

    init(asset: AVURLAsset, track: AVAssetTrack, channels: Int) throws {
        self.channels = channels
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: AudioEnhancer.sampleRate, AVNumberOfChannelsKey: channels,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw RecordingError.exportFailed(reader.error?.localizedDescription ?? "audio") }
    }

    func next() -> [Float]? {
        // Silence first, in pieces of at most a second so long gaps do not need much memory.
        if silence > 0 {
            let frames = Swift.min(silence, Int(rate))
            silence -= frames
            position += frames
            return [Float](repeating: 0, count: frames * channels)
        }
        if let samples = held {
            held = nil
            position += samples.count / channels
            return samples
        }
        while let buffer = output.copyNextSampleBuffer() {
            guard var samples = Self.samples(of: buffer, channels: channels), !samples.isEmpty else { continue }
            let start = Int((CMSampleBufferGetPresentationTimeStamp(buffer).seconds * rate).rounded())
            let gap = start - position
            if gap < 0 {
                // Overlaps what was already returned: keep only the new part.
                let overlap = Swift.min(-gap, samples.count / channels)
                samples.removeFirst(overlap * channels)
                if samples.isEmpty { continue }
            } else if gap > 0 {
                silence = gap
                held = samples
                return next()
            }
            position += samples.count / channels
            return samples
        }
        if reader.status == .failed {
            error = reader.error ?? RecordingError.exportFailed("audio")
        }
        return nil
    }

    /// The buffer's samples, copied out even when its memory is split into several blocks.
    private static func samples(of buffer: CMSampleBuffer, channels: Int) -> [Float]? {
        guard let block = CMSampleBufferGetDataBuffer(buffer) else { return nil }
        let frames = CMSampleBufferGetNumSamples(buffer)
        let length = Swift.min(CMBlockBufferGetDataLength(block), frames * channels * MemoryLayout<Float>.size)
        var samples = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
        let status = samples.withUnsafeMutableBytes { raw in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
        }
        return status == kCMBlockBufferNoErr ? samples : nil
    }
}

/// Interleaved float chunks from an audio file.
struct FileChunks: Sequence, IteratorProtocol {
    private let file: AVAudioFile
    private let buffer: AVAudioPCMBuffer
    private let channels: Int

    init(url: URL, channels: Int) throws {
        file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        self.channels = channels
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_384) else {
            throw RecordingError.exportFailed("audio buffer")
        }
        self.buffer = buffer
    }

    mutating func next() -> [Float]? {
        guard (try? file.read(into: buffer)) != nil, buffer.frameLength > 0, let data = buffer.floatChannelData else { return nil }
        let frames = Int(buffer.frameLength)
        let fileChannels = Int(buffer.format.channelCount)
        var chunk = [Float](repeating: 0, count: frames * channels)
        for frame in 0..<frames {
            for channel in 0..<channels { chunk[frame * channels + channel] = data[Swift.min(channel, fileChannels - 1)][frame] }
        }
        return chunk
    }
}

/// Writes interleaved float chunks to AAC (`compressed`) or float PCM.
final class ChunkWriter {
    private var file: AVAudioFile?
    private let format: AVAudioFormat
    private let channels: Int

    init(url: URL, channels: Int, compressed: Bool) throws {
        self.channels = channels
        guard
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: AudioEnhancer.sampleRate, channels: AVAudioChannelCount(channels), interleaved: false)
        else { throw RecordingError.exportFailed("audio format") }
        self.format = format
        let settings: [String: Any] =
            compressed
            ? [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: AudioEnhancer.sampleRate, AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: channels > 1 ? 192_000 : 128_000,
            ] : format.settings
        try? FileManager.default.removeItem(at: url)
        file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    func write(_ samples: [Float]) throws {
        guard let file else { return }
        let frames = samples.count / channels
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)), let data = buffer.floatChannelData
        else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        for frame in 0..<frames {
            for channel in 0..<channels { data[channel][frame] = samples[frame * channels + channel] }
        }
        try file.write(from: buffer)
    }

    /// Finishes the file; AVAudioFile writes its trailer when released.
    func close() { file = nil }
}
