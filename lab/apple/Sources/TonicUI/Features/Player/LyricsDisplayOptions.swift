import Foundation

/// 歌词显示偏好存储键（设置页、播放页与歌词渲染层共享）。
enum LyricsDisplayKeys {
    static let showTranslation = "tonic.lyrics.showTranslation"
    static let showRoman = "tonic.lyrics.showRoman"
    static let translationLanguage = "tonic.lyrics.translationLanguage"
    static let romanMode = "tonic.lyrics.romanMode"
}

/// 翻译目标语言：简体中文 / 繁体中文。
enum LyricTranslationLanguage: String, CaseIterable, Identifiable {
    case simplified
    case traditional

    var id: String { rawValue }

    var title: String {
        switch self {
        case .simplified: return "简体中文"
        case .traditional: return "繁体中文"
        }
    }
}

/// 「拼」辅助轨展示模式：逐字 Pinyin 注音 / 底部繁体中文行。
enum LyricRomanMode: String, CaseIterable, Identifiable {
    case pinyin
    case traditional

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pinyin: return "Pinyin"
        case .traditional: return "繁体中文"
        }
    }

    var badgeCharacter: String {
        switch self {
        case .pinyin: return "拼"
        case .traditional: return "繁"
        }
    }
}

/// 简繁转换工具（基于系统 ICU `Hans-Hant`，零网络开销、毫秒级本地转换）。
enum TonicScriptConverter {
    private static let hansToHant = StringTransform("Hans-Hant")

    static func toTraditional(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        return text.applyingTransform(hansToHant, reverse: false) ?? text
    }
}
