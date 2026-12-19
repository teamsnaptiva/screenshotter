import AVFoundation
import AppKit
import Foundation
import RecordingKit
import SettingsKit
import Testing

@testable import CaptureKit
@testable import SharedUI

/// Drives the recording picker, the recording editor and the recording controller with synthetic input.
@MainActor
@Suite("Recording interactions", .serialized)
struct RecordingInteractionTests {
    private func makePicker(
        windows: [WindowInfo], completion: @escaping (OverlayResult) -> Void
    ) throws
        -> (OverlayController, OverlayView, DisplaySnapshot, NSScreen)
    {
        let screen = try #require(NSScreen.screens.first)
        let size = screen.frame.size
        let ctx = try #require(
            CGContext(
                data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue))
        let snapshot = DisplaySnapshot(displayID: screen.displayID, frame: screen.frame, scale: 1, image: try #require(ctx.makeImage()))
        let settings = AppSettings(defaults: UserDefaults(suiteName: "RecordingPick-\(UUID())")!)
        let controller = OverlayController(
            snapshots: [snapshot], windows: windows, mode: .pickRegion(purpose: .recording), settings: settings, completion: completion)
        controller.prepareWindows()
        let view = try #require(controller.view(for: screen.displayID))
        return (controller, view, snapshot, screen)
    }

    private func mouse(_ type: NSEvent.EventType, _ point: CGPoint, in view: OverlayView) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    private func click(_ point: CGPoint, controller: OverlayController, view: OverlayView) {
        controller.mouseDown(mouse(.leftMouseDown, point, in: view), at: point, in: view)
        controller.mouseUp(mouse(.leftMouseUp, point, in: view), at: point, in: view)
    }

    /// A window in the middle of the screen, as WindowList would report it.
    private func fakeWindow(on screen: NSScreen) -> WindowInfo {
        let frame = CGRect(x: screen.frame.minX + 200, y: screen.frame.minY + 150, width: 500, height: 320)
        return WindowInfo(id: 4242, frame: frame, title: "Document", ownerName: "TextEdit", ownerPID: 999, layer: 0)
    }

    @Test func draggingPicksAnArea() async throws {
        var result: OverlayResult?
        let (controller, view, _, _) = try makePicker(windows: []) { result = $0 }
        #expect(controller.windowSnappingActive, "recording highlights windows by default")
        let start = CGPoint(x: 40, y: 40)
        let end = CGPoint(x: 440, y: 290)
        controller.mouseDown(mouse(.leftMouseDown, start, in: view), at: start, in: view)
        controller.mouseDragged(mouse(.leftMouseDragged, end, in: view), at: end, in: view)
        controller.mouseUp(mouse(.leftMouseUp, end, in: view), at: end, in: view)
        try await Task.sleep(for: .milliseconds(50))
        guard case .region(_, let rect)? = result else {
            Issue.record("dragging did not return an area: \(String(describing: result))")
            return
        }
        #expect(rect == CGRect(x: 40, y: 40, width: 400, height: 250))
    }

    @Test func clickingAHighlightedWindowRecordsThatWindow() async throws {
        let screen = try #require(NSScreen.screens.first)
        let window = fakeWindow(on: screen)
        var result: OverlayResult?
        let (controller, view, _, _) = try makePicker(windows: [window]) { result = $0 }
        let point = ScreenGeometry.localPoint(fromAppKit: CGPoint(x: window.frame.midX, y: window.frame.midY), screenFrame: screen.frame)
        click(point, controller: controller, view: view)
        try await Task.sleep(for: .milliseconds(50))
        guard case .window(let picked)? = result else {
            Issue.record("clicking a window did not pick it: \(String(describing: result))")
            return
        }
        #expect(picked.id == window.id)
    }

    @Test func spaceTurnsOffHighlightingSoAClickRecordsTheWholeDisplay() async throws {
        let screen = try #require(NSScreen.screens.first)
        let window = fakeWindow(on: screen)
        var result: OverlayResult?
        let (controller, view, snapshot, _) = try makePicker(windows: [window]) { result = $0 }
        let space = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil,
            characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!
        controller.keyDown(space, in: view)
        #expect(!controller.windowSnappingActive)
        let point = ScreenGeometry.localPoint(fromAppKit: CGPoint(x: window.frame.midX, y: window.frame.midY), screenFrame: screen.frame)
        click(point, controller: controller, view: view)
        try await Task.sleep(for: .milliseconds(50))
        guard case .region(_, let rect)? = result else {
            Issue.record("the click did not select the display: \(String(describing: result))")
            return
        }
        #expect(rect.size == snapshot.pointSize)
    }

    // MARK: - Editor

