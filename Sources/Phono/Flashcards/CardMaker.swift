import AppKit
import Observation

/// Turns recordings into Anki flashcards, one recording at a time, in the background:
/// cut the silence → transcribe with Whisper → choose words with Claude → cut a clip for
/// each example → add the notes to Anki through AnkiConnect.
@MainActor @Observable
final class CardMaker {
    static let shared = CardMaker()

    enum Status: String, Codable { case queued, working, done, failed }

    struct Record: Codable {
        var language: StudyLanguage
        var status: Status
        var message: String = ""
        var cards: Int = 0
        var deck: String?
        var tag: String?
        var finished: Date?
    }

    /// Keyed by the recording's file name.
    private(set) var records: [String: Record] = [:]
    /// What the running job is doing right now, e.g. "Transcribing".
    private(set) var stage = ""
    private(set) var progress: Double?
    private(set) var current: String?

    var autoAfterRecording: Bool {
        didSet { UserDefaults.standard.set(autoAfterRecording, forKey: "cardsAfterRecording") }
    }
    var cardsPerRecording: Int {
        didSet { UserDefaults.standard.set(cardsPerRecording, forKey: "cardsPerRecording") }
    }

    private var queue: [URL] = []
    private var running = false

    static var supportFolder: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Phono", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private static var recordsFile: URL { supportFolder.appendingPathComponent("flashcards.json") }

    private init() {
        let defaults = UserDefaults.standard
        autoAfterRecording = defaults.object(forKey: "cardsAfterRecording") as? Bool ?? true
        cardsPerRecording = defaults.object(forKey: "cardsPerRecording") as? Int ?? 20
        if let data = try? Data(contentsOf: Self.recordsFile),
           let saved = try? JSONDecoder().decode([String: Record].self, from: data) {
            records = saved
        }
        // Jobs that were waiting or running when Phono quit.
        for (name, r) in records where r.status == .queued || r.status == .working {
            records[name]?.status = .failed
            records[name]?.message = "Stopped when Phono quit. Try again."
        }
    }

