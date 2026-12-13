import Foundation

/// The language a recording is in. Picks the Whisper language, the card fields and how the
/// word breakdowns are written.
enum StudyLanguage: String, Codable, CaseIterable, Identifiable {
    case auto, mandarin = "zh", russian = "ru", armenian = "hy", english = "en"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: "Detect"
        case .mandarin: "中文"
        case .russian: "Русский"
        case .armenian: "Հայերեն"
        case .english: "English"
        }
    }

    var englishName: String {
        switch self {
        case .auto: "the recording's language"
        case .mandarin: "Mandarin Chinese"
        case .russian: "Russian"
        case .armenian: "Armenian"
        case .english: "English"
        }
    }

    init(whisperCode: String) {
        self = StudyLanguage(rawValue: whisperCode) ?? .auto
    }

    /// A guess from the recording's name: Chinese characters mean Mandarin, and so on.
    static func guess(from name: String) -> StudyLanguage {
        for scalar in name.unicodeScalars {
            switch scalar.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF: return .mandarin
            case 0x0400...0x04FF: return .russian
            case 0x0530...0x058F: return .armenian
            default: continue
            }
        }
        return .auto
    }

    /// Initial prompt that keeps Whisper in simplified characters with punctuation.
    var whisperPrompt: String? {
        switch self {
        case .mandarin: "以下是普通话的句子。"
        case .russian: "Вот предложения на русском языке."
        case .armenian: "Սրանք հայերեն նախադասություններ են։"
        default: nil
        }
    }
}
