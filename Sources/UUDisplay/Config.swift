// 设备类型与配置持久化
import Foundation

enum DeviceKind: String, Codable, CaseIterable, Identifiable {
    case computer, tablet, phone
    var id: String { rawValue }
    var label: String {
        switch self {
        case .computer: return "电脑"
        case .tablet: return "平板"
        case .phone: return "手机"
        }
    }
}

enum Presets {
    /// 首次配置时的类型预填：UU「电脑」组 → 电脑；名称含 iPad/Pad → 平板；其余 → 手机
    static func guessKind(name: String, isComputerGroup: Bool) -> DeviceKind {
        if isComputerGroup { return .computer }
        return name.lowercased().contains("pad") ? .tablet : .phone
    }
}

struct DeviceConfig: Codable, Identifiable, Hashable {
    var name: String
    var kind: DeviceKind
    /// 横屏原生像素，由用户自己填写；0 表示还没填
    var width: Int
    var height: Int
    var hiDPI: Bool = true
    /// 从 UU「全部设备」导入时记下的分组与系统类型（用于按 UU 的样子分组、显示图标）
    var uuComputer: Bool?
    var platform: String?
    /// 模式（触摸、桌面）：nil 按设备类别默认（见 defaultBehavior）。没拨过不写进配置
    /// （合成编码对 Optional 用 encodeIfPresent，nil 不落盘），旧版本不认这一项、照类别用；
    /// 不认识的值（更新的版本加的）也按没拨过读，设备配置照旧留着
    var behavior: DeviceBehavior?
    /// 屏幕缩放：nil 按分组默认（见 DeviceConfig.defaultZoom）。没拨过不写进配置，旧版本不认这一项、照默认用
    var zoom: Double?
    var id: String { name }
    var inComputerGroup: Bool { uuComputer ?? (kind == .computer) }

    /// 自定义 init(from:) 会压掉合成的 memberwise init，这里按原样补回（各处调用不变）
    init(name: String, kind: DeviceKind, width: Int, height: Int,
         hiDPI: Bool = true, uuComputer: Bool? = nil, platform: String? = nil,
         behavior: DeviceBehavior? = nil, zoom: Double? = nil) {
        self.name = name
        self.kind = kind
        self.width = width
        self.height = height
        self.hiDPI = hiDPI
        self.uuComputer = uuComputer
        self.platform = platform
        self.behavior = behavior
        self.zoom = zoom
    }

    /// 宽松解码：behavior 遇到不认识的值按没拨过处理，而不是让整份配置解码失败被丢掉
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(DeviceKind.self, forKey: .kind)
        width = try c.decode(Int.self, forKey: .width)
        height = try c.decode(Int.self, forKey: .height)
        hiDPI = try c.decodeIfPresent(Bool.self, forKey: .hiDPI) ?? true
        uuComputer = try c.decodeIfPresent(Bool.self, forKey: .uuComputer)
        platform = try c.decodeIfPresent(String.self, forKey: .platform)
        behavior = try? c.decodeIfPresent(DeviceBehavior.self, forKey: .behavior)
        zoom = try c.decodeIfPresent(Double.self, forKey: .zoom)
    }

    /// 填了合理的分辨率才建虚拟屏
    var hasSize: Bool { DeviceConfig.validSize.contains(width) && DeviceConfig.validSize.contains(height) }
    static let validSize = 320...16384

    /// 缩放默认：电脑组 1 倍（不动）；平板 1.4 倍、手机 2 倍。移动设备物理分辨率高，
    /// 1 倍时推流后的文字偏小（同 snug「手机默认放大」要解决的问题）；倍数越大字越大、
    /// 虚拟屏的逻辑分辨率越小（snug 手机屏 540 点宽的同款思路）。
    /// 平板取 1.4 而不是 1.5：逻辑长边掉到 800 点以下时 macOS 不再给 HiDPI（实测），
    /// 1.4 倍恰好留在清晰的一侧；手机屏幕最小、字最小，优先放大倍数，软一点可接受
    static func defaultZoom(for cfg: DeviceConfig) -> Double {
        if cfg.inComputerGroup { return 1 }
        return cfg.kind == .tablet ? 1.4 : 2
    }

    /// 这台设备此刻实际用的缩放
    var effectiveZoom: Double { zoom ?? DeviceConfig.defaultZoom(for: self) }

    var sizeLabel: String {
        let z = effectiveZoom
        let zs = z == 1 ? "" : " ×\(z == z.rounded() ? String(Int(z)) : String(z))"
        return "\(width)×\(height)\(hiDPI ? " 高清" : "")\(zs)"
    }

    static func make(name: String, kind: DeviceKind) -> DeviceConfig {
        DeviceConfig(name: name, kind: kind, width: 0, height: 0)
    }
}

struct AppConfig: Codable {
    var devices: [DeviceConfig] = []
    var paused = false
    /// 远程时关闭物理屏（缺省关闭，在设置里开启；可选类型以兼容旧配置文件）
    var disablePhysical: Bool?
    var shouldDisablePhysical: Bool { disablePhysical ?? false }
    /// 看门狗（兜底恢复物理屏）缺省关闭，只有用户在设置里开启才安装
    var watchdogEnabled: Bool?
    var shouldRunWatchdog: Bool { watchdogEnabled ?? false }
    /// 是否已看过首次启动功能导览
    var tourShown: Bool?
}

final class ConfigStore {
    static let shared = ConfigStore()

    static let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("UUDisplay", isDirectory: true)
    private let url = ConfigStore.dir.appendingPathComponent("config.json")

    var config: AppConfig {
        didSet { save() }
    }

    var isConfigured: Bool { !config.devices.isEmpty }

    private init() {
        try? FileManager.default.createDirectory(at: ConfigStore.dir, withIntermediateDirectories: true)
        config = (try? JSONDecoder().decode(AppConfig.self, from: Data(contentsOf: url))) ?? AppConfig()
    }

    func device(named name: String?) -> DeviceConfig? {
        guard let name else { return nil }
        return config.devices.first { $0.name == name }
    }

    private func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(config).write(to: url, options: .atomic)
    }
}
