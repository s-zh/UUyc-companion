// 手势层的端口（移植自 zephyr4123/snug 的 SnugCore/Touch/TouchNormalizer.swift，MIT）。
// 远控发来的指针事件方言不同，整理（TouchNormalizer）把方言整理成标准手指输入（TouchInput），
// 再交给共用的翻译器（TouchTranslator）。UU远程 发的就是标准的（手指当鼠标左键），用直通的 DirectTouch。
// 核心只认标准手指输入；分派在 TouchPipeline（纯值），读写 CGEvent 在系统层的 TouchTapController。
import CoreGraphics
import Foundation

/// 远控注入的一个原始指针事件：系统层从 CGEvent 读出的中性形态
struct PointerEvent: Equatable, Sendable {
    enum Kind: Hashable, Sendable {
        /// 不按键的移动
        case move
        case leftDown, leftDrag, leftUp
    }

    var kind: Kind
    /// 全局坐标（左上原点）
    var location: CGPoint
    /// 单调时间（秒）：监听线程收到它的时刻
    var time: TimeInterval

    init(_ kind: Kind, at location: CGPoint, time: TimeInterval) {
        self.kind = kind
        self.location = location
        self.time = time
    }
}

/// 整理一个原始事件的结果
struct Normalized: Equatable, Sendable {
    /// 先交给翻译器、没有对应原事件的输入（UU 的直通整理不产生）
    var before: [TouchInput]
    /// 这个原事件本身对应的输入；nil = 不归手势翻译管，原样放行
    var current: TouchInput?

    init(before: [TouchInput] = [], current: TouchInput?) {
        self.before = before
        self.current = current
    }

    /// 不归手势翻译管
    static let ignored = Normalized(current: nil)
}

/// 一家远控的手势整理：把它注入的原始事件整理成标准手指输入。纯值类型，每次连接从头来。
protocol TouchNormalizer: Sendable {
    init()
    /// 要看哪几种原始事件：监听的事件掩码取各家的并集
    static var consumes: Set<PointerEvent.Kind> { get }
    mutating func normalize(_ event: PointerEvent) -> Normalized
}

/// UU远程 发的就是手指的按下、拖动、抬起（把手指当鼠标左键）：
/// 一对一交给翻译器，不改时间、不补、不等（snug 实测：UU 把单指拖动当鼠标拖动发，滚动要在 Mac 这一侧翻译回来）
struct DirectTouch: TouchNormalizer {
    static let consumes: Set<PointerEvent.Kind> = [.leftDown, .leftDrag, .leftUp]

    init() {}

    mutating func normalize(_ event: PointerEvent) -> Normalized {
        switch event.kind {
        case .leftDown: Normalized(current: TouchInput(.press, at: event.location, time: event.time))
        case .leftDrag: Normalized(current: TouchInput(.drag, at: event.location, time: event.time))
        case .leftUp: Normalized(current: TouchInput(.release, at: event.location, time: event.time))
        case .move: .ignored
        }
    }
}
