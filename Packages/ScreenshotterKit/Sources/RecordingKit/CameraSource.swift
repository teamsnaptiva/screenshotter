@preconcurrency import AVFoundation
import CoreMedia
import OSLog

/// Runs the camera for the bubble preview and, in studio recordings, delivers its frames for the camera track.
///
/// The session starts when the camera is switched on in the recording bar, so the presenter can frame themselves
/// before recording; frames are only written while a studio recording runs.
public final class CameraSource: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// The capture session, for an `AVCaptureVideoPreviewLayer`.
    public let session = AVCaptureSession()
    public let deviceName: String
    /// Pixel size of the delivered frames.
    public private(set) var frameSize: CGSize = CGSize(width: 1280, height: 720)

    private let output = AVCaptureVideoDataOutput()
    private let sessionQueue = DispatchQueue(label: "dev.screenshotter.camera.session")
    private let lock = OSAllocatedUnfairLock<(@Sendable (CMSampleBuffer) -> Void)?>(initialState: nil)
    private let logger = Logger(subsystem: "dev.screenshotter.RecordingKit", category: "Camera")

    /// Opens the camera with `deviceID` (nil for the default camera). Throws when it is missing or access is denied.
    public init(deviceID: String?) throws {
        guard CaptureDevices.authorization(for: .video) == .authorized else { throw RecordingError.permissionDenied("camera") }
        guard let device = CaptureDevices.device(id: deviceID, mediaType: .video) else { throw RecordingError.deviceUnavailable("camera") }
        deviceName = device.localizedName
        super.init()
        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            throw RecordingError.deviceUnavailable("camera")
        }
        session.beginConfiguration()
        session.sessionPreset = session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .high
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw RecordingError.deviceUnavailable("camera")
        }
        session.addInput(input)
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        output.alwaysDiscardsLateVideoFrames = true
        session.addOutput(output)
        session.commitConfiguration()
        let dimensions = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        if dimensions.width > 0, dimensions.height > 0 {
            frameSize = CGSize(width: CGFloat(dimensions.width), height: CGFloat(dimensions.height))
        }
        if session.sessionPreset == .hd1280x720 { frameSize = CGSize(width: 1280, height: 720) }
    }

    /// Starts the camera (asynchronously; the preview appears once it runs).
    public func start() {
        let session = self.session
        sessionQueue.async { if !session.isRunning { session.startRunning() } }
    }

    public func stop() {
        let session = self.session
        sessionQueue.async { if session.isRunning { session.stopRunning() } }
    }

    /// Begins delivering frames, stamped on the host clock, to `handler` on `queue`.
    func startDelivering(on queue: DispatchQueue, handler: @escaping @Sendable (CMSampleBuffer) -> Void) {
        lock.withLock { $0 = handler }
        output.setSampleBufferDelegate(self, queue: queue)
    }

    func stopDelivering() {
        lock.withLock { $0 = nil }
        output.setSampleBufferDelegate(nil, queue: nil)
    }

    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let handler = lock.withLock({ $0 }) else { return }
        let hostTime = HostClock.convert(CMSampleBufferGetPresentationTimeStamp(sampleBuffer), from: session.synchronizationClock)
        guard let stamped = MovieWriter.retimed(sampleBuffer, to: hostTime) else { return }
        handler(stamped)
    }

    public func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        logger.debug("Camera frame dropped")
    }
}
