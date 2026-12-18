import SwiftUI
import TonicCore

/// 三个一级页面：推荐 / 列表 / 我的。
/// 搜索不再占一个 tab，入口收在推荐页右上角。
/// `id` 直接返回自身，`List(selection:)` 才能用 `AppSection` 做选择类型。
public enum AppSection: String, CaseIterable, Identifiable, Hashable {
    case discover
    case library
    case profile
    case search

    /// 侧栏（macOS / iPad）展示的一级入口；搜索在 iOS 26+ 底部以独立 Liquid Glass 胶囊呈现。
    public static var sidebarCases: [AppSection] {
        [.discover, .library, .profile]
    }

    public var id: AppSection { self }

    public var title: String {
        switch self {
        case .discover: return "推荐"
        case .library: return "列表"
        case .profile: return "我的"
        case .search: return "搜索"
        }
    }

    public var symbol: String {
        switch self {
        case .discover: return "sparkles"
        case .library: return "music.note.list"
        case .profile: return "person.crop.circle"
        case .search: return "magnifyingglass"
        }
    }
}

extension LibraryKind {
    public var title: String {
        switch self {
        case .like: return "我喜欢"
        case .favorite: return "收藏"
        case .history: return "历史播放"
        }
    }

    public var symbol: String {
        switch self {
        case .like: return "heart.fill"
        case .favorite: return "star.fill"
        case .history: return "clock.arrow.circlepath"
        }
    }
}

extension PlaybackMode {
    public var title: String {
        switch self {
        case .sequential: return "顺序播放"
        case .repeatAll: return "列表循环"
        case .repeatOne: return "单曲循环"
        case .shuffle: return "随机播放"
        }
    }

    public var symbol: String {
        switch self {
        case .sequential: return "arrow.right"
        case .repeatAll: return "repeat"
        case .repeatOne: return "repeat.1"
        case .shuffle: return "shuffle"
        }
    }
}
