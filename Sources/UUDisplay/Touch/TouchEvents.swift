// 手势层和 CGEvent 之间的读写（移植自 zephyr4123/snug 的 SnugSystem/TouchEvents.swift，MIT）。
// 接管哪几种事件、事件类型对应 PointerEvent 的哪一种、拼要补发的事件、打上记号发出去；
// InjectedEvents 认事件是不是 UU远程 注入的。监听线程和按 TouchStep 执行在 TouchTapController。
// 补发、新建的事件不能回到自己的监听里：回调里发的从 proxy 发，插在本监听之后；
// 回调外（惯性）只发本程序新建的事件，打上记号放行（见 post）
import CoreGraphics
import Darwin
import Foundation

enum TouchEvents {
    /// eventSourceUserData 里的记号（'UUYC'）
    private static let marker: Int64 = 0x5555_5943

    /// 监听的掩码：整理要看的事件种类的并集（直通只要鼠标左键三种）
    static func mask(for kinds: Set<PointerEvent.Kind>) -> CGEventMask {
        kinds.reduce(CGEventMask(0)) { $0 | (1 << eventType(of: $1).rawValue) }
    }

    static func eventType(of kind: PointerEvent.Kind) -> CGEventType {
        switch kind {
        case .move: .mouseMoved
        case .leftDown: .leftMouseDown
        case .leftDrag: .leftMouseDragged
        case .leftUp: .leftMouseUp
        }
    }

    static func kind(of type: CGEventType) -> PointerEvent.Kind? {
        switch type {
        case .mouseMoved: .move
        case .leftMouseDown: .leftDown
        case .leftMouseDragged: .leftDrag
        case .leftMouseUp: .leftUp
        default: nil
        }
    }

    /// 本程序自己补发的事件
    static func isReplay(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == marker
    }

    /// 打上记号再发。proxy：在监听的回调里就从它发，插在本监听之后，自己不会再看到；
    /// 补发的原事件只能这样发：远控在事件上写过 eventSourceUserData 的，拷贝上改不掉、打不上记号，
    /// 从 session 层发出去，监听会当成远控的新事件又扣又补，没完没了（snug 在 RustDesk 上实测踩过）
    static func post(_ event: CGEvent?, after proxy: CGEventTapProxy?) {
        guard let event else { return }
        event.setIntegerValueField(.eventSourceUserData, value: marker)
        if let proxy { event.tapPostEvent(proxy) } else { event.post(tap: .cgSessionEventTap) }
    }

    /// 右键按下、抬起
    static func rightClick(at point: CGPoint) -> [CGEvent] {
        [CGEventType.rightMouseDown, .rightMouseUp].compactMap { type in
            let click = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .right)
            click?.setIntegerValueField(.mouseEventClickState, value: 1)
            return click
        }
    }

    /// 带相位的像素滚动：App 看到的和触控板两指滑动一样
    static func scroll(_ s: ScrollStep) -> CGEvent? {
        guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                              wheel1: s.pixelsY, wheel2: s.pixelsX, wheel3: 0) else { return nil }
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.setIntegerValueField(.scrollWheelEventScrollPhase, value: s.phase.rawValue)
        e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: s.momentum.rawValue)
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: s.deltaY)
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: s.deltaX)
        e.location = s.location
        return e
    }
}

/// UU远程 被远程时在本机注入鼠标事件的进程（推流、放覆盖窗口的也是它）
let uuServerProcess = "UURemoteServer"

/// 这个进程的可执行文件路径；进程已退出、读不到为 nil
func executablePath(of pid: pid_t) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    let length = Int(proc_pidpath(pid, &buffer, UInt32(buffer.count)))
    guard length > 0 else { return nil }
    return String(decoding: buffer.prefix(length).map { UInt8(bitPattern: $0) }, as: UTF8.self)
}

/// 认 UU远程 注入的事件：按来源进程号查可执行文件名，只认 UURemoteServer，按进程号缓存。
/// 本机的触控板、鼠标不是它发的，一律不认
struct InjectedEvents {
    /// 查过的进程：是不是远控
    private var known: [pid_t: Bool] = [:]

    /// 这个事件是不是 UU远程 注入的
    mutating func isInjected(_ event: CGEvent) -> Bool {
        let pid = pid_t(event.getIntegerValueField(.eventSourceUnixProcessID))
        guard pid > 0 else { return false }
        if let cached = known[pid] { return cached }
        let path = executablePath(of: pid) ?? ""
        let match = (path as NSString).lastPathComponent == uuServerProcess
        // 不能写 known[pid] = match 的简写删掉「查过、不是远控」这一项，缓存不住
        known.updateValue(match, forKey: pid)
        return match
    }
}