    private func makeEditor() async throws -> (RecordingEditorModel, URL, UndoManager) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("EditorModel-\(UUID().uuidString).screenshotterrec")
        try await RecordingFixture.make(in: directory)
        let model = RecordingEditorModel(project: try StudioProject.open(directory))
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        return (model, directory, undo)
    }

    @Test(
        .disabled(
            if: TestEnvironment.isHostedCI, "Video encoding and GPU rendering run locally (make ci, pre-push hook); hosted CI machines are virtual and slow"))
    func editorTrimsCutsAndRestores() async throws {
        let (model, directory, _) = try await makeEditor()
        defer {
            model.tearDown()
            try? FileManager.default.removeItem(at: directory)
        }
        model.setTrim(start: 0.2)
        model.setTrim(end: 1.4)
        #expect(model.edit.trimStart == 0.2)
        #expect(model.edit.trimEnd == 1.4)
        // Trim handles cannot cross.
        model.setTrim(start: 5)
        #expect(model.edit.trimStart <= 1.2)
        model.setTrim(start: 0.2)

        model.selection = 0.5...0.7
        model.cutSelection()
        model.selection = 0.65...0.9
        model.cutSelection()
        #expect(model.edit.cuts == [0.5...0.9], "overlapping cuts merge")
        #expect(model.selection == nil)
        #expect(abs(model.editedDuration - 0.8) < 0.0001)

        // Seeking into a cut lands on the next kept moment.
        model.seek(toSource: 0.6)
        #expect(model.playhead == 0.9)

        model.restoreCut(0.5...0.9)
        #expect(model.edit.cuts.isEmpty)
    }

    @Test(
        .disabled(
            if: TestEnvironment.isHostedCI, "Video encoding and GPU rendering run locally (make ci, pre-push hook); hosted CI machines are virtual and slow"))
    func editorZoomsAreClampedAndDeletable() async throws {
        let (model, directory, _) = try await makeEditor()
        defer {
            model.tearDown()
            try? FileManager.default.removeItem(at: directory)
        }
        model.edit.zoomSegments = []
        model.seek(toSource: 0.5)
        model.addZoom()
        let id = try #require(model.selectedZoomID)
        model.updateZoom(id) { zoom in
            zoom.scale = 9
            zoom.start = -3
        }
        let zoom = try #require(model.selectedZoom)
        #expect(zoom.scale == 4)
        #expect(zoom.start == 0)
        #expect(zoom.end <= model.duration)
        model.deleteSelectedZoom()
        #expect(model.edit.zoomSegments.isEmpty)
        model.suggestZooms()
        #expect(!model.edit.zoomSegments.isEmpty, "the fixture's click suggests a zoom")
    }

    @Test(
        .disabled(
            if: TestEnvironment.isHostedCI, "Video encoding and GPU rendering run locally (make ci, pre-push hook); hosted CI machines are virtual and slow"))
    func editorChangesSettleIntoOneUndoStep() async throws {
        let (model, directory, undo) = try await makeEditor()
        defer {
            model.tearDown()
            try? FileManager.default.removeItem(at: directory)
        }
        let original = model.edit.frame.padding
        undo.beginUndoGrouping()
        for value in stride(from: 60.0, through: 120.0, by: 10) { model.edit.frame.padding = value }
        try await Task.sleep(for: .milliseconds(700))
        undo.endUndoGrouping()
        #expect(undo.canUndo)
        undo.undo()
        #expect(model.edit.frame.padding == original)
        #expect(undo.canRedo)
        undo.redo()
        #expect(model.edit.frame.padding == 120)
    }

    // MARK: - Camera bubble

    @Test func cameraBubbleResizesRoundsAndStaysInsideTheArea() throws {
        let area = CGRect(x: 100, y: 100, width: 800, height: 500)
        let bubble = CameraBubblePanel(session: AVCaptureSession(), style: CameraStyle(shape: .circle, size: .medium), near: area)
        #expect(bubble.frame.size == CGSize(width: 220, height: 220))
        #expect(area.contains(bubble.frame), "the bubble starts inside the recorded area so it is recorded")

        let corner = bubble.frame.maxX
        bubble.apply(CameraStyle(shape: .roundedRectangle, size: .large, cornerFraction: 0.25))
        #expect(bubble.frame.size == CGSize(width: 300, height: 300))
        #expect(bubble.frame.maxX == corner, "growing keeps the bottom-right corner in place")
        let preview = try #require(bubble.contentView?.layer?.sublayers?.first)
        #expect(preview.cornerRadius == 75)

        bubble.setFrameOrigin(CGPoint(x: 2000, y: -400))
        bubble.keepOnScreen(within: area)
        #expect(area.contains(bubble.frame))
        bubble.close()
    }

    // MARK: - Controller

    @Test func setupBarOpensAndCancels() async throws {
        let screen = try #require(NSScreen.screens.first)
        let settings = AppSettings(defaults: UserDefaults(suiteName: "RecordingController-\(UUID())")!)
        var outcome: RecordingController.Outcome?
        var statuses: [RecordingController.Status] = []
        let controller = RecordingController(
            target: .display(id: screen.displayID), targetFrame: screen.frame, targetScreen: screen, targetName: "Fullscreen", settings: settings,
            captureService: ScreenCaptureService()
        ) { outcome = $0 }
        controller.onStatusChange = { statuses.append($0) }
        controller.show()
        #expect(statuses == [.setup])
        #expect(!controller.isRecording)
        #expect(!controller.isFinishing)
        controller.cancel()
        try await Task.sleep(for: .milliseconds(50))
        guard case .cancelled? = outcome else {
            Issue.record("cancelling the setup bar did not finish the controller: \(String(describing: outcome))")
            return
        }
    }
}
