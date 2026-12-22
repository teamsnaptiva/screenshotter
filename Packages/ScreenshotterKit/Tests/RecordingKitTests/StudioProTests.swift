import AVFoundation
import AnnotationKit
import CoreImage
import Foundation
import Testing

@testable import RecordingKit

@Suite("Edit timeline")
struct EditTimelineTests {
    @Test func mapsCutsSpeedAndCardsBothWays() throws {
        // Kept 0…4 and 6…10; 2…4 plays at 2×; a 1 s intro and a 2 s outro.
        let timeline = EditTimeline(
            keptRanges: [0...4, 6...10], speedSegments: [SpeedSegment(start: 2, end: 4, rate: 2)], introDuration: 1, outroDuration: 2)
        #expect(timeline.pieces.count == 3)
        #expect(abs(timeline.contentDuration - 7) < 1e-9)
        #expect(abs(timeline.duration - 10) < 1e-9)
        #expect(timeline.position(atMovieTime: 0.5) == .intro(0.5))
        #expect(timeline.position(atMovieTime: 9) == .outro(0.5))
        #expect(timeline.sourceTime(forMovieTime: 0.5) == nil)
        // Movie 1…3 is source 0…2; movie 3…4 is source 2…4 at 2×; movie 4…8 is source 6…10.
        #expect(try #require(timeline.sourceTime(forMovieTime: 2)) == 1)
        #expect(abs(try #require(timeline.sourceTime(forMovieTime: 3.5)) - 3) < 1e-9)
        #expect(abs(try #require(timeline.sourceTime(forMovieTime: 5)) - 7) < 1e-9)
        #expect(timeline.movieTime(forSourceTime: 5) == nil)
        for source in stride(from: 0.0, through: 9.9, by: 0.37) where !(4...6).contains(source) {
            let movie = try #require(timeline.movieTime(forSourceTime: source))
            #expect(abs(try #require(timeline.sourceTime(forMovieTime: movie)) - source) < 1e-9)
        }
    }

    @Test func editDurationIncludesSpeedAndCards() {
        var edit = StudioEdit()
        edit.speedSegments = [SpeedSegment(start: 0, end: 4, rate: 4)]
        edit.intro = TitleCard(isEnabled: true, title: "Hello", duration: 2)
        edit.outro = TitleCard(isEnabled: false, duration: 3)
        #expect(abs(edit.editedDuration(duration: 10) - (1 + 6 + 2)) < 1e-9)
        edit.intro.duration = 20
        #expect(edit.intro.effectiveDuration == 5)
    }

    @Test func cameraArrangementFollowsSegments() {
        var edit = StudioEdit()
        edit.cameraSegments = [CameraSegment(start: 2, end: 4, arrangement: .fullscreen), CameraSegment(start: 5, end: 6, arrangement: .sideBySide)]
        #expect(edit.cameraArrangement(at: 1) == .bubble)
        #expect(edit.cameraArrangement(at: 3) == .fullscreen)
        #expect(edit.cameraArrangement(at: 5.5) == .sideBySide)
    }
}

@Suite("Pauses and captions")
struct PausesAndCaptionsTests {
    @Test func findsQuietMotionlessStretches() {
        let events = [
            RecordingEvent(t: 0.5, kind: .pointer, x: 0.1, y: 0.1),
            RecordingEvent(t: 1, kind: .click, x: 0.1, y: 0.1, button: .left),
            RecordingEvent(t: 6, kind: .key, label: "A"),
            RecordingEvent(t: 7, kind: .pointer, x: 0.2, y: 0.2),
        ]
        // Ten seconds of audio levels; speech from 8 s.
        let levels = (0..<100).map { $0 >= 80 ? Float(0.6) : Float(0.01) }
        let pauses = PauseDetector.pauses(events: events, levels: levels, duration: 10)
        #expect(pauses.count == 1)
        let pause = pauses.first
        #expect(abs((pause?.lowerBound ?? 0) - 1.8) < 0.01)
        #expect(abs((pause?.upperBound ?? 0) - 5.2) < 0.01)
        // Without audio the end of the recording (7.5…10) is also quiet.
        #expect(PauseDetector.pauses(events: events, levels: [], duration: 10).count == 2)
    }

    private func words(_ text: String, start: Double, spacing: Double = 0.3) -> [CaptionWord] {
        text.split(separator: " ").enumerated().map { index, word in
            CaptionWord(text: String(word), start: start + Double(index) * spacing, end: start + Double(index) * spacing + 0.25)
        }
    }

