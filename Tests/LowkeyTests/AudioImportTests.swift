import AVFoundation
import XCTest
@testable import Lowkey

final class AudioImportTests: XCTestCase {
    func testRejectsOverlongImportWithoutSavingAConvertedCopy() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("too-long.wav")
        let original = Recorder.wav(from: Data(count: 121 * 32_000))
        try original.write(to: source)
        XCTAssertThrowsError(try ImportedAudio.prepare(source)) { error in
            guard case TranscriberError.tooLarge = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["too-long.wav"])
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    func testConvertsStereo44100AudioAndPreservesOriginal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("original.caf")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100))
        buffer.frameLength = 44100
        for channel in 0..<2 {
            for i in 0..<44100 { buffer.floatChannelData![channel][i] = sin(Float(i) * 0.03) * 0.1 }
        }
        do {
            var settings = format.settings
            settings[AVLinearPCMIsNonInterleaved] = false
            let file = try AVAudioFile(forWriting: source, settings: settings)
            try file.write(from: buffer)
        }
        let before = try Data(contentsOf: source)
        let imported = try ImportedAudio.prepare(source)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["original.caf"])
        let url = root.appendingPathComponent("normalized.wav")
        try Recorder.wav(from: imported.pcm).write(to: url)
        let audio = try AVAudioFile(forReading: url)
        XCTAssertEqual(audio.fileFormat.sampleRate, 16000)
        XCTAssertEqual(audio.fileFormat.channelCount, 1)
        XCTAssertEqual(imported.duration, 1, accuracy: 0.01)
        XCTAssertEqual(Double(audio.length), 16000, accuracy: 2)
        let samples = ParakeetEngine.floats(fromPCM16: imported.pcm)
        XCTAssertEqual(samples.max() ?? 0, 0.1, accuracy: 0.005)
        XCTAssertEqual(samples.min() ?? 0, -0.1, accuracy: 0.005)
        XCTAssertEqual(try Data(contentsOf: source), before)
    }
}
