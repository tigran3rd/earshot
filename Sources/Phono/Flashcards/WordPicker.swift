import Foundation

/// A flashcard as Claude proposes it.
struct ProposedCard: Codable {
    var word: String
    var reading: String
    var meaning: String
    var first_line: Int
    var last_line: Int
    var example: String
    var example_english: String
    var breakdown: String
}

enum WordPickerError: LocalizedError {
    case noTool, notSignedIn(String), failed(String)
    var errorDescription: String? {
        switch self {
        case .noTool: "The claude command-line tool isn't installed."
        case .notSignedIn(let m): "Claude isn't signed in. In Terminal run: claude setup-token, then paste the token in the Flashcards window. (\(m))"
        case .failed(let m): "Choosing words failed: \(m)"
        }
    }
}

/// Chooses the words worth learning and writes each card, using the claude command-line tool
/// (your Claude subscription, no API key). Nothing else on the Mac is given to it: no tools,
/// no MCP servers, no settings; just the transcript.
enum WordPicker {
    static func pick(lines: [Segment], language: StudyLanguage, show: String, known: [String], count: Int,
                     directory: URL) async throws -> [ProposedCard] {
        guard let tool = Subprocess.find("claude") else { throw WordPickerError.noTool }
        let prompt = makePrompt(lines: lines, language: language, show: show, known: known, count: count)
        try? prompt.write(to: directory.appendingPathComponent("prompt.txt"), atomically: true, encoding: .utf8)

        var env: [String: String] = [:]
        if let token = ClaudeToken.load() { env["CLAUDE_CODE_OAUTH_TOKEN"] = token }
        let result = try await Subprocess.run(tool, [
            "-p", "--output-format", "json", "--json-schema", schema,
            "--tools", "", "--strict-mcp-config", "--no-session-persistence", "--setting-sources", "",
        ], environment: env, directory: directory, input: Data(prompt.utf8), timeout: 20 * 60)
        try? result.stdout.write(to: directory.appendingPathComponent("claude-output.json"))

        if result.timedOut { throw WordPickerError.failed("Claude didn't answer within 20 minutes") }
        guard let root = try? JSONSerialization.jsonObject(with: result.stdout) as? [String: Any] else {
            throw WordPickerError.failed(String(result.stderr.suffix(300)))
        }
        let message = root["result"] as? String ?? ""
        if root["is_error"] as? Bool == true {
            let lower = message.lowercased()
            if lower.contains("auth") || lower.contains("log in") || lower.contains("login") || lower.contains("sign in") {
                throw WordPickerError.notSignedIn(String(message.prefix(160)))
            }
            throw WordPickerError.failed(String(message.prefix(300)))
        }
        var payload: Any? = root["structured_output"]
        if payload == nil, let start = message.firstIndex(of: "{"), let end = message.lastIndex(of: "}") {
            payload = try? JSONSerialization.jsonObject(with: Data(message[start...end].utf8))
        }
        guard let payload, let data = try? JSONSerialization.data(withJSONObject: payload),
              let decoded = try? JSONDecoder().decode(Cards.self, from: data) else {
            throw WordPickerError.failed("Claude's answer wasn't a list of cards")
        }
        return decoded.cards
    }

    private struct Cards: Codable { var cards: [ProposedCard] }

    static let schema = """
    {"type":"object","properties":{"cards":{"type":"array","items":{"type":"object","properties":{\
    "word":{"type":"string"},"reading":{"type":"string"},"meaning":{"type":"string"},\
    "first_line":{"type":"integer"},"last_line":{"type":"integer"},"example":{"type":"string"},\
    "example_english":{"type":"string"},"breakdown":{"type":"string"}},\
    "required":["word","reading","meaning","first_line","last_line","example","example_english","breakdown"]}}},\
    "required":["cards"]}
    """