    @Test func segmentsAtPausesAndLineLength() {
        let first = words("Welcome to the tour.", start: 0)
        let second = words("Here is the dashboard with all of your projects and the latest activity from your whole team today", start: 3)
        let captions = CaptionBuilder.captions(from: first + second)
        #expect(captions.first?.text == "Welcome to the tour.")
        for caption in captions {
            let lines = caption.text.split(separator: "\n")
            #expect(lines.count <= CaptionBuilder.maximumLines)
            #expect(lines.allSatisfy { $0.count <= CaptionBuilder.maximumLineLength })
        }
        // Every word appears once, in order.
        #expect(captions.map { $0.words.map(\.text).joined(separator: " ") }.joined(separator: " ") == (first + second).map(\.text).joined(separator: " "))
        for (current, next) in zip(captions, captions.dropFirst()) { #expect(current.end <= next.start) }
    }

    @Test func writesSubRipAndWebVTT() {
        let cues: [(start: Double, end: Double, text: String)] = [(0, 1.5, "Hello"), (3661.25, 3662, "Two\nlines")]
        #expect(CaptionBuilder.srt(cues) == "1\n00:00:00,000 --> 00:00:01,500\nHello\n\n2\n01:01:01,250 --> 01:01:02,000\nTwo\nlines\n")
        #expect(CaptionBuilder.webVTT(cues) == "WEBVTT\n\n00:00:00.000 --> 00:00:01.500\nHello\n\n01:01:01.250 --> 01:01:02.000\nTwo\nlines\n")
    }

    @Test func movieCaptionsFollowCutsAndCards() {
        let timeline = EditTimeline(keptRanges: [0...2, 4...6], speedSegments: [], introDuration: 1, outroDuration: 0)
        let captions = [
            Caption(start: 0.5, end: 1.5, text: "A"), Caption(start: 2.5, end: 3.5, text: "Cut away"), Caption(start: 3, end: 5, text: "B"),
        ]
        let cues = CaptionBuilder.movieCaptions(captions, timeline: timeline)
        #expect(cues.map(\.text) == ["A", "B"])
        #expect(abs(cues[0].start - 1.5) < 1e-9)
        #expect(abs(cues[1].start - 3) < 1e-9 && abs(cues[1].end - 4) < 1e-9)
    }

    @Test func listsChaptersFromZero() {
        let timeline = EditTimeline(keptRanges: [0...200], speedSegments: [], introDuration: 0, outroDuration: 0)
        let list = CaptionBuilder.chapterList([Chapter(time: 75, title: "Setup"), Chapter(time: 10, title: "Basics")], timeline: timeline)
        #expect(list == "0:00 Intro\n0:10 Basics\n1:15 Setup")
    }

    @Test func timedTextCoversTheWholeMovie() throws {
        let format = try #require(TimedText.formatDescription())
        let samples = TimedText.samples(for: [(1, 2, "Hi"), (1.5, 3, "Overlap")], duration: 4, format: format)
        let ranges = samples.map { ($0.presentationTimeStamp.seconds, ($0.presentationTimeStamp + $0.duration).seconds) }
        #expect(ranges.first?.0 == 0)
        #expect(abs((ranges.last?.1 ?? 0) - 4) < 0.01)
        for (a, b) in zip(ranges, ranges.dropFirst()) { #expect(abs(a.1 - b.0) < 0.01) }
    }
}

@Suite("Loudness and voice")
struct LoudnessTests {
    static let rate = 48_000.0

    static func sine(amplitude: Float, seconds: Double, frequency: Double = 997, channels: Int = 1) -> [Float] {
        let frames = Int(seconds * rate)
        var samples = [Float](repeating: 0, count: frames * channels)
        for frame in 0..<frames {
            let value = amplitude * Float(sin(2 * Double.pi * frequency * Double(frame) / rate))
            for channel in 0..<channels { samples[frame * channels + channel] = value }
        }
        return samples
    }

    @Test func measuresASineLikeTheStandard() throws {
        // BS.1770: a full-scale 997 Hz sine in one channel reads −3.01 LUFS; −20 dB lower reads −23.01.
        let loudness = try #require(LoudnessMeter.integratedLoudness(Self.sine(amplitude: 0.1, seconds: 3), channels: 1, sampleRate: Self.rate))
        #expect(abs(loudness - -23.01) < 0.2)
        // The same sine in both channels adds 3 dB.
        let stereo = try #require(LoudnessMeter.integratedLoudness(Self.sine(amplitude: 0.1, seconds: 3, channels: 2), channels: 2, sampleRate: Self.rate))
        #expect(abs(stereo - -20.0) < 0.2)
        #expect(LoudnessMeter.integratedLoudness([Float](repeating: 0, count: 48_000), channels: 1, sampleRate: Self.rate) == nil)
    }

    @Test func streamingMatchesWholeBuffer() throws {
        let samples = Self.speechLike(seconds: 3, level: 0.1)
        var meter = LoudnessMeter(channels: 1, sampleRate: Self.rate)
        var index = 0
        // Uneven chunk sizes, like an asset reader's.
        for size in [1_000, 4_801, 12_345, 777].cycled(until: samples.count) {
            let end = min(samples.count, index + size)
            meter.add(Array(samples[index..<end]))
            index = end
            if index == samples.count { break }
        }
        let whole = try #require(LoudnessMeter.integratedLoudness(samples, channels: 1, sampleRate: Self.rate))
        #expect(abs(try #require(meter.loudness) - whole) < 1e-9)
    }

    @Test func splitsPiecesInSilence() {
        // Tone everywhere except a silent stretch at 1.2…1.3 s.
        let samples = (0..<96_000).map { index -> Float in (57_600..<62_400).contains(index) ? 0 : 0.5 * Float(sin(Double(index) * 0.1)) }
        let split = Transcriber.splitPoint(in: samples, near: 48_000, window: 24_000, sampleRate: Self.rate)
        #expect((57_600..<62_400).contains(split))
    }

    /// Speech-like test signal: half a second of syllables (a harmonic tone, four per second), then half a second of
    /// pause, with quiet room noise throughout.
    static func speechLike(seconds: Double, level: Float) -> [Float] {
        let frames = Int(seconds * rate)
        var generator = SystemRandomNumberGenerator()
        return (0..<frames).map { frame in
            let t = Double(frame) / rate
            let syllable = t.truncatingRemainder(dividingBy: 1) < 0.5 ? max(0, sin(2 * Double.pi * 4 * t)) : 0
            let voice = Float(sin(2 * Double.pi * 180 * t) + 0.5 * sin(2 * Double.pi * 1_200 * t)) * Float(syllable)
            let noise = Float.random(in: -1...1, using: &generator) * 0.004
            return level * voice + noise
        }
    }

    @Test func normalizesToTheTarget() throws {
        for target in AudioProcessing.loudnessTargets {
            let output = AudioEnhancer.normalize(Self.speechLike(seconds: 4, level: 0.05), channels: 1, sampleRate: Self.rate, target: target)
            let loudness = try #require(LoudnessMeter.integratedLoudness(output, channels: 1, sampleRate: Self.rate))
            #expect(abs(loudness - target) < 1, "target \(target), got \(loudness)")
            // The limiter's ceiling is −1 dBFS.
            let ceiling = Float(pow(10.0, -1.0 / 20.0)) + 1e-4
            let peak: Float = output.map(abs).max() ?? 1
            #expect(peak <= ceiling)
        }
    }

    @Test func enhancedVoiceHitsTheTargetAndQuietsTheRoom() throws {
        let input = Self.speechLike(seconds: 5, level: 0.08)
        let output = AudioEnhancer.enhanceVoice(input, channels: 1, sampleRate: Self.rate, target: -16)
        let loudness = try #require(LoudnessMeter.integratedLoudness(output, channels: 1, sampleRate: Self.rate))
        #expect(abs(loudness - -16) < 1)
        // In the pause between phrases (1.7…1.95 s) the room noise is pushed down relative to the voice (peak at 1.06 s).
        func rms(_ samples: ArraySlice<Float>) -> Float { (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot() }
        func ratio(_ samples: [Float]) -> Float {
            rms(samples[Int(1.7 * Self.rate)..<Int(1.95 * Self.rate)]) / rms(samples[Int(1.05 * Self.rate)..<Int(1.08 * Self.rate)])
        }
        // At least 10 dB quieter.
        #expect(ratio(output) < ratio(input) * 0.316)
    }
}

@Suite("Studio Pro edits")
struct StudioProEditTests {
    @Test func decodesAnOlderEditWithNewDefaults() throws {
        let json =
            #"{"trimStart":1,"cuts":[[2,3]],"zoomSegments":[],"frame":{"isEnabled":true,"background":{"gradient":{"_0":"sunset"}},"padding":64,"cornerRadius":12,"shadowRadius":30,"shadowOpacity":0.35,"aspect":"auto"},"camera":{"isVisible":true},"cursor":{"isVisible":true,"scale":1.5},"showsKeystrokes":true,"systemVolume":1,"microphoneVolume":0.8}"#
        let edit = try JSONDecoder().decode(StudioEdit.self, from: Data(json.utf8))
        #expect(edit.trimStart == 1)
        #expect(edit.microphoneVolume == 0.8)
        #expect(edit.cursor.scale == 1.5)
        #expect(edit.cursor.rippleStyle == .ring)
        #expect(edit.cursor.clickAnimation)
        #expect(edit.motionBlur)
        #expect(edit.speedSegments.isEmpty && edit.captions.isEmpty && edit.overlays.isEmpty && edit.chapters.isEmpty)
        #expect(!edit.intro.isEnabled && !edit.outro.isEnabled)
        #expect(edit.audio == AudioProcessing())
        #expect(edit.deviceFrame == .none)
        #expect(edit.backgroundImage == nil)
    }

    @Test func roundTripsEveryNewField() throws {
        var edit = StudioEdit()
        edit.deviceFrame = .browser
        edit.browserAddress = "docs.example.org"
        edit.backgroundImage = "desktop.jpg"
        edit.backgroundBlur = 20
        edit.cameraSegments = [CameraSegment(start: 1, end: 2, arrangement: .sideBySide)]
        edit.speedSegments = [SpeedSegment(start: 3, end: 4, rate: 8)]
        edit.captions = [Caption(start: 0, end: 1, text: "Hi", words: [CaptionWord(text: "Hi", start: 0, end: 0.4)])]
        edit.captionStyle = CaptionStyle(isVisible: false, look: .karaoke, position: .top, size: .large)
        edit.overlays = [VideoOverlay(start: 1, end: 2, annotations: [])]
        edit.intro = TitleCard(isEnabled: true, title: "T", subtitle: "S", duration: 3, logo: "logo.png")
        edit.chapters = [Chapter(time: 2, title: "Two")]
        edit.audio = AudioProcessing(enhanceVoice: false, targetLoudness: -19, normalizeSystemAudio: false)
        edit.cursor.rippleColor = RGBAColor(red: 1, green: 0, blue: 0)
        let decoded = try JSONDecoder().decode(StudioEdit.self, from: JSONEncoder().encode(edit))
        #expect(decoded == edit)
    }

    @Test func decodesAnOlderManifest() throws {
        let json =
            #"{"version":1,"createdAt":0,"duration":3,"screenWidth":100,"screenHeight":50,"pointsPerPixel":0.5,"frameRate":30,"hasCamera":false,"audioTracks":[],"cursors":[],"isWindow":true}"#
        let manifest = try JSONDecoder().decode(StudioManifest.self, from: Data(json.utf8))
        #expect(!manifest.hasAlpha && !manifest.hasDesktopBackground)
        #expect(manifest.isWindow)
        #expect(manifest.version == 1)
    }

    @Test func savingAnOlderProjectMarksItCurrent() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Old-\(UUID().uuidString).screenshotterrec")
        defer { try? FileManager.default.removeItem(at: url) }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var manifest = StudioManifest(
            createdAt: Date(), duration: 1, screenWidth: 10, screenHeight: 10, pointsPerPixel: 1, frameRate: 30, hasCamera: false, cameraWidth: nil,
            cameraHeight: nil, audioTracks: [], cursors: [], isWindow: false, sourceApplication: nil)
        #expect(manifest.version == StudioManifest.currentVersion)
        manifest.version = 1
        try StudioProject.writeManifest(manifest, to: url)
        try StudioProject(url: url, manifest: manifest, edit: StudioEdit(), events: []).saveEdit()
        let reopened = try StudioProject.open(url)
        #expect(reopened.manifest.version == StudioManifest.currentVersion)
    }

    @Test func stylesApplyTheLookAndKeepTheContent() throws {
        var source = StudioEdit()
        source.frame.padding = 120
        source.deviceFrame = .laptop
        source.captionStyle.look = .bar
        source.intro = TitleCard(isEnabled: true, title: "", subtitle: "Brand", duration: 2)
        let style = StudioStyle(name: "Brand", edit: source)
        var target = StudioEdit()
        target.captions = [Caption(start: 0, end: 1, text: "Keep me")]
        target.intro.title = "My video"
        style.apply(to: &target)
        #expect(target.frame.padding == 120 && target.deviceFrame == .laptop && target.captionStyle.look == .bar)
        #expect(target.captions.first?.text == "Keep me")
        #expect(target.intro.title == "My video" && target.intro.subtitle == "Brand" && target.intro.isEnabled)
    }

    @Test func styleLibraryStoresImagesAndTheDefault() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Styles-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let projectURL = root.appendingPathComponent("A.screenshotterrec")
        try FileManager.default.createDirectory(at: projectURL.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: projectURL.appendingPathComponent("assets/background-1.png"))
        let manifest = StudioManifest(
            createdAt: Date(), duration: 1, screenWidth: 10, screenHeight: 10, pointsPerPixel: 1, frameRate: 30, hasCamera: false, cameraWidth: nil,
            cameraHeight: nil, audioTracks: [], cursors: [], isWindow: false, sourceApplication: nil)
        var edit = StudioEdit()
        edit.backgroundImage = "background-1.png"
        let project = StudioProject(url: projectURL, manifest: manifest, edit: edit, events: [])
        let library = StudioStyleLibrary(directory: root.appendingPathComponent("Library"))
        let style = try library.save(name: "Mine", from: project)
        try library.setDefault(style.id)
        // A fresh library reads what was saved.
        let reopened = StudioStyleLibrary(directory: root.appendingPathComponent("Library"))
        #expect(reopened.styles.map(\.name) == ["Mine"])
        #expect(reopened.defaultStyle?.id == style.id)
        // Applying to another project copies the image in.
        let otherURL = root.appendingPathComponent("B.screenshotterrec")
        try FileManager.default.createDirectory(at: otherURL, withIntermediateDirectories: true)
        var other = StudioProject(url: otherURL, manifest: manifest, edit: StudioEdit(), events: [])
        try reopened.apply(style, to: &other)
        let name = try #require(other.edit.backgroundImage)
        #expect(try Data(contentsOf: other.assetURL(name)) == Data([1, 2, 3]))
        try reopened.delete(style.id)
        #expect(reopened.styles.isEmpty && reopened.defaultStyleID == nil)
    }

    @Test func browserFrameKeepsTheRecordingsProportions() {
        let manifest = StudioManifest(
            createdAt: Date(), duration: 1, screenWidth: 1920, screenHeight: 1080, pointsPerPixel: 0.5, frameRate: 30, hasCamera: false,
            cameraWidth: nil, cameraHeight: nil, audioTracks: [], cursors: [], isWindow: false, sourceApplication: nil)
        var edit = StudioEdit()
        edit.deviceFrame = .browser
        let layout = StudioLayout(manifest: manifest, edit: edit, preset: .fhd1080)
        #expect(abs(layout.contentRect.width / layout.contentRect.height - 1920.0 / 1080) < 0.01)
        #expect(layout.screenRect.height > layout.contentRect.height)
    }

    @Test func cameraOnlyWithoutACameraKeepsTheScreen() {
        let manifest = StudioManifest(
            createdAt: Date(), duration: 1, screenWidth: 1600, screenHeight: 1000, pointsPerPixel: 0.5, frameRate: 30, hasCamera: true,
            cameraWidth: 1280, cameraHeight: 720, audioTracks: [], cursors: [], isWindow: false, sourceApplication: nil)
        var edit = StudioEdit()
        edit.camera.isVisible = false
        let layout = StudioLayout(manifest: manifest, edit: edit, preset: .fhd1080)
        #expect(layout.geometry(for: .fullscreen).screenAlpha == 1)
        #expect(layout.geometry(for: .sideBySide).screenAlpha == 1)
    }

    @Test func sideBySideKeepsScreenAndCameraApart() {
        let manifest = StudioManifest(
            createdAt: Date(), duration: 1, screenWidth: 1600, screenHeight: 1000, pointsPerPixel: 0.5, frameRate: 30, hasCamera: true,
            cameraWidth: 1280, cameraHeight: 720, audioTracks: [], cursors: [], isWindow: false, sourceApplication: nil)
        let layout = StudioLayout(manifest: manifest, edit: StudioEdit(), preset: .fhd1080)
        let geometry = layout.geometry(for: .sideBySide)
        let camera = geometry.cameraRect ?? .zero
        #expect(geometry.screenFrame.maxX <= camera.minX + 1)
        #expect(CGRect(origin: .zero, size: layout.canvasSize).contains(camera))
        let fullscreen = layout.geometry(for: .fullscreen)
        #expect(fullscreen.screenAlpha == 0)
        let halfway = layout.geometry(for: .bubble).interpolated(to: fullscreen, progress: 0.5)
        #expect(halfway.screenAlpha > 0 && halfway.screenAlpha < 1)
    }
}

@Suite(
    "Studio Pro export", .serialized,
    .disabled(if: TestEnvironment.isHostedCI, "Video encoding and GPU rendering run locally (make ci, pre-push hook); hosted CI machines are virtual and slow"))
struct StudioProExportTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("StudioPro-\(UUID().uuidString).screenshotterrec")

