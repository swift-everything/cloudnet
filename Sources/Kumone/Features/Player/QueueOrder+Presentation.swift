#if os(macOS)
import AppKit

extension QueueOrder {
    /// `wand.and.stars` for AutoMix: it reads as "smart shuffle" next to the
    /// plain `shuffle` arrows, and the accent tint the button applies to any
    /// non-listed state carries the rest.
    var symbolName: String {
        switch self {
        case .listed, .shuffled: return "shuffle"
        case .autoMix: return "wand.and.stars"
        }
    }

    var menuTitle: String {
        switch self {
        case .listed: return String(localized: "列表顺序")
        case .shuffled: return String(localized: "随机播放")
        case .autoMix: return String(localized: "AutoMix 顺序")
        }
    }
}

extension RepeatMode {
    var menuTitle: String {
        switch self {
        case .off: return String(localized: "不循环")
        case .all: return String(localized: "列表循环")
        case .one: return String(localized: "单曲循环")
        }
    }
}

/// The Dock and the three transports read the same choices at menu-open time.
@MainActor
enum PlaybackModeMenu {
    case order, repeatMode

    var title: String {
        switch self {
        case .order: return String(localized: "播放顺序")
        case .repeatMode: return String(localized: "循环模式")
        }
    }

    func configure(_ button: PressableControl, player: PlayerService) {
        button.setAccessibilityLabel(title)
        button.onPress = self == .order ? player.cycleQueueOrder : player.cycleRepeatMode
        button.contextMenuProvider = { self.makeMenu(for: player) }
    }

    func makeMenu(for player: PlayerService) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        func add(_ title: String, checked: Bool, action: @escaping () -> Void) {
            let item = ClosureMenuItem(title: title, action: action)
            item.state = checked ? .on : .off
            item.isEnabled = !player.isFMMode
            menu.addItem(item)
        }
        switch self {
        case .order:
            for order in QueueOrder.allCases where order != .autoMix || player.autoMixOrderAvailable {
                add(order.menuTitle, checked: order == player.queueOrder) { player.setQueueOrder(order) }
            }
        case .repeatMode:
            for mode in RepeatMode.allCases {
                add(mode.menuTitle, checked: mode == player.repeatMode) { player.setRepeatMode(mode) }
            }
        }
        return menu
    }
}

extension PressableControl {
    func showPlaybackMode(_ title: String) {
        toolTip = String(localized: "当前：\(title)")
        setAccessibilityValue(title)
    }
}
#endif
