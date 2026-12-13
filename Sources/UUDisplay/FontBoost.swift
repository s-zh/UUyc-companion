// 字号放大（B 层，移植 snug 的 ZoomSteps / ZoomBook / WindowService.zoom，MIT）：
// 屏的逻辑宽已经收窄（见 DeviceConfig.screenShrink），但部分 App 的字还能靠它自己的 ⌘+ / ⌘− 再大一点。
// 手机默认 +2 级、平板 0 级（snug 的体感默认）；只对名单里的 App 发按键——⌘= 在别的 App 里可能是别的意思。
// 浏览器故意不进名单（snug 的理由：它们按网站记缩放，缩回会缩到别的网站上；窄屏网页本来就按窄屏排版）。
// 和 snug 不同，这里没有窗口管理层：连入时给已在最前的 App 放大；会话中 App 被激活就放大一次（同一 App 只放一次，
// 防重复激活叠级数）；断开时逐个激活再发 ⌘− 尽力缩回，缩不回的留日志（App 会记住那个字号，可由用户手动 ⌘− 复原）。
// 切到桌面模式不单独缩回：字号已经放大了，桌面模式下接着用也算合理，断开时一并缩回。
import AppKit
import CoreGraphics

/// 字号按哪一档（snug 的 ZoomGroup）：电脑组跟随平板（都是大屏）
enum FontGroup {
    case phone, tablet
    var steps: Int { self == .phone ? 2 : 0 }
}

final class FontBoost {
    /// 支持 ⌘+ / ⌘− 调字号的 App（snug 的 ZoomBook.zoomableApps 名单；界面上把这几类写作「终端与代码编辑器」）
    static let zoomableApps: [String: String] = [
        "com.mitchellh.ghostty": "终端",
        "com.apple.Terminal": "终端",
        "com.googlecode.iterm2": "终端",
        "com.microsoft.VSCode": "代码编辑器",
        "com.todesktop.230313mzl4w4u92": "代码编辑器",  // Cursor
        "dev.zed.Zed": "代码编辑器",
    ]
    static let equalKey: CGKeyCode = 0x18
    static let minusKey: CGKeyCode = 0x1B

    private var steps = 0
    /// bundle ID → 本次会话放大了几级（防重复激活叠级数；断开时按它缩回）
    private var boosted: [String: Int] = [:]
    /// 缩回回调还没跑到的 bundle ID：这段窗口里再 sync 不会重新放大
    /// （否则旧的 +N 还没缩回、新的 +N 又发一遍，级数就错位了）；回调自己会把旧的那笔缩回
    private var pendingUnboost: Set<String> = []
    private var observer: NSObjectProtocol?

    /// 触摸模式且连着：group 是它所属的档；nil（桌面模式、断开、暂停）= 缩回并停止监听
    func sync(_ group: FontGroup?) {
        guard let group, group.steps > 0 else { stop(); return }
        steps = group.steps
        if observer == nil {
            observer = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self?.boost(app)
            }
        }
        // 连入时已在最前的 App 不会发激活通知，这里补一次
        boost(NSWorkspace.shared.frontmostApplication)
    }

    private func boost(_ app: NSRunningApplication?) {
        guard let app, let bundleID = app.bundleIdentifier,
              let kind = Self.zoomableApps[bundleID], boosted[bundleID] == nil,
              !pendingUnboost.contains(bundleID),
              app.processIdentifier > 0, steps > 0 else { return }
        boosted[bundleID] = steps
        post(key: Self.equalKey, times: steps, to: app.processIdentifier)
        Log.info("🔠 字号放大：\(kind)「\(bundleID)」+\(steps) 级（远程结束时自动缩回同样级数）")
    }

    func stop() {
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            self.observer = nil
        }
        let owed = boosted
        boosted = [:]
        steps = 0
        guard !owed.isEmpty else { return }
        // 缩回：逐个激活再发 ⌘−（App 把按键交给它的当前窗口）；错开一点发，别挤在一个 App 里。
        // 回调跑到时若这个 App 又在了别的会话里被记着（boosted 里又有了），说明中途重新放大过，
        // 那笔新的归新的缩回管，这里不缩，免得把新的也缩掉
        for (i, entry) in owed.enumerated() {
            pendingUnboost.insert(entry.key)
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.4) {
                self.pendingUnboost.remove(entry.key)
                guard self.boosted[entry.key] == nil else { return }
                guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: entry.key).first else {
                    Log.info("⚠️ \(entry.key) 已经不在运行，字号没缩回：再打开若偏大，在 App 里按 ⌘− \(entry.value) 次复原")
                    return
                }
                guard app.activate(options: [.activateIgnoringOtherApps]) else {
                    Log.info("⚠️ 激活 \(entry.key) 失败，字号没缩回：在 App 里按 ⌘− \(entry.value) 次复原")
                    return
                }
                self.post(key: Self.minusKey, times: entry.value, to: app.processIdentifier)
                Log.info("🔠 字号缩回：\(entry.key) -\(entry.value) 级")
            }
        }
    }

    /// 发组合键 n 次（snug 的 WindowService.zoom：postToPid、每级之间停 0.08 秒，App 交给它的当前窗口）
    private func post(key: CGKeyCode, times: Int, to pid: pid_t) {
        for i in 0..<times {
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else { continue }
                event.flags = .maskCommand
                event.postToPid(pid)
            }
            if i < times - 1 { Thread.sleep(forTimeInterval: 0.08) }
        }
    }
}