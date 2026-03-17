import NetworkExtension
import SwiftUI
import Combine

struct Config: Codable {
    var serverAddress: String = "136.109.162.167:8080"
    var rules: [String] = []
}

struct LogEntry: Identifiable, Codable, Equatable {
    var id: UUID { UUID() }
    let timestamp: Int64
    let target: String
    let action: String // "Proxy" or "Direct"
    
    var localTime: String {
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }
    
    var localizedAction: String {
        return action == "Direct" ? "直连" : "代理"
    }
    
    enum CodingKeys: String, CodingKey {
        case timestamp, target, action
    }
}

class ProxyManager: ObservableObject {
    @Published var isEnabled = false
    @Published var statusText = "未启动"
    @Published var serverAddress: String = "" {
        didSet { saveConfig() }
    }
    @Published var rulesText: String = "" {
        didSet { saveConfig() }
    }
    @Published var logs: [LogEntry] = []
    @Published var logStatus: String = "等待日志..."
    
    private var manager: NETransparentProxyManager?
    private var statusObserver: Any?
    private var logTimer: Timer?
    
    private let configPath: URL = {
        let groupContainer = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.arkin.demo.mcp")
        return groupContainer?.appendingPathComponent(".macproxy_config.json") ?? 
               FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".macproxy_config.json")
    }()
    
    init() {
        loadConfig()
        cleanupAndLoad()
        setupObserver()
        startLogPolling()
    }
    
    deinit {
        if let observer = statusObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        logTimer?.invalidate()
    }
    
    func setupObserver() {
        statusObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.NEVPNStatusDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshStatus()
        }
    }
    
    // MARK: - Persistence
    
    private func loadConfig() {
        if let data = try? Data(contentsOf: configPath),
           let config = try? JSONDecoder().decode(Config.self, from: data) {
            self.serverAddress = config.serverAddress
            self.rulesText = config.rules.joined(separator: "\n")
        } else {
            self.serverAddress = "136.109.162.167:8080"
            self.rulesText = ""
        }
    }
    
    private func saveConfig() {
        let rulesArr = rulesText.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let config = Config(serverAddress: serverAddress, rules: rulesArr)
        if let data = try? JSONEncoder().encode(config) {
            try? data.write(to: configPath)
        }
    }
    
    // MARK: - Traffic Logs (API Based)
    
    private func startLogPolling() {
        logTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.pollLogs()
        }
    }
    
    private func pollLogs() {
        guard let url = URL(string: "http://127.0.0.1:1081/logs") else { return }
        
        URLSession.shared.dataTask(with: url) { [weak self] data, response, error in
            DispatchQueue.main.async {
                if let error = error {
                    self?.logStatus = "服务不可达: \(error.localizedDescription)"
                    return
                }
                guard let data = data else { return }
                do {
                    let fetchedLogs = try JSONDecoder().decode([LogEntry].self, from: data)
                    if self?.logs != fetchedLogs {
                        self?.logs = fetchedLogs
                    }
                    self?.logStatus = "监控中 (API)"
                } catch {
                    self?.logStatus = "数据解析错误"
                }
            }
        }.resume()
    }
    
    func addRule(for domain: String) {
        let cleanDomain = domain.components(separatedBy: ":").first ?? domain
        if !rulesText.contains(cleanDomain) {
            if rulesText.isEmpty {
                rulesText = cleanDomain
            } else {
                rulesText += "\n" + cleanDomain
            }
        }
    }
    
    func removeRule(for domain: String) {
        let cleanDomain = domain.components(separatedBy: ":").first ?? domain
        let lines = rulesText.components(separatedBy: .newlines)
        rulesText = lines.filter { $0.trimmingCharacters(in: .whitespaces) != cleanDomain }.joined(separator: "\n")
    }
    
    // MARK: - System Proxy
    
    private func setSystemProxy(enabled: Bool) {
        let listTask = Process()
        listTask.launchPath = "/usr/sbin/networksetup"
        listTask.arguments = ["-listallnetworkservices"]
        let pipe = Pipe()
        listTask.standardOutput = pipe
        try? listTask.run()
        listTask.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        
        let services = output.components(separatedBy: "\n")
            .dropFirst()
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("*") }
        
        for service in services {
            let t = Process()
            t.launchPath = "/usr/sbin/networksetup"
            if enabled {
                t.arguments = ["-setsocksfirewallproxy", service, "127.0.0.1", "1080"]
            } else {
                t.arguments = ["-setsocksfirewallproxystate", service, "off"]
            }
            try? t.run()
            t.waitUntilExit()
        }
    }
    
    // MARK: - Setup
    
    func cleanupAndLoad() {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, error in
            if let managers = managers, !managers.isEmpty {
                let group = DispatchGroup()
                for m in managers {
                    group.enter()
                    m.removeFromPreferences { _ in group.leave() }
                }
                group.notify(queue: .main) {
                    self?.loadManager()
                }
            } else {
                self?.loadManager()
            }
        }
    }
    
    func loadManager() {
        NETransparentProxyManager.loadAllFromPreferences { [weak self] managers, error in
            if let error = error {
                DispatchQueue.main.async { self?.statusText = "加载失败" }
                return
            }
            
            let bundleID = "com.narkasa.demo.ProxyExtension"
            if let existingManager = managers?.first(where: {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == bundleID
            }) {
                self?.manager = existingManager
            } else {
                let newManager = NETransparentProxyManager()
                let config = NETunnelProviderProtocol()
                config.providerBundleIdentifier = bundleID
                config.serverAddress = "1.2.3.4"
                config.providerConfiguration = ["mode": "transparent" as NSString]
                newManager.protocolConfiguration = config
                newManager.localizedDescription = "MacProxy"
                newManager.isEnabled = true
                newManager.saveToPreferences { error in
                    if error == nil { self?.loadManager() }
                }
            }
            self?.refreshStatus()
        }
    }
    
    func toggle() {
        if isEnabled { stop() } else { start() }
    }
    
    private func start() {
        guard let manager = manager else { return }
        DispatchQueue.main.async { self.statusText = "正在启动..." }
        manager.loadFromPreferences { [weak self] error in
            if error != nil { return }
            manager.isEnabled = true
            manager.saveToPreferences { error in
                if error != nil { return }
                manager.loadFromPreferences { [weak self] _ in
                    do {
                        try manager.connection.startVPNTunnel()
                        DispatchQueue.global(qos: .utility).async { self?.setSystemProxy(enabled: true) }
                    } catch {
                        DispatchQueue.main.async { self?.statusText = "启动失败" }
                    }
                }
            }
        }
    }
    
    private func stop() {
        manager?.connection.stopVPNTunnel()
        DispatchQueue.global(qos: .utility).async { [weak self] in self?.setSystemProxy(enabled: false) }
    }
    
    func refreshStatus() {
        guard let connection = manager?.connection else { return }
        DispatchQueue.main.async {
            switch connection.status {
            case .connected:
                self.isEnabled = true
                self.statusText = "✅ 正在运行"
            case .connecting:
                self.statusText = "🔄 正在连接..."
            case .disconnected:
                self.isEnabled = false
                self.statusText = "已停止"
            case .invalid:
                self.statusText = "配置无效"
            default:
                self.statusText = "状态码: \(connection.status.rawValue)"
            }
        }
    }
}