    static func makePrompt(lines: [Segment], language: StudyLanguage, show: String, known: [String], count: Int) -> String {
        let transcript = lines.enumerated().map { i, s in
            "[\(i)] \(Int(s.start) / 60):\(String(format: "%02d", Int(s.start) % 60)) \(s.text)"
        }.joined(separator: "\n")
        let knownList = known.isEmpty ? "(none yet)" : known.joined(separator: "、")
        return """
        You are making Anki flashcards for someone learning \(language.englishName) by watching "\(show)".
        Below is a machine transcript of one recording, one numbered line per segment, with the time it starts.
        It comes from speech recognition, so it has mistakes, and it may include ads, trailers, menus,
        subtitle credits, or lines the recognizer invented over music or silence. Ignore all of those.

        Choose the \(count) words most worth learning from it.
        \(rules(for: language))
        - Never choose a word that's already in the deck: \(knownList)
        - Choose each word only once, and only words actually spoken in the transcript.

        For each word give:
        - word: \(language == .mandarin ? "the word in simplified characters" : "the dictionary form")
        - reading: \(readingRule(for: language))
        - meaning: a short English gloss for the sense used here, like a dictionary headword (under 60 characters)
        - first_line, last_line: the numbers of the transcript lines that make the example (usually one line,
          at most three in a row, under about 12 seconds of speech). The audio clip is cut from these lines,
          so the example must be what is said in them.
        - example: the text of those lines, with obvious recognition mistakes fixed and punctuation added,
          and the word wrapped in <b></b>. Keep it short; it must still match the audio.
        - example_english: a natural English translation of the example
        - breakdown: see below

        \(breakdownRules(for: language))

        Transcript:
        \(transcript)
        """
    }

    private static func rules(for language: StudyLanguage) -> String {
        switch language {
        case .mandarin:
            "- Aim at an intermediate learner (around HSK 4–6): words useful beyond this show, spoken clearly in a\n  short sentence. Skip names, HSK 1–3 basics, and fragments."
        case .english:
            "- Aim at an advanced learner: less common words, idioms and phrasal verbs that are useful in everyday\n  life. Skip names and basic words."
        default:
            "- Aim at an intermediate learner: words useful beyond this show, spoken clearly in a short sentence.\n  Skip names, the most basic words, and fragments."
        }
    }

    private static func readingRule(for language: StudyLanguage) -> String {
        switch language {
        case .mandarin: "pinyin with tone marks, using the reading the word has here (e.g. 物理学 → wùlǐxué)"
        case .russian: "the word with its stress mark (e.g. сло́во)"
        case .armenian: "a Latin transliteration (e.g. բարև → barev)"
        case .english, .auto: "IPA"
        }
    }

    private static func breakdownRules(for language: StudyLanguage) -> String {
        if language == .mandarin {
            return """
            Breakdown (one short block, under about 200 characters, shown on the back below the meaning):
            - Multi-character words: each character with its pinyin and the meaning it has IN THIS WORD (not its most
              common meaning), then a line starting with → showing how they add up.
            - Single characters: show its components (radical + sound part) only when that helps, otherwise 1–2 common
              HSK 1–4 words that contain it.
            - Words whose parts don't explain the meaning (sound-borrowed words, names, idioms whose literal meaning
              misleads): label it ("sound-borrowed", "idiom: literally …") and add one short memorable mnemonic.
            - Characters with more than one reading: use the reading in this word.
            - Plain text; separate the two lines with <br>; put meanings in “curly quotes”; no filler.
            Examples:
            物 wù “thing” + 理 lǐ “principle” + 学 xué “study of”<br>→ the study of how things work = physics
            就 jiù “regarding” + 我 wǒ “I” + 所 suǒ “that which” + 知 zhī “know”<br>→ regarding what I know = as far as I know
            idiom: literally “no one can name its subtlety”: 莫 mò “no one” + 名 míng “to name” + 其 qí “its” + 妙 miào “mystery”<br>→ nobody can explain it = baffling
            """
        }
        return """
        Breakdown (one short block, under about 200 characters, shown on the back below the meaning):
        - Split the word into its parts (prefix, root, suffix, or the words in a compound), each with the meaning it
          has IN THIS WORD, then a line starting with → showing how they add up.
        - Words whose parts don't explain the meaning (borrowed words, names, idioms whose literal meaning misleads):
          label it ("borrowed from French …", "idiom: literally …") and add one short memorable mnemonic.
        - Plain text; separate the two lines with <br>; put meanings in “curly quotes”; no filler.
        Example: при- “toward” + ход “going” + -ить (verb)<br>→ to go toward = to come, arrive
        """
    }
}
