// AboutKit 本地替身（stub）：原模块是作者私有仓库（github.com/aoyamashou/AboutKit 不可公开访问），
// 为了从源码构建整个 App，这里提供 AboutWindow.swift / StatusBarController.swift 用到的全部 API 的最小实现。
// 行为差异：「关于」窗口不渲染作者信息页，show() 改为在浏览器打开仓库主页；DebugLabels 全部为空操作。
import AppKit

public struct OpenSourceCredit {
    public let name: String
    public let url: String
    public let author: String
    public let license: String
    public let usage: String

    public init(name: String, url: String, author: String, license: String, usage: String) {
        self.name = name
        self.url = url
        self.author = author
        self.license = license
        self.usage = usage
    }
}

public struct AboutApp {
    public let name: String
    public let summary: String
    public let repository: String
    public let credits: [OpenSourceCredit]
    public let disclaimer: String

    public init(name: String, summary: String, repository: String,
                credits: [OpenSourceCredit], disclaimer: String) {
        self.name = name
        self.summary = summary
        self.repository = repository
        self.credits = credits
        self.disclaimer = disclaimer
    }
}

public final class AboutWindowController {
    private let app: AboutApp

    public init(app: AboutApp) {
        self.app = app
    }

    /// stub：没有作者的关于页 UI，退化为打开仓库主页
    public func show() {
        guard let url = URL(string: app.repository) else { return }
        NSWorkspace.shared.open(url)
    }

    /// stub：调试渲染 PNG 不支持，空操作
    public func render(to url: URL) {}
}

public enum DebugLabels {
    public static var fileURL: URL?
    public static var windowPrefix: ((NSWindow) -> String?)?

    public static func start() {}

    /// stub：不给菜单项标注调试编号
    public static func decorate(_ menu: NSMenu) {}
}
