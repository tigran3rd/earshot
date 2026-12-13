import AppKit

enum AnkiError: LocalizedError {
    case notInstalled, noConnect, failed(String)
    var errorDescription: String? {
        switch self {
        case .notInstalled: "Anki isn't installed."
        case .noConnect: "Anki didn't answer. Check that the AnkiConnect add-on (2055492159) is installed and Anki is open."
        case .failed(let m): "Anki: \(m)"
        }
    }
}

/// Talks to Anki through the AnkiConnect add-on on 127.0.0.1:8765. Notes are only ever added
/// or updated in place, never deleted, so review history is safe.
enum Anki {
    static let url = URL(string: "http://127.0.0.1:8765")!

    @discardableResult
    static func call(_ action: String, _ params: [String: Any] = [:]) async throws -> Any {
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: ["action": action, "version": 6, "params": params])
        let data: Data
        do { (data, _) = try await URLSession.shared.data(for: request) } catch { throw AnkiError.noConnect }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AnkiError.failed("unexpected answer to \(action)")
        }
        if let error = root["error"] as? String { throw AnkiError.failed("\(action): \(error)") }
        return root["result"] ?? NSNull()
    }

    static func isReachable() async -> Bool {
        (try? await call("version")) != nil
    }

    /// Opens Anki in the background if it isn't running, and waits for AnkiConnect.
    static func ensureRunning() async throws {
        if await isReachable() { return }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "net.ankiweb.anki") else {
            throw AnkiError.notInstalled
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: config)
        for _ in 0..<90 {
            try await Task.sleep(for: .seconds(1))
            if await isReachable() { return }
        }
        throw AnkiError.noConnect
    }

    // MARK: Note types

    struct NoteType {
        let name: String
        let fields: [String]   // word, reading, meaning, example, exampleEnglish, audio, source, breakdown
        var word: String { fields[0] }
    }

    static let mandarinFields = ["Hanzi", "Pinyin", "Meaning", "Example", "ExampleEnglish", "Audio", "Source", "Breakdown"]
    static let genericFields = ["Word", "Reading", "Meaning", "Example", "ExampleEnglish", "Audio", "Source", "Breakdown"]

    /// Uses an existing note type that has all the fields (for Mandarin that's the 三体 one),
    /// otherwise creates "Phono Mandarin" or "Phono Vocabulary".
    static func noteType(for language: StudyLanguage) async throws -> NoteType {
        let fields = language == .mandarin ? mandarinFields : genericFields
        let preferred = language == .mandarin ? "Phono Mandarin" : "Phono Vocabulary"
        let names = (try await call("modelNames") as? [String]) ?? []
        for name in [preferred] + names.filter({ $0 != preferred }) where names.contains(name) {
            let have = (try await call("modelFieldNames", ["modelName": name]) as? [String]) ?? []
            if Set(fields).isSubset(of: have) { return NoteType(name: name, fields: fields) }
        }
        let wordClass = language == .mandarin ? "hanzi" : "word"
        let back = "<div class=\"\(wordClass)\">{{\(fields[0])}}</div><hr id=\"answer\"><div class=\"pinyin\">{{\(fields[1])}}</div>"
            + "<div class=\"meaning\">{{Meaning}}</div>{{#Breakdown}}<div class=\"breakdown\">{{Breakdown}}</div>{{/Breakdown}}"
            + "<div class=\"example\">{{Example}}</div><div class=\"translation\">{{ExampleEnglish}}</div>{{Audio}}"
            + "<div class=\"source\">{{Source}}</div>"
        try await call("createModel", [
            "modelName": preferred, "inOrderFields": fields, "css": css, "isCloze": false,
            "cardTemplates": [["Name": "Recognition", "Front": "<div class=\"\(wordClass)\">{{\(fields[0])}}</div>", "Back": back]],
        ])
        return NoteType(name: preferred, fields: fields)
    }

    static let css = """
    .card { font-family: -apple-system, "PingFang SC", sans-serif; text-align: center; font-size: 20px;
            color: #222; background: #fffdf8; }
    .hanzi { font-size: 56px; margin: 12px 0; }
    .word { font-size: 40px; margin: 12px 0; }
    .pinyin { font-size: 26px; color: #b5532a; }
    .meaning { margin: 6px 0 18px; }
    .example { font-size: 26px; line-height: 1.5; }
    .example b { color: #b5532a; }
    .translation { color: #888; font-size: 17px; margin-top: 4px; }
    .source { color: #aaa; font-size: 13px; margin-top: 18px; }
    .breakdown { font-size: 16px; color: #4a4a4a; background: #f3ece0; border-radius: 8px;
                 padding: 8px 12px; margin: 0 auto 16px; max-width: 30em; text-align: left; line-height: 1.55; }
    .nightMode .card, .card.nightMode { color: #eee; background: #1e1e1e; }
    .nightMode .breakdown, .card.nightMode .breakdown { color: #ddd; background: #2c2a26; }
    """

    // MARK: Decks

    /// A deck name inside an Anki search, with its wildcards escaped.
    static func deckQuery(_ deck: String) -> String {
        let escaped = deck.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "*", with: "\\*").replacingOccurrences(of: "_", with: "\\_")
        return "\"deck:\(escaped)\""
    }

    struct DeckContents {
        var words: [String] = []
        var tags: Set<String> = []
    }

    static func contents(of deck: String) async throws -> DeckContents {
        let ids = (try await call("findNotes", ["query": deckQuery(deck)]) as? [Int]) ?? []
        guard !ids.isEmpty else { return DeckContents() }
        let notes = (try await call("notesInfo", ["notes": ids]) as? [[String: Any]]) ?? []
        var result = DeckContents()
        for note in notes {
            let fields = note["fields"] as? [String: [String: Any]] ?? [:]
            let first = fields.min { ($0.value["order"] as? Int ?? 0) < ($1.value["order"] as? Int ?? 0) }?.value["value"] as? String
            if let word = (fields["Hanzi"] ?? fields["Word"])?["value"] as? String ?? first {
                result.words.append(word.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            (note["tags"] as? [String] ?? []).forEach { result.tags.insert($0) }
        }
        return result
    }

    struct NewNote {
        var fields: [String: String]
        var tags: [String]
        var audioFile: URL
        var mediaName: String
    }

    /// Stores the clips and adds the notes. Returns how many were added; duplicates are skipped.
    static func add(_ notes: [NewNote], deck: String, type: NoteType) async throws -> Int {
        try await call("createDeck", ["deck": deck])
        let payload: [[String: Any]] = notes.map { n in
            ["deckName": deck, "modelName": type.name, "fields": n.fields, "tags": n.tags,
             "options": ["allowDuplicate": false, "duplicateScope": "deck"]]
        }
        let checks = (try await call("canAddNotesWithErrorDetail", ["notes": payload]) as? [[String: Any]]) ?? []
        var toAdd: [[String: Any]] = []
        for (i, note) in notes.enumerated() where i < checks.count && checks[i]["canAdd"] as? Bool == true {
            try await call("storeMediaFile", ["filename": note.mediaName, "path": note.audioFile.path])
            toAdd.append(payload[i])
        }
        guard !toAdd.isEmpty else { return 0 }
        let ids = (try await call("addNotes", ["notes": toAdd]) as? [Any]) ?? []
        return ids.filter { !($0 is NSNull) }.count
    }

    static func browse(deck: String, tag: String?) async {
        var query = deckQuery(deck)
        if let tag { query += " tag:\(tag)" }
        _ = try? await call("guiBrowse", ["query": query])
        if let anki = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "net.ankiweb.anki" }) {
            anki.activate()
        }
    }
}
