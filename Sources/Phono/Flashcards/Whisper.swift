import Foundation

/// One line of the transcript, timed against the ORIGINAL recording.
struct Segment: Codable {
    var start: Double
    var end: Double
    var text: String
}

enum WhisperError: LocalizedError {
    case noTool, noModel, failed(String)
    var errorDescription: String? {
        switch self {
        case .noTool: "whisper-cli isn't installed. Install it with: brew install whisper-cpp"
        case .noModel: "No Whisper model found in ~/Library/Application Support/Phono/Models."
        case .failed(let m): "Whisper failed: \(m)"
        }
    }
}

/// Transcribes with whisper.cpp (Homebrew's whisper-cli) and the large-v3 model, which handles
/// Mandarin, Russian, Armenian and English. Apple's recognizer has no Russian or Armenian.
enum Whisper {
    static var modelsFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Phono/Models", isDirectory: true)
    }

    /// The biggest ggml model in the Models folder (large-v3 if it's there).
    static var model: URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: modelsFolder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("ggml-") && $0.pathExtension == "bin" }
            .max { size($0) < size($1) }
    }

    private static func size(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    /// Returns the cleaned-up segments and the language Whisper heard.
    static func transcribe(_ audio: PreparedAudio, language: StudyLanguage, outputBase: URL,
                           progress: @escaping @Sendable (Double) -> Void) async throws -> ([Segment], StudyLanguage) {
        guard let tool = Subprocess.find("whisper-cli") else { throw WhisperError.noTool }
        guard let model else { throw WhisperError.noModel }
        var args = ["-m", model.path, "-f", audio.wav.path, "-l", language == .auto ? "auto" : language.rawValue,
                    "-t", "4", "-mc", "0", "--suppress-nst", "-oj", "-of", outputBase.path, "-pp"]
        if let prompt = language.whisperPrompt { args += ["--prompt", prompt] }

        let result = try await Subprocess.run(tool, args, timeout: 4 * 3600) { line in
            // "whisper_print_progress_callback: progress =  42%"
            if let r = line.range(of: "progress ="),
               let pct = Double(line[r.upperBound...].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")) {
                progress(pct / 100)
            }
        }
        guard result.status == 0 else {
            throw WhisperError.failed(result.stderr.split(separator: "\n").suffix(3).joined(separator: " "))
        }
        let jsonURL = outputBase.appendingPathExtension("json")
        // Whisper sometimes splits a multi-byte character across tokens; decode leniently.
        let text = String(decoding: try Data(contentsOf: jsonURL), as: UTF8.self)
        guard let root = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let items = root["transcription"] as? [[String: Any]] else {
            throw WhisperError.failed("unexpected output")
        }
        let heard = ((root["result"] as? [String: Any])?["language"] as? String).map(StudyLanguage.init(whisperCode:))
        var segments: [Segment] = []
        for item in items {
            guard let offsets = item["offsets"] as? [String: Any],
                  let from = (offsets["from"] as? NSNumber)?.doubleValue,
                  let to = (offsets["to"] as? NSNumber)?.doubleValue,
                  let raw = item["text"] as? String else { continue }
            let line = raw.replacingOccurrences(of: "\u{FFFD}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            segments.append(Segment(start: audio.originalTime(from / 1000), end: audio.originalTime(to / 1000), text: line))
        }
        return (clean(segments), language == .auto ? (heard ?? .auto) : language)
    }

    /// Lines Whisper is known to invent over silence or music (video-site sign-offs, subtitle
    /// credits), and runs of the same line repeated.
    static let inventedPhrases = [
        "请不吝点赞", "订阅 转发", "打赏支持", "明镜与点点", "独播剧场", "YoYo Television", "中文字幕", "字幕由", "字幕组",
        "感谢观看", "Amara.org", "Subtitles by", "Редактор субтитров", "Корректор", "Продолжение следует",
        "Субтитры", "Thank you for watching", "Thanks for watching",
    ]

    static func clean(_ segments: [Segment]) -> [Segment] {
        var out: [Segment] = []
        var repeats = 0
        for s in segments {
            if inventedPhrases.contains(where: { s.text.localizedCaseInsensitiveContains($0) }) { continue }
            if let last = out.last, last.text == s.text {
                repeats += 1
                if repeats >= 2 { continue }
            } else {
                repeats = 0
            }
            out.append(s)
        }
        return out
    }

    static func srt(_ segments: [Segment]) -> String {
        func stamp(_ t: Double) -> String {
            let ms = Int((t * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
        }
        return segments.enumerated().map { i, s in
            "\(i + 1)\n\(stamp(s.start)) --> \(stamp(s.end))\n\(s.text)\n"
        }.joined(separator: "\n")
    }
}
