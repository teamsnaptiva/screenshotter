@preconcurrency import AVFoundation
import CoreMedia
import OSLog

/// A camera or microphone the user can pick.
public struct CaptureDeviceInfo: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// Camera and microphone discovery and permission.
public enum CaptureDevices {
    public static func microphones() -> [CaptureDeviceInfo] {
        let session = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
        return session.devices.map { CaptureDeviceInfo(id: $0.uniqueID, name: $0.localizedName) }
    }

    public static func cameras() -> [CaptureDeviceInfo] {
        var types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .external]
        // Asking for Continuity Camera without opting in through Info.plist raises an exception, so only apps that
        // declare it (Screenshotter does) list iPhones used as cameras.
        if Bundle.main.object(forInfoDictionaryKey: "NSCameraUseContinuityCameraDeviceType") as? Bool == true {
            types.append(.continuityCamera)
        }
        let session = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified)
        return session.devices.map { CaptureDeviceInfo(id: $0.uniqueID, name: $0.localizedName) }
    }

    static func device(id: String?, mediaType: AVMediaType) -> AVCaptureDevice? {
        if let id, let device = AVCaptureDevice(uniqueID: id), device.isConnected { return device }
        return AVCaptureDevice.default(for: mediaType)
    }

    /// Whether the app may use the camera (`.video`) or microphone (`.audio`).
    public static func authorization(for mediaType: AVMediaType) -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: mediaType)
    }

    /// Asks for access when the user has not decided yet; returns whether access is granted.
    public static func requestAccess(for mediaType: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: mediaType) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: mediaType)
        default: return false
        }
    }

    /// Opens the system's microphone mode menu (Voice Isolation, Wide Spectrum) for the app.
    @MainActor
    public static func showMicrophoneModes() {
        AVCaptureDevice.showSystemUserInterface(.microphoneModes)
    }

    /// Opens the system's camera video effects menu (Center Stage, Portrait, Studio Light).
    @MainActor
    public static func showVideoEffects() {
        AVCaptureDevice.showSystemUserInterface(.videoEffects)
    }
}

/// Captures a microphone as 48 kHz mono float PCM, stamped on the host clock.
///
/// Noise suppression comes from the system microphone modes (Voice Isolation), which apply to this capture.
final class MicrophoneSource: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    static let format = AudioSourceFormat(sampleRate: 48_000, channels: 1)

    private let session = AVCaptureSession()
    private let output = AVCaptureAudioDataOutput()
    private let queue: DispatchQueue
    private let logger = Logger(subsystem: "dev.screenshotter.RecordingKit", category: "Microphone")

    /// Called on `queue` with each audio buffer, already stamped on the host clock.
    var onAudio: ((CMSampleBuffer) -> Void)?
    /// Called with the current input level (0…1) a few times per second, on `queue`.
    var onLevel: ((Float) -> Void)?

    private var lastLevelReport: CFAbsoluteTime = 0
    var isMuted = false

    init(deviceID: String?, queue: DispatchQueue) throws {
        self.queue = queue
        super.init()
        guard let device = CaptureDevices.device(id: deviceID, mediaType: .audio) else {
            throw RecordingError.deviceUnavailable("microphone")
        }
        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            throw RecordingError.deviceUnavailable("microphone")
        }
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw RecordingError.deviceUnavailable("microphone")
        }
        session.addInput(input)
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Self.format.sampleRate,
            AVNumberOfChannelsKey: Self.format.channels,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        output.setSampleBufferDelegate(self, queue: queue)
        session.addOutput(output)
        session.commitConfiguration()
    }

    func start() {
        session.startRunning()
    }

    func stop() {
        session.stopRunning()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let clock = session.synchronizationClock
        let hostTime = HostClock.convert(CMSampleBufferGetPresentationTimeStamp(sampleBuffer), from: clock)
        guard let stamped = MovieWriter.retimed(sampleBuffer, to: hostTime) else { return }
        reportLevel(of: stamped)
        if isMuted {
            if let silent = Self.silenced(stamped) { onAudio?(silent) }
        } else {
            onAudio?(stamped)
        }
    }

    private func reportLevel(of sampleBuffer: CMSampleBuffer) {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastLevelReport > 0.08, let onLevel else { return }
        lastLevelReport = now
        onLevel(isMuted ? 0 : Self.peakLevel(of: sampleBuffer))
    }

    /// Peak amplitude (0…1) of float PCM samples.
    static func peakLevel(of sampleBuffer: CMSampleBuffer) -> Float {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return 0 }
        var length = 0
        var pointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer) == noErr,
            let pointer
        else { return 0 }
        let count = length / MemoryLayout<Float>.size
        return pointer.withMemoryRebound(to: Float.self, capacity: count) { samples in
            var peak: Float = 0
            for index in 0..<count { peak = max(peak, abs(samples[index])) }
            return min(1, peak)
        }
    }

    /// A copy of a PCM buffer with every sample set to zero (muting keeps the track continuous).
    static func silenced(_ sampleBuffer: CMSampleBuffer) -> CMSampleBuffer? {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        let length = CMBlockBufferGetDataLength(block)
        var silentBlock: CMBlockBuffer?
        guard
            CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: length, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                offsetToData: 0, dataLength: length, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &silentBlock) == noErr,
            let silentBlock, CMBlockBufferFillDataBytes(with: 0, blockBuffer: silentBlock, offsetIntoDestination: 0, dataLength: length) == noErr
        else { return nil }
        var copy: CMSampleBuffer?
        guard let format = CMSampleBufferGetFormatDescription(sampleBuffer) else { return nil }
        let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: silentBlock, formatDescription: format,
            sampleCount: CMSampleBufferGetNumSamples(sampleBuffer), presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
            packetDescriptions: nil, sampleBufferOut: &copy)
        return status == noErr ? copy : nil
    }
}
