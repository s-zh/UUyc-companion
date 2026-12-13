// 手势翻译的系统部分（移植自 zephyr4123/snug 的 SnugSystem/TouchTap.swift，MIT）。
// 一个事件监听，只接管 UU远程（UURemoteServer）注入的指针事件，交给手势管线（DirectTouch 整理 →
// TouchTranslator 翻译），再照它交出的一步放行或吞掉原事件、补发点击、右键或滚动
// （事件怎么读、怎么拼见 TouchEvents）。管的范围是虚拟屏那一块；本机的触控板、鼠标一律不碰。
// 跑在独立线程上：主线程会被建屏、还原卡住，监听回调一慢，系统会让全机的鼠标跟着卡
import CoreGraphics
import Foundation
import os

/// 手势翻译的开关。每次开启是一个独立的监听会话：关掉马上再开，新旧两个线程互不共用状态。
/// 与 UUyc 其余类一样是普通类、只在主线程上调用（监听线程的状态都在 TapSession 里，经锁和 run loop 交接）
final class TouchTapController {
    /// 手势翻译管的范围（CGEvent 坐标）。主线程写，监听线程读
    private let regions = OSAllocatedUnfairLock<[TouchRegion]>(initialState: [])
    private var session: TapSession?

    /// 只在这一块范围里翻译手势，nil 就关掉监听。范围变了（屏幕重排、换分辨率）照样调，监听不用重开。
    /// 要翻译却建不起事件监听（多半是没有辅助功能权限）时交回 false，下次调用再试
    func setRegion(_ region: TouchRegion?) -> Bool {
        regions.withLock { $0 = region.map { [$0] } ?? [] }
        guard region != nil else {
            stop()
            return true
        }
        return start()
    }

    /// 起监听线程，等它报告监听建没建成
    private func start() -> Bool {
        guard session == nil else { return true }
        let next = TapSession(regions: regions)
        guard next.start() else {
            Log.info("❌ 手势翻译开不起来：建事件监听失败（多半是没有辅助功能权限）")
            return false
        }
        session = next
        Log.info("✅ 手势翻译已开启（只接管 UURemoteServer 发来、在虚拟屏里的操作）")
        return true
    }

    /// 一次连接断了：手势层从头认（见 TouchPipeline.reset）。监听没开时没有要清的
    func connectionEnded() {
        session?.reset()
    }

    private func stop() {
        guard let session else { return }
        session.stop()
        self.session = nil
        Log.info("手势翻译已关闭")
    }

    func stopEverything() {
        stop()
    }
}

/// 一次监听：自己的线程、自己的 run loop、自己的状态机。除了 start / stop，其余都只在这个线程上跑
private final class TapSession: @unchecked Sendable {
    private let regions: OSAllocatedUnfairLock<[TouchRegion]>

    /// 监听线程的 run loop：start 等它建好才返回，之后只读
    private var runLoop: CFRunLoop?

    /// 监听的事件种类：整理要看的
    private let mask: CGEventMask

    // 以下只在监听线程上访问
    private var tap: CFMachPort?
    private var pipeline = TouchPipeline(normalizer: DirectTouch.self)
    private var heldPress: CGEvent?
    private var coastTimer: CFRunLoopTimer?
    private var injected = InjectedEvents()

    init(regions: OSAllocatedUnfairLock<[TouchRegion]>) {
        self.regions = regions
        mask = TouchEvents.mask(for: TouchPipeline.kinds(of: DirectTouch.self))
    }

    func start() -> Bool {
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            let ok = installTap()
            if ok { runLoop = CFRunLoopGetCurrent() }
            ready.signal()
            if ok { CFRunLoopRun() }
        }
        thread.name = "com.corndog.uudisplay.touch"
        thread.qualityOfService = .userInteractive
        thread.start()
        // 建监听是同步的、很快，不设超时：设了超时反而会在超时后留下一个关不掉的监听。
        // signal / wait 也保证监听线程对 runLoop 的写入在这里可见
        ready.wait()
        return runLoop != nil
    }

    func stop() {
        guard let runLoop else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [self] in
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: false)
                CFMachPortInvalidate(tap)
            }
            tap = nil
            stopCoasting()
            heldPress = nil
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        CFRunLoopWakeUp(runLoop)
    }

    /// 在监听线程上清掉这次连接留下的：管线从头来，扣着的按下、惯性作废。和事件回调同一线程，不会撞上处理到一半的事件
    func reset() {
        guard let runLoop else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [self] in
            pipeline.reset()
            heldPress = nil
            stopCoasting()
        }
        CFRunLoopWakeUp(runLoop)
    }

    private func installTap() -> Bool {
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: Self.callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.tap = tap
        CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private static let callback: CGEventTapCallBack = { proxy, type, event, info in
        guard let info else { return Unmanaged.passUnretained(event) }
        return Unmanaged<TapSession>.fromOpaque(info).takeUnretainedValue().handle(type, event, proxy: proxy)
    }

    private func handle(_ type: CGEventType, _ event: CGEvent, proxy: CGEventTapProxy) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            Log.info("⚠️ 手势翻译的事件监听被系统停用（\(type == .tapDisabledByTimeout ? "回调超时" : "用户输入")），已重新开启")
            return pass
        }
        guard let kind = TouchEvents.kind(of: type), !TouchEvents.isReplay(event),
              injected.isInjected(event) else { return pass }

        let raw = PointerEvent(kind, at: event.location, time: ProcessInfo.processInfo.systemUptime)
        let step = pipeline.take(raw, region: regions.withLock { $0.first })
        run(step, original: event, proxy: proxy)
        return step.passOriginal ? pass : nil
    }

    /// 照管线交出的一步做。original：这一步对应的原事件；proxy：发事件用（见 TouchEvents.post），只在这次回调里有效
    private func run(_ step: TouchStep, original: CGEvent?, proxy: CGEventTapProxy? = nil) {
        var original = original
        for action in step.actions {
            switch action {
            case .holdOriginal: heldPress = original?.copy()
            case .perform(let command): perform(command, current: original, proxy: proxy)
            case .dropHeld: heldPress = nil
            }
        }
        settle()
    }

    /// 管线变了之后：惯性计时器跟上
    private func settle() {
        if pipeline.isCoasting { startCoasting() }
    }

    private func perform(_ command: TouchCommand, current: CGEvent?, proxy: CGEventTapProxy?) {
        switch command {
        case .replayPress:
            TouchEvents.post(heldPress, after: proxy)
            heldPress = nil
        case .replayCurrent:
            guard let current else {
                Log.info("❌ 手势翻译要补发当前事件，可这一步没有原事件：跳过")
                return
            }
            TouchEvents.post(current.copy(), after: proxy)
        case .rightClick(let point):
            TouchEvents.rightClick(at: point).forEach { TouchEvents.post($0, after: proxy) }
        case .scroll(let step):
            TouchEvents.post(TouchEvents.scroll(step), after: proxy)
        }
    }

    /// 惯性：在监听线程的 run loop 上按 60fps 走，走完自己停
    private func startCoasting() {
        guard coastTimer == nil else { return }
        let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent(), 1 / Momentum.frameRate, 0, 0) { [self] _ in
            if let step = pipeline.momentumFrame() { TouchEvents.post(TouchEvents.scroll(step), after: nil) }
            if !pipeline.isCoasting { stopCoasting() }
        }
        coastTimer = timer
        CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .commonModes)
    }

    private func stopCoasting() {
        guard let timer = coastTimer else { return }
        CFRunLoopTimerInvalidate(timer)
        coastTimer = nil
    }
}
