import Foundation

/// 歌词显示偏好存储键（设置页、播放页与歌词渲染层共享）。
enum LyricsDisplayKeys {
    static let showTranslation = "tonic.lyrics.showTranslation"
    static let showRoman = "tonic.lyrics.showRoman"
    static let translationLanguage = "tonic.lyrics.translationLanguage"
    static let romanMode = "tonic.lyrics.romanMode"
    static let lyricStyle = "tonic.lyrics.visualStyle"
    static let coverStyle = "tonic.player.coverStyle"
}

/// 播放页封面样式：经典方块 / 网易云黑胶 / 主题色唱机黑胶。
enum PlayerCoverStyle: String, CaseIterable, Identifiable {
    case square
    case vinylNetease
    case vinylTurntable

    var id: String { rawValue }

    var title: String {
        switch self {
        case .square: return "方块"
        case .vinylNetease: return "网易云黑胶"
        case .vinylTurntable: return "唱机黑胶"
        }
    }

    var symbol: String {
        switch self {
        case .square: return "square.fill"
        case .vinylNetease: return "opticaldisc.fill"
        case .vinylTurntable: return "record.circle.fill"
        }
    }
}

/// 歌词视觉样式（12 套独立动态渲染风格）。
enum LyricVisualStyle: String, CaseIterable, Identifiable {
    case classic
    case dynamic
    case depth3D
    case typewriter
    case stardust
    case quicksand
    case glitch
    case lightpaint
    case flipboard
    case realtimePV
    case wheel
    case hologram

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic: return "普通"
        case .dynamic: return "动感"
        case .depth3D: return "立体"
        case .typewriter: return "打字机"
        case .stardust: return "星尘"
        case .quicksand: return "流沙"
        case .glitch: return "故障"
        case .lightpaint: return "光绘"
        case .flipboard: return "翻牌"
        case .realtimePV: return "实时PV"
        case .wheel: return "转轮"
        case .hologram: return "全息"
        }
    }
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
