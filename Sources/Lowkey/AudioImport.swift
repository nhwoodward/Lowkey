import AVFoundation

struct ImportedAudio {
    let pcm: Data
    let duration: TimeInterval

    // Match live dictation without leaving a converted recording on disk.
    static func prepare(_ source: URL) throws -> ImportedAudio {
        let file = try AVAudioFile(forReading: source)
        let format = file.processingFormat
        guard format.sampleRate > 0, file.length > 0 else { throw AudioImportError.empty }
        let duration = Double(file.length) / format.sampleRate
        guard duration <= 120, format.channelCount <= 8,
              Double(file.length) * Double(format.channelCount) <= 32_000_000 else { throw TranscriberError.tooLarge }
        guard let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)),
              let outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: outputFormat),
              let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(ceil(duration * 16_000)) + 1024)
        else { throw AudioImportError.unsupported }
        try file.read(into: input)
        var provided = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, flag in
            if provided { flag.pointee = .endOfStream; return nil }
            provided = true
            flag.pointee = .haveData
            return input
        }
        if let error { throw error }
        guard status != .error, output.frameLength > 0 else { throw AudioImportError.empty }
        guard let samples = output.int16ChannelData?[0] else { throw AudioImportError.unsupported }
        let pcm = Data(bytes: samples, count: Int(output.frameLength) * MemoryLayout<Int16>.size)
        return ImportedAudio(pcm: pcm, duration: duration)
    }
}

enum AudioImportError: LocalizedError {
    case empty, unsupported
    var errorDescription: String? {
        switch self {
        case .empty: return "The audio file contains no recording."
        case .unsupported: return "This audio format could not be read. Try a WAV, M4A, or MP3 file."
        }
    }
}