    /// Languages chosen by hand in the Flashcards window, by file name.
    private var chosenLanguages: [String: String] =
        UserDefaults.standard.dictionary(forKey: "cardLanguages") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(chosenLanguages, forKey: "cardLanguages") }
    }

    func language(for url: URL) -> StudyLanguage {
        let name = url.lastPathComponent
        if let chosen = chosenLanguages[name].flatMap(StudyLanguage.init(rawValue:)) { return chosen }
        return records[name]?.language ?? StudyLanguage.guess(from: url.deletingPathExtension().lastPathComponent)
    }

    func setLanguage(_ language: StudyLanguage, for url: URL) {
        chosenLanguages[url.lastPathComponent] = language.rawValue
    }

    func isBusy(_ url: URL) -> Bool {
        let s = records[url.lastPathComponent]?.status
        return s == .queued || s == .working
    }

    func enqueue(_ url: URL, language: StudyLanguage? = nil) {
        let name = url.lastPathComponent
        guard !isBusy(url) else { return }
        records[name] = Record(language: language ?? self.language(for: url), status: .queued, message: "Waiting")
        queue.append(url)
        save()
        if !running { Task { await runQueue() } }
    }

    private func runQueue() async {
        running = true
        while !queue.isEmpty {
            let url = queue.removeFirst()
            let name = url.lastPathComponent
            guard let record = records[name] else { continue }
            current = name
            records[name]?.status = .working
            do {
                let result = try await make(url, language: record.language)
                records[name]?.status = .done
                records[name]?.cards = result.added
                records[name]?.deck = result.deck
                records[name]?.tag = result.tag
                records[name]?.message = result.added == 0
                    ? "No new cards: every word it chose is already in \(result.deck)"
                    : "\(result.added) cards added to \(result.deck)"
            } catch {
                records[name]?.status = .failed
                records[name]?.message = error.localizedDescription
            }
            records[name]?.finished = Date()
            current = nil
            stage = ""
            progress = nil
            save()
        }
        running = false
    }

    private func save() {
        if let data = try? JSONEncoder().encode(records) { try? data.write(to: Self.recordsFile, options: .atomic) }
    }

    private func setStage(_ s: String, _ p: Double? = nil) {
        stage = s
        progress = p
    }

    // MARK: The pipeline

    struct JobError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private func make(_ url: URL, language: StudyLanguage) async throws -> (added: Int, deck: String, tag: String?) {
        let base = url.deletingPathExtension().lastPathComponent
        let dir = Self.supportFolder.appendingPathComponent("Jobs/\(base)", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        setStage("Removing silence")
        let audio = try await Task.detached(priority: .utility) { try AudioPrep.prepare(url, in: dir) }.value

        setStage("Transcribing", 0)
        let (lines, heard) = try await Whisper.transcribe(audio, language: language,
                                                          outputBase: dir.appendingPathComponent("whisper")) { p in
            Task { @MainActor in CardMaker.shared.progress = p }
        }
        let transcripts = url.deletingLastPathComponent().appendingPathComponent("Transcripts", isDirectory: true)
        try? FileManager.default.createDirectory(at: transcripts, withIntermediateDirectories: true)
        try? Whisper.srt(lines).write(to: transcripts.appendingPathComponent("\(base).srt"), atomically: true, encoding: .utf8)
        guard heard != .auto else {
            throw JobError("Couldn't tell which language this is. Choose it in the Flashcards window and try again.")
        }
        guard lines.count >= 3 else { throw JobError("Whisper heard almost no speech in this recording.") }

        setStage("Opening Anki")
        try await Anki.ensureRunning()
        let name = EpisodeName(base)
        let deck = "\(name.show) Vocabulary"
        let type = try await Anki.noteType(for: heard)
        let existing = try await Anki.contents(of: deck)
        let episode = name.episode(seasonFrom: existing.tags)

        setStage("Choosing words with Claude")
        let proposed = try await WordPicker.pick(lines: lines, language: heard, show: name.show, known: existing.words,
                                                 count: cardsPerRecording, directory: dir)
        if let data = try? JSONEncoder().encode(proposed) { try? data.write(to: dir.appendingPathComponent("cards.json")) }

        setStage("Cutting clips")
        let length = AudioPrep.duration(of: url)
        let known = Set(existing.words)
        var seen = Set<String>()
        var notes: [Anki.NewNote] = []
        let stamp = String(format: "%06x", UInt32(truncatingIfNeeded: (base + "\(Date().timeIntervalSince1970)").hashValue) & 0xFFFFFF)
        let slug = (episode ?? "rec").lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        for card in proposed {
            let word = card.word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty, !known.contains(word), !seen.contains(word),
                  card.first_line >= 0, card.last_line >= card.first_line, card.last_line < lines.count,
                  card.last_line - card.first_line <= 3 else { continue }
            let start = max(0, lines[card.first_line].start - 0.15)
            let end = min(length, lines[card.last_line].end + 0.3)
            guard end > start, end - start <= 25 else { continue }
            seen.insert(word)
            let index = notes.count + 1
            let media = "phono-\(slug)-\(stamp)-\(String(format: "%02d", index)).m4a"
            let clip = dir.appendingPathComponent(media)
            try await AudioPrep.exportClip(from: url, start: start, end: end, to: clip)
            let at = Int(lines[card.first_line].start)
            let source = "\(episode.map { "\(name.show) \($0)" } ?? base) · \(at / 60):\(String(format: "%02d", at % 60))"
            let values = [word, card.reading, card.meaning, card.example, card.example_english,
                          "[sound:\(media)]", source, card.breakdown]
            notes.append(Anki.NewNote(fields: Dictionary(uniqueKeysWithValues: zip(type.fields, values)),
                                      tags: [episode, name.tag, "Phono"].compactMap { $0 },
                                      audioFile: clip, mediaName: media))
        }
        guard !notes.isEmpty else { throw JobError("Claude's cards didn't match the transcript, so none were made.") }

        setStage("Adding to Anki")
        let added = try await Anki.add(notes, deck: deck, type: type)
        return (added, deck, episode)
    }
}

/// "三体 S1E9" → show 三体, episode S1E9. "三体E10 P1 + more" → show 三体, episode E10.
struct EpisodeName {
    let show: String
    private let season: Int?
    private let number: Int?

    init(_ base: String) {
        var cleaned = base.replacingOccurrences(of: "::", with: " ")
        if let paren = cleaned.range(of: #"\s*\(.*\)\s*$"#, options: .regularExpression) { cleaned.removeSubrange(paren) }
        let patterns = [#"(?i)S(\d{1,2})\s*E(\d{1,3})"#, #"(?i)(?<![A-Za-z])E(?:P)?(\d{1,3})(?!\d)"#, #"第(\d{1,3})集"#]
        for (i, pattern) in patterns.enumerated() {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let m = regex.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)),
                  let whole = Range(m.range, in: cleaned) else { continue }
            func group(_ n: Int) -> Int? { Range(m.range(at: n), in: cleaned).flatMap { Int(cleaned[$0]) } }
            season = i == 0 ? group(1) : nil
            number = i == 0 ? group(2) : group(1)
            let before = cleaned[..<whole.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            show = before.isEmpty ? cleaned.trimmingCharacters(in: .whitespaces) : before
            return
        }
        season = nil
        number = nil
        show = cleaned.replacingOccurrences(of: #"\s+\d+$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// "S1E10". When the name has no season, the latest season already tagged in the deck is used.
    func episode(seasonFrom tags: Set<String>) -> String? {
        guard let number else { return nil }
        let s = season ?? tags.compactMap { tag -> Int? in
            guard let m = tag.range(of: #"^S(\d+)E\d+$"#, options: .regularExpression) else { return nil }
            return Int(tag[m].dropFirst().prefix { $0.isNumber })
        }.max()
        return s.map { "S\($0)E\(number)" } ?? "E\(number)"
    }

    var tag: String { show.replacingOccurrences(of: " ", with: "_") }
}
