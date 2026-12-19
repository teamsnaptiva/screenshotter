import Foundation
import RecordingKit
import Testing

@testable import SettingsKit

@Suite("Recording commands and settings")
struct RecordingSettingsTests {
    private func command(_ string: String) -> URLCommand? { URLCommand(url: URL(string: string)!) }

    @Test func parsesRecordCommands() {
        #expect(command("screenshotter://record") == .record(RecordCommand(target: .area)))
        #expect(command("screenshotter://record/stop") == .stopRecording)
        #expect(command("screenshotter://record/pause") == .togglePauseRecording)
        #expect(command("screenshotter://record/resume") == .togglePauseRecording)
        #expect(command("screenshotter://record/cancel") == .cancelRecording)
        #expect(command("screenshotter://record/rewind") == nil)
        #expect(command("screenshotter://record?rect=10,20,0,5") == nil)
    }

    @Test func parsesRecordOptions() throws {
        guard
            case .record(let options) = command(
                "screenshotter://record?mode=fullscreen&duration=9999&audio=system,mic&camera=off&fps=30&codec=HEVC&size=1080&studio=1")
        else {
            Issue.record("not a record command")
            return
        }
        #expect(options.target == .fullscreen)
        #expect(options.duration == 3600)
        #expect(options.systemAudio == true)
        #expect(options.microphone == true)
        #expect(options.camera == false)
        #expect(options.frameRate == 30)
        #expect(options.codec == "hevc")
        #expect(options.size == "1080")
        #expect(options.studio == true)

        var base = RecordingPreferences()
        base.recordsCamera = true
        let applied = options.applied(to: base)
        #expect(applied.recordsSystemAudio && applied.recordsMicrophone)
        #expect(!applied.recordsCamera)
        #expect(applied.frameRate == .fps30)
        #expect(applied.codec == .hevc)
        #expect(applied.sizePreset == .fhd1080)
        #expect(applied.mode == .studio)
    }

    @Test func leftOutOptionsKeepTheUsersSettings() {
        guard case .record(let options) = command("screenshotter://record?rect=0,0,640,480&mic=off&fps=50") else {
            Issue.record("not a record command")
            return
        }
        #expect(options.rect == CGRect(x: 0, y: 0, width: 640, height: 480))
        #expect(options.frameRate == nil)
        var base = RecordingPreferences()
        base.recordsMicrophone = true
        base.quality = .maximum
        let applied = options.applied(to: base)
        #expect(!applied.recordsMicrophone)
        #expect(applied.quality == .maximum)
        #expect(applied.frameRate == base.frameRate)
    }

    @Test func recordingIsACaptureMode() {
        #expect(command("screenshotter://capture?mode=recording") == .capture(mode: .recording, delay: 0, actions: nil, rect: nil))
    }

    @Test func settingsWithoutRecordingDecodeWithDefaults() throws {
        let decoded = try JSONDecoder().decode(SettingsSnapshot.self, from: Data(#"{"playSounds":false}"#.utf8))
        #expect(decoded.recording == RecordingPreferences())
        #expect(decoded.recording.filenameTemplate == RecordingPreferences.defaultFilenameTemplate)
    }
}
