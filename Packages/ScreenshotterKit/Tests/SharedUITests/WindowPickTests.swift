import AnnotationKit
import AppKit
import SettingsKit
import Testing

@testable import CaptureKit
@testable import SharedUI

@MainActor
@Suite("Window picking", .serialized)
struct WindowPickTests {
    /// Needs at least one normal window on screen, which headless CI machines do not have.
    nonisolated static var hasOnScreenWindow: Bool {
        WindowList.onScreenWindows(excludingPID: nil).contains { $0.layer == 0 }
    }

    @Test(.enabled(if: hasOnScreenWindow, "requires a normal window on screen"))
    func pickWindowDetectsRealWindowsAndFinishes() async throws {
        let screen = try #require(NSScreen.screens.first)
        let windows = WindowList.onScreenWindows(excludingPID: nil)
        let target = try #require(windows.first { $0.layer == 0 && screen.frame.contains($0.frame.center) })
        let size = screen.frame.size
        let ctx = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
        let snapshot = DisplaySnapshot(displayID: screen.displayID, frame: screen.frame, scale: 1, image: ctx.makeImage()!)
        let defaults = UserDefaults(suiteName: "WindowPick-\(UUID())")!
        var result: OverlayResult?
        let controller = OverlayController(snapshots: [snapshot], windows: windows, mode: .pickWindow, settings: AppSettings(defaults: defaults)) {
            result = $0
        }
        controller.prepareWindows()
        let view = try #require(controller.view(for: screen.displayID))
        let local = ScreenGeometry.localPoint(fromAppKit: target.frame.center, screenFrame: screen.frame)
        #expect(controller.hoveredWindow(at: local, on: snapshot) != nil, "hover should find \(target.ownerName)")
        let down = NSEvent.mouseEvent(
            with: .leftMouseDown, location: view.convert(local, to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        let up = NSEvent.mouseEvent(
            with: .leftMouseUp, location: view.convert(local, to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        controller.mouseDown(down, at: local, in: view)
        controller.mouseUp(up, at: local, in: view)
        try await Task.sleep(for: .milliseconds(100))
        guard case .window(let picked)? = result else {
            Issue.record("click did not pick a window: \(String(describing: result))")
            return
        }
        #expect(picked.id == target.id, "picked \(picked.ownerName) instead of \(target.ownerName)")
        #expect(!WindowList.ignoredOwners.contains(picked.ownerName))
    }

    /// Regression: finishing the overlay from a click releases the controller while the view is still handling the
    /// mouse-up event (it updates the cursor afterwards). This used to crash with an unowned reference.
    @Test func finishingFromAClickWhileTheControllerIsReleasedDoesNotCrash() async throws {
        let screen = try #require(NSScreen.screens.first)
        let size = screen.frame.size
        let ctx = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
        let snapshot = DisplaySnapshot(displayID: screen.displayID, frame: screen.frame, scale: 1, image: ctx.makeImage()!)
        let defaults = UserDefaults(suiteName: "WindowPick-\(UUID())")!
        var controller: OverlayController? = OverlayController(
            snapshots: [snapshot], windows: [], mode: .pickRegion(purpose: .recognizeText), settings: AppSettings(defaults: defaults)
        ) { _ in }
        weak let released = controller
        controller?.prepareWindows()
        let view = try #require(controller?.view(for: screen.displayID))
        controller = nil
        #expect(released == nil, "the view must not keep the controller alive on its own")
        func send(_ type: NSEvent.EventType, _ point: CGPoint) {
            let event = NSEvent.mouseEvent(
                with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            switch type {
            case .leftMouseDown: view.mouseDown(with: event)
            case .leftMouseDragged: view.mouseDragged(with: event)
            default: view.mouseUp(with: event)
            }
        }
        send(.leftMouseDown, CGPoint(x: 20, y: 20))
        send(.leftMouseDragged, CGPoint(x: 220, y: 160))
        send(.leftMouseUp, CGPoint(x: 220, y: 160))
        try await Task.sleep(for: .milliseconds(100))
    }
}
