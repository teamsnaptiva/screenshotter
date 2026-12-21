import CaptureKit
import CoreMedia
import OSLog
@preconcurrency import ScreenCaptureKit

/// Carries a content filter across isolation domains; filters are immutable once created.
struct ContentFilterBox: @unchecked Sendable {
    let filter: SCContentFilter
}

/// Streams the screen (and optionally system audio) with ScreenCaptureKit, delivering samples on the writer queue.
///
/// Frames arrive as IOSurface-backed 4:2:0 buffers that go to the hardware encoder without a copy. ScreenCaptureKit
/// sends no frames while nothing changes on screen, so a still screen costs almost nothing.
final class ScreenSource: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// Format of the system audio track.
    static let systemAudioFormat = AudioSourceFormat(sampleRate: 48_000, channels: 2)

    private let target: StreamTarget
    private let outputSize: CGSize
    private let frameRate: Int
    private let showsCursor: Bool
    private let capturesAudio: Bool
    private let queue: DispatchQueue
    private var stream: SCStream?
    private let logger = Logger(subsystem: "dev.screenshotter.RecordingKit", category: "ScreenSource")

    /// Called on `queue` with each complete screen frame.
    var onVideo: ((CMSampleBuffer) -> Void)?
    /// Called on `queue` with each system audio buffer.
    var onAudio: ((CMSampleBuffer) -> Void)?
    /// Called on the main queue when the stream stops by itself (for example from the system's sharing menu).
    var onStop: (@MainActor (Error?) -> Void)?

    /// Captures BGRA with transparency (a window's rounded corners) instead of opaque 4:2:0.
    private let keepsAlpha: Bool

    init(
        target: StreamTarget, outputSize: CGSize, frameRate: Int, showsCursor: Bool, capturesAudio: Bool, queue: DispatchQueue, keepsAlpha: Bool = false
    ) {
        self.keepsAlpha = keepsAlpha
        self.target = target
        self.outputSize = outputSize
        self.frameRate = frameRate
        self.showsCursor = showsCursor
        self.capturesAudio = capturesAudio
        self.queue = queue
    }

    private func makeConfiguration(frameRate: Int) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = Int(outputSize.width)
        configuration.height = Int(outputSize.height)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(frameRate))
        configuration.pixelFormat = keepsAlpha ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        configuration.showsCursor = showsCursor
        configuration.queueDepth = 6
        configuration.scalesToFit = true
        if #available(macOS 14.0, *) { configuration.preservesAspectRatio = true }
        if let sourceRect = target.sourceRect { configuration.sourceRect = sourceRect }
        if target.windowID != nil {
            // The window's own shadow would widen the frame and shift pointer positions; studio draws its own shadow.
            configuration.ignoreShadowsSingleWindow = true
            configuration.shouldBeOpaque = !keepsAlpha
        }
        configuration.capturesAudio = capturesAudio
        if capturesAudio {
            configuration.sampleRate = Int(Self.systemAudioFormat.sampleRate)
            configuration.channelCount = Self.systemAudioFormat.channels
            configuration.excludesCurrentProcessAudio = true
        }
        return configuration
    }

    func start() async throws {
        let stream = SCStream(filter: target.filter, configuration: makeConfiguration(frameRate: frameRate), delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if capturesAudio {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        }
        self.stream = stream
        do {
            try await stream.startCapture()
        } catch {
            self.stream = nil
            throw RecordingError.writerFailed(error.localizedDescription)
        }
    }

    func stop() async {
        guard let stream else { return }
        self.stream = nil
        try? await stream.stopCapture()
    }

    /// Lowers or restores the frame rate without restarting the stream (used under thermal pressure).
    func setFrameRate(_ rate: Int) async {
        guard let stream else { return }
        try? await stream.updateConfiguration(makeConfiguration(frameRate: rate))
    }

    /// Replaces the content filter, for example to include a camera bubble that appeared after the start.
    func updateFilter(_ box: ContentFilterBox) async {
        guard let stream else { return }
        try? await stream.updateContentFilter(box.filter)
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        switch type {
        case .screen:
            guard Self.isCompleteFrame(sampleBuffer) else { return }
            onVideo?(sampleBuffer)
        case .audio:
            onAudio?(sampleBuffer)
        default:
            break
        }
    }

    /// True for frames that carry new pixels (ScreenCaptureKit also sends idle and blank status frames).
    static func isCompleteFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
            let rawStatus = attachments.first?[.status] as? Int,
            let status = SCFrameStatus(rawValue: rawStatus)
        else { return false }
        return status == .complete && CMSampleBufferGetImageBuffer(sampleBuffer) != nil
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        logger.notice("Stream stopped: \(error.localizedDescription, privacy: .public)")
        let handler = onStop
        DispatchQueue.main.async {
            MainActor.assumeIsolated { handler?(error) }
        }
    }
}
