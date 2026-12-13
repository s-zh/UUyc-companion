// 两种模式：触摸与桌面。设计参考 zephyr4123/snug 的 ScreenBehavior / ScreenPlan.behavior：
// 每台设备一个模式开关，和分辨率、横竖无关；没拨过时按设备类别默认（手机、平板是触摸，电脑是桌面）；
// 没拨过不写进配置（DeviceConfig.behavior 为 nil），旧版本不认这一项、照类别用。
// 两种模式的虚拟屏完全相同（UUyc 只准备屏幕，不管理窗口），差别只在操作层：
// 触摸模式把 UU远程 发来、落在虚拟屏内的操作按触屏习惯翻译（见 Touch/ 目录）；桌面模式按鼠标直通。
import Foundation

enum DeviceBehavior: String, Codable, CaseIterable, Identifiable, Sendable {
    /// 触摸：用手指或触控笔操作，UU远程 发来的操作按触屏习惯翻译
    case touch
    /// 桌面：和一块普通的显示器一样，点按与拖动按鼠标处理，不转换手势
    case desktop

    var id: String { rawValue }

    var title: String {
        switch self {
        case .touch: return "触摸"
        case .desktop: return "桌面"
        }
    }

    var symbol: String {
        switch self {
        case .touch: return "hand.tap"
        case .desktop: return "macwindow.on.rectangle"
        }
    }

    /// 选中这种时怎么用，写在开关旁边
    var summary: String {
        switch self {
        case .touch: return "触控手势翻译 · 画面铺满无黑边"
        case .desktop: return "点按拖动按鼠标处理 · 画面铺满无黑边"
        }
    }

    /// 「两种模式有什么不同」：先写适合怎么用，再写操作与画面。对照页一种模式一张卡、一项一行，
    /// 两种同样几项、对着看（卡片排法参考 snug 的 TouchModesPage）
    var comparison: [(aspect: String, text: String)] {
        switch self {
        case .touch:
            return [("适合", "用手指或触控笔直接操作"),
                    ("操作", "单指滑动滚动 · 长按拖动选择 · 长按松开右键菜单"),
                    ("画面", "虚拟屏按设备分辨率准备，画面铺满、无黑边（与桌面模式相同）"),
                    ("生效", "只作用于 UU远程 发来、落在虚拟屏内的操作；本机触控板与鼠标不受影响")]
        case .desktop:
            return [("适合", "使用键盘、鼠标或触控板操作"),
                    ("操作", "点按与拖动按鼠标处理，不转换手势"),
                    ("画面", "虚拟屏按设备分辨率准备，画面铺满、无黑边（与触摸模式相同）"),
                    ("生效", "所有操作按鼠标处理，不做任何转换")]
        }
    }

    /// 没拨过开关时默认用它的设备，如「手机、平板」（按 defaultBehavior 算，规则变了跟着变）
    var defaultKinds: String {
        DeviceKind.allCases.filter { defaultBehavior(for: $0) == self }.map(\.label).joined(separator: "、")
    }

    /// 同一件事的一段话版本
    var brief: String {
        switch self {
        case .touch: return "转换触控手势：单指滑动滚动、长按拖动选择、长按松开右键。适合用手指或触控笔操作"
        case .desktop: return "点按与拖动按鼠标处理，不转换手势。适合用键盘、鼠标或触控板操作"
        }
    }

    /// 各类设备默认用哪种：「手机、平板默认触摸，电脑默认桌面。」
    static var defaultsText: String {
        allCases.map { "\($0.defaultKinds)默认\($0.title)" }.joined(separator: "，") + "。"
    }
}

extension DeviceKind {
    /// 触屏设备：手机、平板
    var isTouch: Bool { self != .computer }
}

/// 没拨过开关时这一类用哪种：触屏设备触摸，电脑桌面
func defaultBehavior(for kind: DeviceKind) -> DeviceBehavior {
    kind.isTouch ? .touch : .desktop
}

/// 这台设备此刻实际用的模式：拨过开关按开关，没拨过按类别
func effectiveBehavior(_ cfg: DeviceConfig) -> DeviceBehavior {
    cfg.behavior ?? defaultBehavior(for: cfg.kind)
}
