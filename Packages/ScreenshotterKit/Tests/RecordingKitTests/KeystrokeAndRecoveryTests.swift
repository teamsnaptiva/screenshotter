import Carbon.HIToolbox
import Foundation
import Testing

@testable import RecordingKit

@Suite("Keystrokes")
struct KeystrokeTests {
    @Test func shortcutsShowModifiersInAppleOrder() {
        let label = KeystrokeFormatter.label(
            keyCode: kVK_ANSI_4, characters: "4", modifiers: [.command, .shift, .control, .option], filter: .shortcutsOnly)
        #expect(label == "⌃⌥⇧⌘4")
        #expect(KeystrokeFormatter.label(keyCode: kVK_ANSI_S, characters: "s", modifiers: [.command], filter: .shortcutsOnly) == "⌘S")
    }

    @Test func plainTypingIsHiddenUnlessAllKeysAreShown() {
        #expect(KeystrokeFormatter.label(keyCode: kVK_ANSI_A, characters: "a", modifiers: [], filter: .shortcutsOnly) == nil)
        #expect(KeystrokeFormatter.label(keyCode: kVK_ANSI_A, characters: "a", modifiers: [], filter: .allKeys) == "a")
        #expect(KeystrokeFormatter.label(keyCode: kVK_ANSI_A, characters: "a", modifiers: [.shift], filter: .allKeys) == "A")
    }

    @Test func specialKeysUseSymbolsAndShowOnTheirOwn() {
        #expect(KeystrokeFormatter.label(keyCode: kVK_Return, characters: "\r", modifiers: [], filter: .shortcutsOnly) == "↩")
        #expect(KeystrokeFormatter.label(keyCode: kVK_LeftArrow, characters: nil, modifiers: [.option], filter: .shortcutsOnly) == "⌥←")
        #expect(KeystrokeFormatter.label(keyCode: kVK_Space, characters: " ", modifiers: [], filter: .shortcutsOnly) == nil)
        #expect(KeystrokeFormatter.label(keyCode: kVK_Space, characters: " ", modifiers: [.command], filter: .shortcutsOnly) == "⌘␣")
    }
}

@Suite("Recovery")
struct RecoveryTests {
    @Test func sessionInfoRoundTripsAndMarksLeftovers() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("Recovery-\(UUID().uuidString)")
        let directory = base.appendingPathComponent("A")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: base.appendingPathComponent("Finished"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let info = RecordingSessionInfo(
            request: RecordingRequest(target: .display(id: 1)), audioTrackKinds: [.system], pixelWidth: 1280, pixelHeight: 720, pointsPerPixel: 1,
            frameRate: 60, codec: .h264, isWindow: false, createdAt: Date(timeIntervalSince1970: 1_000), sourceApplication: "Safari")
        try info.write(to: directory)
        #expect(try RecordingSessionInfo.read(from: directory) == info)
        #expect(RecordingRecovery.leftovers(in: base).map(\.lastPathComponent) == ["A"])
    }

    @Test(
        .disabled(
            if: TestEnvironment.isHostedCI, "Video encoding and GPU rendering run locally (make ci, pre-push hook); hosted CI machines are virtual and slow"))
    func recoversAnInterruptedStudioRecording() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Interrupted-\(UUID().uuidString).screenshotterrec")
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = try await StudioFixture.make(in: directory, duration: 1, withCamera: true)
        // Simulate a crash: the manifest and edit were never written, only the session description.
        try FileManager.default.removeItem(at: StudioProject.manifestURL(in: directory))
        try FileManager.default.removeItem(at: StudioProject.editURL(in: directory))
        var request = RecordingRequest(target: .display(id: 1), mode: .studio)
        request.recordsSystemAudio = true
        request.cameraCorner = .topLeft
        try RecordingSessionInfo(
            request: request, audioTrackKinds: [.system], pixelWidth: 640, pixelHeight: 400, pointsPerPixel: 0.5, frameRate: 30, codec: .h264,
            isWindow: false, createdAt: project.manifest.createdAt, sourceApplication: nil
        ).write(to: directory)
        let result = try await RecordingRecovery.recover(directory)
        #expect(result.mode == .studio)
        // The fixture's real-time writer may drop a few final frames on a busy machine.
        #expect(result.duration > 0.5 && result.duration < 1.1)
        let reopened = try StudioProject.open(directory)
        #expect(reopened.manifest.hasCamera)
        #expect(reopened.edit.camera.corner == .topLeft, "the camera stays where the bubble was put")
        #expect(reopened.events.count == project.events.count)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(RecordingSessionInfo.fileName).path))
    }
}
