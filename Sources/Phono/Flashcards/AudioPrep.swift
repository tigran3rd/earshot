import AVFoundation

/// The recording as Whisper hears it: 16 kHz mono, with long silences cut out. Recordings often
/// run on for many minutes after the show stopped, and Whisper invents text over silence.
struct PreparedAudio {
    let wav: URL
    /// The parts of the original recording that were kept, in original seconds, in order.
    let kept: [ClosedRange<Double>]

    /// Maps a time in the trimmed audio back to the original recording.
    func originalTime(_ t: Double) -> Double {
        var start = 0.0
        for r in kept {
            let len = r.upperBound - r.lowerBound
            if t <= start + len { return r.lowerBound + max(0, t - start) }
            start += len
        }
        return kept.last?.upperBound ?? t
    }

    var keptSeconds: Double { kept.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
}

enum AudioPrepError: LocalizedError {
    case empty, silent, convert(String)
    var errorDescription: String? {
        switch self {
        case .empty: "The recording has no audio in it."
        case .silent: "The recording is silent from start to end."
        case .convert(let m): "Couldn't read the audio: \(m)"
        }
    }
}

enum AudioPrep {
    static let rate = 16_000.0
    static let window = 1_600            // 0.1 s at 16 kHz
    static let silenceLevel: Float = 0.001 // about -60 dBFS
    static let minSilence = 30           // windows: cut silences of 3 s or more
    static let margin = 5                // windows of silence kept on each side of a cut

    static func prepare(_ source: URL, in dir: URL) throws -> PreparedAudio {
        let full = dir.appendingPathComponent("full-16k.wav")
        let trimmed = dir.appendingPathComponent("trimmed-16k.wav")
        defer { try? FileManager.default.removeItem(at: full) }

        let levels = try convert(source, to: full)
        let kept = keepRanges(levels)
        guard !kept.isEmpty else { throw AudioPrepError.silent }
        try copy(ranges: kept, from: full, to: trimmed)
        return PreparedAudio(wav: trimmed, kept: kept.map {
            Double($0.lowerBound * window) / rate ... Double($0.upperBound * window) / rate
        })
    }

    private static var monoFormat: AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
    }

    private static func wavWriter(_ url: URL) throws -> AVAudioFile {
        try? FileManager.default.removeItem(at: url)
        return try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    /// Converts the whole file to 16 kHz mono and returns the RMS level of every 0.1 s.
    private static func convert(_ source: URL, to url: URL) throws -> [Float] {
        let input = try AVAudioFile(forReading: source)
        guard input.length > 0 else { throw AudioPrepError.empty }
        let inFormat = input.processingFormat
        guard let converter = AVAudioConverter(from: inFormat, to: monoFormat) else {
            throw AudioPrepError.convert("unsupported format \(inFormat)")
        }
        converter.downmix = true
        let output = try wavWriter(url)
        let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: 32_768)!
        let outBuf = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: 32_768)!

        var levels: [Float] = []
        var sum: Float = 0
        var count = 0
        var finished = false
        while true {
            outBuf.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: outBuf, error: &error) { _, outStatus in
                if finished { outStatus.pointee = .endOfStream; return nil }
                do { try input.read(into: inBuf) } catch { finished = true }
                if finished || inBuf.frameLength == 0 {
                    finished = true
                    outStatus.pointee = .endOfStream
                    return nil
                }
                outStatus.pointee = .haveData
                return inBuf
            }
            if status == .error { throw AudioPrepError.convert(error?.localizedDescription ?? "conversion failed") }
            let n = Int(outBuf.frameLength)
            if n > 0 {
                try output.write(from: outBuf)
                let samples = outBuf.floatChannelData![0]
                for i in 0..<n {
                    sum += samples[i] * samples[i]
                    count += 1
                    if count == window {
                        levels.append((sum / Float(window)).squareRoot())
                        sum = 0
                        count = 0
                    }
                }
            }
            if status == .endOfStream || (status == .inputRanDry && finished) { break }
        }
        if count > 0 { levels.append((sum / Float(count)).squareRoot()) }
        return levels
    }

    /// Window ranges to keep: everything except the inside of silences of 3 s or more.
    static func keepRanges(_ levels: [Float]) -> [Range<Int>] {
        let n = levels.count
        var cuts: [Range<Int>] = []
        var i = 0
        while i < n {
            guard levels[i] < silenceLevel else { i += 1; continue }
            var j = i
            while j < n && levels[j] < silenceLevel { j += 1 }
            if j - i >= minSilence {
                let lo = i == 0 ? 0 : i + margin
                let hi = j == n ? n : j - margin
                if lo < hi { cuts.append(lo..<hi) }
            }
            i = j
        }
        var kept: [Range<Int>] = []
        var pos = 0
        for c in cuts {
            if c.lowerBound > pos { kept.append(pos..<c.lowerBound) }
            pos = c.upperBound
        }
        if pos < n { kept.append(pos..<n) }
        // A file that is nothing but short noises between long silences has nothing to transcribe.
        return kept.contains { $0.count > minSilence / 3 } ? kept : []
    }

    private static func copy(ranges: [Range<Int>], from source: URL, to url: URL) throws {
        let input = try AVAudioFile(forReading: source)
        let output = try wavWriter(url)
        let buf = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 32_768)!
        for r in ranges {
            let start = AVAudioFramePosition(r.lowerBound * window)
            var remaining = min(AVAudioFramePosition(r.upperBound * window), input.length) - start
            guard remaining > 0 else { continue }
            input.framePosition = start
            while remaining > 0 {
                try input.read(into: buf, frameCount: AVAudioFrameCount(min(remaining, 32_768)))
                if buf.frameLength == 0 { break }
                try output.write(from: buf)
                remaining -= AVAudioFramePosition(buf.frameLength)
            }
        }
    }

    /// Cuts start...end (original seconds) out of the recording as an AAC .m4a clip.
    static func exportClip(from source: URL, start: Double, end: Double, to url: URL) async throws {
        try? FileManager.default.removeItem(at: url)
        let asset = AVURLAsset(url: source)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw AudioPrepError.convert("can't export clips from this file")
        }
        session.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 1000),
                                        end: CMTime(seconds: end, preferredTimescale: 1000))
        try await session.export(to: url, as: .m4a)
    }

    static func duration(of url: URL) -> Double {
        guard let f = try? AVAudioFile(forReading: url) else { return 0 }
        return Double(f.length) / f.processingFormat.sampleRate
    }
}
