import NetworkExtension
import SwiftUI
import Combine

class ProxyManager: ObservableObject {
    @Published var isEnabled = false
    @Published var statusText = "未启动"
    
    private var manager: NETransparentProxyManager?
    private var statusObserver: Any?
    
    init() {
        cleanupAndLoad()
        setupObserver()
    }
    
    deinit {
        if let observer = statusObserver {
            NotificationCenter.default.removeObserver(observer)
        }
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
    
    /// First remove any stale NETunnelProviderManager configs, then load NETransparentProxyManager
    func cleanupAndLoad() {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, error in
            if let managers = managers, !managers.isEmpty {
                print("Found \(managers.count) stale NETunnelProviderManager(s), removing...")
                let group = DispatchGroup()
                for m in managers {
                    group.enter()
                    m.removeFromPreferences { _ in group.leave() }
                }
                group.notify(queue: .main) {
                    print("Stale configs removed. Loading NETransparentProxyManager...")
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
                print("[ERROR] loadAllFromPreferences: \(error)")
                DispatchQueue.main.async {
                    self?.statusText = "加载失败: \(error.localizedDescription)"
                }
                return
            }
            
            let bundleID = "com.narkasa.demo.ProxyExtension"
            print("[INFO] Found \(managers?.count ?? 0) NETransparentProxyManager(s)")
            
            if let existingManager = managers?.first(where: { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == bundleID }) {
                self?.manager = existingManager
                print("[INFO] Using existing manager")
            } else {
                print("[INFO] Creating new NETransparentProxyManager...")
                let newManager = NETransparentProxyManager()
                let config = NETunnelProviderProtocol()
                config.providerBundleIdentifier = bundleID
                config.serverAddress = "1.2.3.4" // Non-loopback placeholder
                config.providerConfiguration = ["mode": "transparent" as NSString]
                
                newManager.protocolConfiguration = config
                newManager.localizedDescription = "MacProxy Transparent Proxy"
                newManager.isEnabled = true
                
                newManager.saveToPreferences { error in
                    if let error = error {
                        print("[ERROR] saveToPreferences: \(error)")
                        DispatchQueue.main.async {
                            self?.statusText = "保存配置失败: \(error.localizedDescription)"
                        }
                    } else {
                        print("[INFO] Config saved. Reloading...")
                        self?.loadManager()
                    }
                }
            }
            self?.refreshStatus()
        }
    }
    
    func toggle() {
        if isEnabled {
            stop()
        } else {
            start()
        }
    }
    
    private func start() {
        guard let manager = manager else { 
            print("[WARN] Manager not ready, reloading...")
            loadManager()
            return 
        }
        
        DispatchQueue.main.async { self.statusText = "正在请求启动..." }
        
        manager.loadFromPreferences { [weak self] error in
            if let error = error {
                print("[ERROR] loadFromPreferences before start: \(error)")
                DispatchQueue.main.async { self?.statusText = "加载配置失败" }
                return
            }
            
            manager.isEnabled = true
            manager.saveToPreferences { error in
                if let error = error {
                    print("[ERROR] saveToPreferences before start: \(error)")
                    DispatchQueue.main.async { self?.statusText = "保存配置失败" }
                    return
                }
                
                manager.loadFromPreferences { error in
                    do {
                        print("[INFO] Starting VPN Tunnel...")
                        try manager.connection.startVPNTunnel()
                    } catch {
                        print("[ERROR] startVPNTunnel: \(error)")
                        DispatchQueue.main.async {
                            self?.statusText = "启动失败: \(error.localizedDescription)"
                        }
                    }
                }
            }
        }
    }
    
    private func stop() {
        DispatchQueue.main.async { self.statusText = "正在停止..." }
        manager?.connection.stopVPNTunnel()
    }
    
    func refreshStatus() {
        guard let connection = manager?.connection else { return }
        
        print("[STATUS] Connection status: \(connection.status.rawValue)")
        
        DispatchQueue.main.async {
            switch connection.status {
            case .connected:
                self.isEnabled = true
                self.statusText = "✅ 正在运行 (已拦截全局流量)"
            case .connecting:
                self.statusText = "🔄 正在连接..."
            case .disconnected:
                self.isEnabled = false
                self.statusText = "已停止"
            case .disconnecting:
                self.isEnabled = false
                self.statusText = "正在断开..."
            case .invalid:
                self.statusText = "配置无效"
            default:
                self.statusText = "状态码: \(connection.status.rawValue)"
            }
        }
    }
}
