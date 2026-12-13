// 连入/断开 → 选设备配置 → 建屏/还原
// 只处理 UU 设备列表里、且填了分辨率的设备；读不到名字或认不出就不调整，交给 UU远程 自己处理
import AppKit

final class Coordinator {
    let monitor = UUMonitor()
    let display = DisplayManager()
    let touchTap = TouchTapController()
    let fontBoost = FontBoost()
    private let store = ConfigStore.shared

    /// 状态变化时通知菜单栏刷新
    var onChange: (() -> Void)?

    private(set) var controllerName: String?
    private var namePoll: Timer?
    private var connectedAt = Date.distantPast
    private var openedUUWindow = false
    /// 手势翻译此刻的范围；和上次相同就不重设监听
    private var gestureRegion: TouchRegion?

    /// 调试：模拟连入的控制端名称（不读 UU）
    var simulatedName: String?

    var connected: Bool { monitor.connected || simulatedName != nil }

    func start() {
        display.shouldDisablePhysical = { [weak self] in self?.physicalDisableAllowed ?? false }
        display.recoverIfNeeded()
        monitor.onConnect = { [weak self] in self?.handleConnect() }
        monitor.onDisconnect = { [weak self] in self?.handleDisconnect() }
        monitor.start()
        // 虚拟屏上线、屏幕重排、设主屏都会广播这个通知：手势范围跟着屏走
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.syncTouchSession()
        }
    }

    /// 开关打开且私有 API 可用时关闭物理屏；看门狗是可选兜底（快捷键 ⌃⌥⌘9 始终可用）
    var physicalDisableAllowed: Bool {
        store.config.shouldDisablePhysical && PhysicalDisplays.available
    }

    var statusText: String {
        if display.wedged { return "⛔️ 屏幕设置无响应，请重启 Mac" }
        if store.config.paused { return "虚拟屏已暂停：连接时不做调整" }
        guard connected else { return "等待其它设备连接中" }
        let who = controllerName ?? "未知设备"
        if let c = display.current, display.isActive {
            let mode = effectiveBehavior(c) == .touch ? " · 触摸模式" : " · 桌面模式"
            return "\(who) 已连接 · 虚拟屏已匹配 \(c.sizeLabel)\(display.physicalOff ? " · 物理屏幕已软关闭" : "")\(mode)"
        }
        return "\(who) 已连接 · 虚拟屏没有调整"
    }

    // MARK: - 事件

    func handleConnect() {
        connectedAt = Date()
        controllerName = nil
        openedUUWindow = false
        onChange?()
        guard !store.config.paused else { return }
        if pollName() { return }
        namePoll?.invalidate()
        namePoll = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] t in
            guard let self else { return t.invalidate() }
            if self.pollName() { t.invalidate() }
        }
    }

    func handleDisconnect() {
        namePoll?.invalidate()
        namePoll = nil
        display.remove()
        controllerName = nil
        touchTap.connectionEnded()
        syncTouchSession()
        onChange?()
    }

    /// 返回 true 表示已拿到名称、无需继续轮询
    private func pollName() -> Bool {
        guard connected, !store.config.paused else { return true }
        let elapsed = Date().timeIntervalSince(connectedAt)

        if let name = simulatedName ?? readControllerName() {
            resolve(name)
            return true
        }
        if elapsed >= 30 {
            Log.info("30 秒内未读到控制端名称，停止等待")
            return true
        }
        return false
    }

    private func readControllerName() -> String? {
        guard UUReader.isTrusted else { return nil }
        switch UUReader.readControllers() {
        case .none:
            // 主窗口没开：打开一次 UU 主界面再读
            if !openedUUWindow {
                openedUUWindow = true
                Log.info("UU 主窗口未打开，尝试打开以读取控制端名称")
                UUReader.showMainWindow()
            }
            return nil
        case .some(let names):
            return names.first
        }
    }

    private func resolve(_ name: String) {
        controllerName = name
        Log.info("控制端：\(name)")
        let cfg: DeviceConfig?
        if let known = store.device(named: name) {
            cfg = known
        } else if simulatedName != nil {
            // 调试模拟：未配置的名称用固定测试尺寸
            cfg = DeviceConfig(name: name, kind: .tablet, width: 2360, height: 1640)
        } else {
            cfg = nil
            Log.info("「\(name)」不在设备列表里，不调整")
        }
        apply(cfg)
    }

    private func apply(_ cfg: DeviceConfig?) {
        defer { onChange?(); syncTouchSession() }
        guard let cfg, cfg.kind != .computer, cfg.hasSize else {
            if display.isActive { display.remove() }
            Log.info(cfg == nil ? "无可用配置，不切换" : "「\(cfg!.name)」不指定分辨率或还没填写，不切换")
            return
        }
        if display.matches(cfg) { return }
        display.create(cfg)
    }

    // MARK: - 触摸会话（手势翻译 + 字号放大）

    /// 手势翻译和字号放大都只在同时满足时运行：已连接、没暂停、虚拟屏在线、这台设备的模式是触摸。
    /// 两种模式的虚拟屏完全相同，切换模式不重建屏幕、只改拦不拦手势和放不放大字号（即时生效）。
    /// 手势范围 = 虚拟屏全屏；阈值按这一屏比设计尺寸（540 点）大几倍放大，在手机上手感不变（见 TouchTranslator）
    func syncTouchSession() {
        var region: TouchRegion?
        var fontGroup: FontGroup?
        if connected, !store.config.paused, display.isActive, let cfg = display.current,
           effectiveBehavior(cfg) == .touch {
            if let id = display.virtualDisplayID {
                let bounds = CGDisplayBounds(id)
                if bounds.width > 1, bounds.height > 1 {
                    region = TouchRegion(screen: bounds, scale: min(bounds.width, bounds.height) / 540)
                }
            }
            // 字号档跟 snug 的 ZoomGroup：电脑组跟随平板（都是大屏），其余按平板/手机
            fontGroup = cfg.inComputerGroup ? .tablet : (cfg.kind == .tablet ? .tablet : .phone)
        }
        fontBoost.sync(fontGroup)
        guard region != gestureRegion else { return }
        // 只在成功时记账：失败（多半是没授权、监听建不起来）不记，下次同步（连入、配置变更、屏幕变化）会再试
        if touchTap.setRegion(region) { gestureRegion = region }
    }

    // MARK: - 菜单操作

    func setPaused(_ paused: Bool) {
        store.config.paused = paused
        if paused {
            namePoll?.invalidate()
            display.remove()
        } else if connected {
            handleConnect()
        }
        syncTouchSession()
        onChange?()
    }

    /// 配置变更后，若正在被控则按新配置重新应用
    func configChanged() {
        if connected, !store.config.paused {
            if let name = controllerName { resolve(name) } else { handleConnect() }
        }
        syncTouchSession()
        onChange?()
    }

    /// 快捷键 ⌃⌥⌘9 / 菜单：立即恢复物理屏
    func restorePhysical() {
        Log.info("手动恢复物理屏")
        display.restorePhysicalNow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.onChange?() }
    }

    func setDisablePhysical(_ on: Bool) {
        store.config.disablePhysical = on
        if on { display.disablePhysicalIfNeeded() } else { display.restorePhysicalNow(override: false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.onChange?() }
    }

    func shutdown(completion: @escaping () -> Void) {
        touchTap.stopEverything()
        // 退出前把放大的字号缩回（尽力：回调赶不上 terminate 的话日志会记着欠谁几级）
        fontBoost.stop()
        display.remove(completion: completion)
    }
}
