// 手势层的分派（移植自 zephyr4123/snug 的 SnugCore/Touch/TouchPipeline.swift，MIT）。
// 原始事件 → 整理 → 共用的翻译器 → 系统层照着执行的动作。纯值，不碰 CGEvent。
// 这一按落在哪块范围里，在交给翻译器的按下那一刻按位置取，之后的拖动、抬起跟着这一下走（手指滑出范围也一样）
import CoreGraphics
import Foundation

/// 系统层照着执行的一步
struct TouchStep: Equatable, Sendable {
    /// 原事件放不放行
    var passOriginal = true
    /// 按顺序执行
    var actions: [TouchAction] = []

    init(passOriginal: Bool = true, actions: [TouchAction] = []) {
        self.passOriginal = passOriginal
        self.actions = actions
    }

    static let pass = TouchStep()
}

enum TouchAction: Equatable, Sendable {
    /// 原事件是被扣住的按下：留一份拷贝，之后 replayPress 补发它
    case holdOriginal
    /// 执行翻译器的指令
    case perform(TouchCommand)
    /// 这一按结束：扣住的按下作废
    case dropHeld
}

struct TouchPipeline: Sendable {
    private var normalizer: any TouchNormalizer
    private var translator = TouchTranslator()
    private var pressed: TouchRegion?

    init(normalizer: any TouchNormalizer.Type) {
        self.normalizer = normalizer.init()
    }

    /// 一次连接断了：整理、翻译器都从头来。整理记着的只对这次连接成立，重连可能换了台设备
    mutating func reset() {
        translator = TouchTranslator()
        pressed = nil
        normalizer = (type(of: normalizer)).init()
    }

    /// 监听要接哪几种原始事件
    static func kinds(of normalizer: any TouchNormalizer.Type) -> Set<PointerEvent.Kind> {
        normalizer.consumes
    }

    /// 惯性还在走：调用方按 Momentum.frameRate 定时调 momentumFrame()
    var isCoasting: Bool { translator.isCoasting }

    mutating func momentumFrame() -> ScrollStep? { translator.momentumFrame() }

    /// 一个原始事件。region：此刻手势翻译管的范围（nil = 没开）
    mutating func take(_ event: PointerEvent, region: TouchRegion?) -> TouchStep {
        guard type(of: normalizer).consumes.contains(event.kind) else { return .pass }
        var step = TouchStep()
        let normalized = normalizer.normalize(event)
        for input in normalized.before {
            for command in translate(input, region: region).commands {
                guard command != .replayPress, command != .replayCurrent else {
                    Log.info("⚠️ 手势整理补出来的输入（\(input.kind)）要补发原事件，可它没有原事件：跳过")
                    continue
                }
                step.actions.append(.perform(command))
            }
        }
        guard let current = normalized.current else { return step }
        let response = translate(current, region: region)
        if current.kind == .press, !response.passOriginal { step.actions.append(.holdOriginal) }
        step.actions += response.commands.map { .perform($0) }
        if current.kind == .release { step.actions.append(.dropHeld) }
        step.passOriginal = response.passOriginal
        return step
    }

    private mutating func translate(_ input: TouchInput, region: TouchRegion?) -> TouchResponse {
        if input.kind == .press { pressed = region }
        return translator.handle(input, in: pressed)
    }
}