    @Test func speedAndCardsChangeTheMovieLength() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var project = try await StudioFixture.make(in: directory, duration: 2, withCamera: false)
        project.edit.speedSegments = [SpeedSegment(start: 0.5, end: 1.5, rate: 2)]
        project.edit.intro = TitleCard(isEnabled: true, title: "Intro", duration: 1)
        let output = directory.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: output) }
        try await MovieExporter.export(project: project, options: ExportOptions(format: .mp4(.h264), sizePreset: .hd720), to: output)
        // The fixture records video and audio in real time, and on a busy machine either can end a little early:
        // expect what each track actually holds. Recording time t plays at: 1 s of intro, then 0…0.5 s at 1×,
        // 0.5…1.5 s at 2× and the rest at 1×.
        func movieTime(_ t: Double) -> Double { 1 + min(t, 0.5) + max(0, min(t, 1.5) - 0.5) / 2 + max(0, t - 1.5) }
        let source = AVURLAsset(url: project.screenMovieURL)
        let recordedVideo = try await source.loadTracks(withMediaType: .video).first!.load(.timeRange).end.seconds
        let recordedAudio = try await source.loadTracks(withMediaType: .audio).first!.load(.timeRange).end.seconds
        let expected = movieTime(min(2, recordedVideo))
        let asset = AVURLAsset(url: output)
        let movieDuration = try await asset.load(.duration).seconds
        #expect(abs(movieDuration - expected) < 0.1, "duration \(movieDuration), expected \(expected)")
        let audio = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let audioEnd = try await audio.load(.timeRange).end.seconds
        let expectedAudioEnd = min(expected, movieTime(min(2, recordedAudio)))
        #expect(abs(audioEnd - expectedAudioEnd) < 0.15, "audio ends at \(audioEnd), expected \(expectedAudioEnd)")
    }

    @Test func lookChangesKeepTheAssembledMovie() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var project = try await StudioFixture.make(in: directory, duration: 2, withCamera: false)
        project.edit.intro = TitleCard(isEnabled: true, title: "Intro", duration: 1)
        let playable = try await StudioPlayable.make(project: project, maximumSize: CGSize(width: 800, height: 500))

        // Typing a card title and changing the background only redraw frames.
        var typed = project
        typed.edit.intro.title = "Intro with spaces "
        typed.edit.intro.subtitle = "A subtitle"
        typed.edit.frame.background = .wallpaper(Wallpaper.all[1].id)
        let restyled = try #require(playable.restyled(for: typed, maximumSize: CGSize(width: 800, height: 500)))
        #expect(restyled.composition === playable.composition)
        #expect(restyled.renderer.edit.intro.title == "Intro with spaces ")
        let instruction = try #require(restyled.videoComposition.instructions.first as? StudioInstruction)
        #expect(instruction.renderer === restyled.renderer)
        #expect(playable.videoComposition.instructions.first.map { ($0 as? StudioInstruction)?.renderer === playable.renderer } == true)

        // Timing, audio and size changes need the movie assembled again.
        var longer = project
        longer.edit.intro.duration = 2
        #expect(playable.restyled(for: longer, maximumSize: CGSize(width: 800, height: 500)) == nil)
        var faster = project
        faster.edit.speedSegments = [SpeedSegment(start: 0.5, end: 1.5, rate: 2)]
        #expect(playable.restyled(for: faster, maximumSize: CGSize(width: 800, height: 500)) == nil)
        var quieter = project
        quieter.edit.microphoneVolume = 0.5
        #expect(playable.restyled(for: quieter, maximumSize: CGSize(width: 800, height: 500)) == nil)
    }

    @Test func embedsCaptionsAndChaptersAndWritesSidecars() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var project = try await StudioFixture.make(in: directory, duration: 2, withCamera: false)
        project.edit.captions = [Caption(start: 0.2, end: 0.9, text: "First"), Caption(start: 1.1, end: 1.8, text: "Second")]
        project.edit.chapters = [Chapter(time: 0, title: "Start"), Chapter(time: 1, title: "Middle")]
        project.edit.captionLanguage = "tr-TR"
        let output = directory.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).mp4")
        let srt = output.deletingPathExtension().appendingPathExtension("srt")
        let vtt = output.deletingPathExtension().appendingPathExtension("vtt")
        defer { [output, srt, vtt].forEach { try? FileManager.default.removeItem(at: $0) } }
        try await MovieExporter.export(project: project, options: ExportOptions(format: .mp4(.h264), sizePreset: .hd720), to: output)
        let asset = AVURLAsset(url: output)
        let textTracks = try await asset.loadTracks(withMediaType: .text)
        #expect(textTracks.count == 2)
        #expect(try await textTracks[0].load(.languageCode) == "tur")
        let locale = try #require(try await asset.load(.availableChapterLocales).first)
        #expect(locale.language.languageCode == "tr")
        let groups = try await asset.loadChapterMetadataGroups(withTitleLocale: locale, containingItemsWithCommonKeys: [])
        #expect(groups.count == 2)
        let titles = try await groups.asyncMap { group in try await group.items.first?.load(.stringValue) }
        #expect(titles == ["Start", "Middle"])
        #expect(try String(contentsOf: srt, encoding: .utf8).contains("Second"))
        #expect(try String(contentsOf: vtt, encoding: .utf8).hasPrefix("WEBVTT"))
    }

    @Test func levelsSystemAudioToTheTarget() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var project = try await StudioFixture.make(in: directory, duration: 2, withCamera: false)
        project.edit.audio.targetLoudness = -19
        #expect(AudioEnhancer.needsPreparation(project))
        try await AudioEnhancer.prepare(project)
        #expect(!AudioEnhancer.needsPreparation(project))
        let url = try #require(AudioEnhancer.processedURL(for: .system, project: project))
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let channels = Int(buffer.format.channelCount)
        var interleaved = [Float](repeating: 0, count: Int(buffer.frameLength) * channels)
        for frame in 0..<Int(buffer.frameLength) {
            for channel in 0..<channels { interleaved[frame * channels + channel] = buffer.floatChannelData![channel][frame] }
        }
        let loudness = try #require(LoudnessMeter.integratedLoudness(interleaved, channels: channels, sampleRate: file.processingFormat.sampleRate))
        #expect(abs(loudness - -19) < 1)
        // Two preparations at once (editor and export) run one after the other and leave a valid file.
        project.edit.audio.targetLoudness = -16
        let snapshot = project
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await AudioEnhancer.prepare(snapshot) }
            group.addTask { try await AudioEnhancer.prepare(snapshot) }
            try await group.waitForAll()
        }
        let levelled = try #require(AudioEnhancer.processedURL(for: .system, project: project))
        #expect(try AVAudioFile(forReading: levelled).length > 48_000)
        // A different target makes the cached file stale.
        project.edit.audio.targetLoudness = -14
        #expect(AudioEnhancer.processedURL(for: .system, project: project) == nil)
    }

    @Test func audioChunksKeepTheirPlaceOnTheTimeline() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("late-audio.mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            ])
        input.expectsMediaDataInRealTime = false
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        // Audio starts 0.3 s in, like a microphone that comes up after the first video frame.
        var frame = 14_400
        while frame < 96_000 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            input.append(SyntheticMedia.audioSample(frames: 1_600, channels: 2, hostTime: CMTime(value: CMTimeValue(frame), timescale: 48_000), amplitude: 0.5))
            frame += 1_600
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 96_000, timescale: 48_000))
        await writer.finishWriting()
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        var samples: [Float] = []
        try TrackSource(asset: asset, track: track, channels: 1).forEachChunk { samples += $0 }
        func level(_ range: Range<Int>) -> Float { samples[range].map(abs).max() ?? 0 }
        try #require(abs(samples.count - 96_000) < 1_600)
        #expect(level(0..<14_000) < 0.001, "silence before the first sample")
        #expect(level(15_000..<90_000) > 0.1)
    }

    @Test func keepsAlphaThroughHEVCWindowCapture() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("alpha.mov")
        let queue = DispatchQueue(label: "alpha")
        let writer = try MovieWriter(
            url: url, encoding: VideoEncoding(pixelSize: CGSize(width: 320, height: 200), codec: .hevc, frameRate: 30, bitrate: 2_000_000, keepsAlpha: true),
            audio: [:], queue: queue, timeline: SharedTimeline())
        for frame in 0..<15 {
            let time = CMTime(seconds: 100 + Double(frame) / 30, preferredTimescale: 600)
            queue.sync { writer.appendVideo(AlphaMedia.roundedWindow(width: 320, height: 200, hostTime: time)) }
            try await Task.sleep(for: .milliseconds(4))
        }
        let end = CMTime(seconds: 100.5, preferredTimescale: 600)
        _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CMTime, Error>) in
            queue.async { writer.finish(at: end) { continuation.resume(with: $0) } }
        }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        let image = try await generator.image(at: CMTime(seconds: 0.1, preferredTimescale: 600)).image
        let pixels = SnapshotHelper.pixels(image)
        // The corner is transparent, the middle opaque.
        #expect(pixels[3] < 40)
        let middle = ((image.height / 2) * image.width + image.width / 2) * 4
        #expect(pixels[middle + 3] > 215)
    }

    private func renderer(_ change: (inout StudioProject) -> Void) async throws -> StudioRenderer {
        var project = try await StudioFixture.make(in: directory, duration: 1)
        change(&project)
        return StudioRenderer(project: project, preset: .native)
    }

    private static let screen = CIImage(color: CIColor(red: 0.95, green: 0.95, blue: 0.95)).cropped(to: CGRect(x: 0, y: 0, width: 640, height: 400))
    private static let camera = CIImage(color: CIColor(red: 0.2, green: 0.5, blue: 0.9)).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 180))

    @Test func rendersBrowserFrameWithPillCaption() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let renderer = try await renderer { project in
            project.edit.deviceFrame = .browser
            project.edit.frame.background = .wallpaper("lagoon")
            project.edit.captions = [Caption(start: 0, end: 1, text: "Captions stay readable on any background")]
            project.edit.camera.isVisible = false
        }
        let image = try #require(renderer.image(screen: Self.screen, camera: Self.camera, at: 0.3))
        try SnapshotHelper.assertSnapshot(image, named: "studio-browser-caption")
    }

    @Test func roundsTheBrowserFrameAroundATransparentWindow() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let renderer = try await renderer { project in
            project.manifest.hasAlpha = true
            project.edit.deviceFrame = .browser
            project.edit.frame.cornerRadius = 40
            project.edit.frame.background = .wallpaper("lagoon")
            project.edit.camera.isVisible = false
            project.edit.cursor.isVisible = false
        }
        // A dark window whose own rounded corners are transparent, as a window recorded with alpha arrives.
        let window = CIImage(cgImage: Self.roundedWindowImage(width: 640, height: 400, radius: 30, gray: 0.2))
        let image = try #require(renderer.image(screen: window, camera: nil, at: 0.3))
        try SnapshotHelper.assertSnapshot(image, named: "studio-browser-window")
    }

    private static func roundedWindowImage(width: Int, height: Int, radius: CGFloat, gray: CGFloat) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: gray, alpha: 1))
        context.addPath(
            CGPath(roundedRect: CGRect(x: 0, y: 0, width: width, height: height), cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.fillPath()
        return context.makeImage()!
    }

    @Test func rendersSideBySideCamera() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let renderer = try await renderer { project in
            project.edit.cameraSegments = [CameraSegment(start: 0, end: 1, arrangement: .sideBySide)]
            project.edit.motionBlur = false
        }
        let image = try #require(renderer.image(screen: Self.screen, camera: Self.camera, at: 0.6))
        try SnapshotHelper.assertSnapshot(image, named: "studio-side-by-side")
    }

    @Test func rendersIntroCard() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let renderer = try await renderer { project in
            project.edit.intro = TitleCard(isEnabled: true, title: "Getting Started", subtitle: "A two-minute tour", duration: 2)
        }
        let image = try #require(renderer.image(screen: Self.screen, camera: Self.camera, at: 1))
        try SnapshotHelper.assertSnapshot(image, named: "studio-intro-card")
    }
}

enum AlphaMedia {
    /// A BGRA frame of an opaque rounded window on a transparent background.
    static func roundedWindow(width: Int, height: Int, hostTime: CMTime) -> CMSampleBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attributes, &pixelBuffer)
        let buffer = pixelBuffer!
        CVPixelBufferLockBaseAddress(buffer, [])
        let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.9, green: 0.9, blue: 0.95, alpha: 1))
        context.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: width, height: height), cornerWidth: 30, cornerHeight: 30, transform: nil))
        context.fillPath()
        CVPixelBufferUnlockBaseAddress(buffer, [])
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: hostTime, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: format!, sampleTiming: &timing, sampleBufferOut: &sample)
        return sample!
    }
}

extension Array {
    func asyncMap<T>(_ transform: (Element) async throws -> T) async rethrows -> [T] {
        var results: [T] = []
        for element in self { results.append(try await transform(element)) }
        return results
    }
}

extension Array {
    /// The elements repeated until their sum covers `total` (for chunk sizes).
    func cycled(until total: Int) -> [Element] where Element == Int {
        var result: [Int] = []
        var sum = 0
        while sum < total {
            for value in self where sum < total {
                result.append(value)
                sum += value
            }
        }
        return result
    }
}
