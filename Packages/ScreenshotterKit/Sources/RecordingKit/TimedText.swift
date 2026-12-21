@preconcurrency import AVFoundation
import CoreMedia
import Foundation

/// Builds 3GPP timed text (`tx3g`) samples, the text format MP4 and QuickTime use for subtitles and chapter titles.
enum TimedText {
    /// A tx3g format description with a default style (white text, no background).
    static func formatDescription() -> CMFormatDescription? {
        let extensions: [CFString: Any] = [
            kCMTextFormatDescriptionExtension_DisplayFlags: 0,
            kCMTextFormatDescriptionExtension_BackgroundColor: [
                kCMTextFormatDescriptionColor_Red: 0, kCMTextFormatDescriptionColor_Green: 0, kCMTextFormatDescriptionColor_Blue: 0,
                kCMTextFormatDescriptionColor_Alpha: 0,
            ],
            kCMTextFormatDescriptionExtension_DefaultTextBox: [
                kCMTextFormatDescriptionRect_Top: 0, kCMTextFormatDescriptionRect_Left: 0, kCMTextFormatDescriptionRect_Bottom: 0,
                kCMTextFormatDescriptionRect_Right: 0,
            ],
            kCMTextFormatDescriptionExtension_DefaultStyle: [
                kCMTextFormatDescriptionStyle_StartChar: 0, kCMTextFormatDescriptionStyle_EndChar: 0, kCMTextFormatDescriptionStyle_Font: 1,
                kCMTextFormatDescriptionStyle_FontFace: 0, kCMTextFormatDescriptionStyle_FontSize: 18,
                kCMTextFormatDescriptionStyle_ForegroundColor: [
                    kCMTextFormatDescriptionColor_Red: 255, kCMTextFormatDescriptionColor_Green: 255, kCMTextFormatDescriptionColor_Blue: 255,
                    kCMTextFormatDescriptionColor_Alpha: 255,
                ],
            ],
            kCMTextFormatDescriptionExtension_FontTable: ["1": "Helvetica"],
            kCMTextFormatDescriptionExtension_HorizontalJustification: 1,
            kCMTextFormatDescriptionExtension_VerticalJustification: -1,
        ]
        var description: CMFormatDescription?
        let status = CMFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, mediaType: kCMMediaType_Text, mediaSubType: kCMTextFormatType_3GText,
            extensions: extensions as CFDictionary, formatDescriptionOut: &description)
        return status == noErr ? description : nil
    }

    /// Sample buffers covering `0…duration`: one per cue, with empty samples in the gaps (tx3g tracks are continuous).
    static func samples(for cues: [(start: Double, end: Double, text: String)], duration: Double, format: CMFormatDescription) -> [CMSampleBuffer] {
        var timeline: [(start: Double, end: Double, text: String)] = []
        var cursor = 0.0
        for cue in cues.sorted(by: { $0.start < $1.start }) {
            let start = max(cursor, cue.start)
            let end = min(duration, cue.end)
            guard end > start else { continue }
            if start > cursor { timeline.append((cursor, start, "")) }
            timeline.append((start, end, cue.text))
            cursor = end
        }
        if duration > cursor { timeline.append((cursor, duration, "")) }
        return timeline.compactMap { sample($0.text, start: $0.start, end: $0.end, format: format) }
    }

    private static func sample(_ text: String, start: Double, end: Double, format: CMFormatDescription) -> CMSampleBuffer? {
        // A tx3g sample is a big-endian 16-bit length followed by UTF-8 text.
        let utf8 = Array(text.utf8.prefix(65_535))
        var bytes: [UInt8] = [UInt8(utf8.count >> 8), UInt8(utf8.count & 0xFF)] + utf8
        var block: CMBlockBuffer?
        guard
            CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes.count, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                offsetToData: 0, dataLength: bytes.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
            let block, CMBlockBufferReplaceDataBytes(with: &bytes, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count) == noErr
        else { return nil }
        var timing = CMSampleTimingInfo(
            duration: CMTime(seconds: end - start, preferredTimescale: 600), presentationTimeStamp: CMTime(seconds: start, preferredTimescale: 600),
            decodeTimeStamp: .invalid)
        var size = bytes.count
        var sample: CMSampleBuffer?
        let status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        return status == noErr ? sample : nil
    }
}
