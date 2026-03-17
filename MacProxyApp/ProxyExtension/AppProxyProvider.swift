//
//  AppProxyProvider.swift
//  ProxyExtension
//
//  Created by Arkin Wang on 16/3/2026.
//

import NetworkExtension
import os.log

private let log = OSLog(subsystem: "com.narkasa.demo.ProxyExtension", category: "proxy")

class AppProxyProvider: NETransparentProxyProvider {
    
    // MARK: - Rules Management
    
    private var proxyRules: [String] = []
    private let configURL: URL? = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.arkin.demo.mcp")?
        .appendingPathComponent(".macproxy_config.json")
    
    private func loadRules() {
        guard let url = configURL, let data = try? Data(contentsOf: url) else { return }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let rules = json["rules"] as? [String] {
            self.proxyRules = rules.map { $0.lowercased().trimmingCharacters(in: .whitespaces) }
                                   .map { $0.hasPrefix("*.") ? String($0.dropFirst(2)) : $0 }
                                   .map { $0.hasPrefix(".") ? String($0.dropFirst(1)) : $0 }
            os_log(.default, log: log, "Loaded %{public}d rules from shared config", self.proxyRules.count)
        }
    }
    
    private func shouldProxy(hostname: String) -> Bool {
        let host = hostname.lowercased()
        for rule in proxyRules {
            if host == rule || host.hasSuffix("." + rule) {
                return true
            }
        }
        return false
    }

    override func startProxy(options: [String : Any]?, completionHandler: @escaping (Error?) -> Void) {
        os_log(.default, log: log, "startProxy called")
        loadRules()
        
        // Polling for rule updates
        Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            self?.loadRules()
        }
        
        let settings = NETransparentProxyNetworkSettings(tunnelRemoteAddress: "1.2.3.4")
        
        let includeAllTCP = NENetworkRule(
            remoteNetwork: nil,
            remotePrefix: 0,
            localNetwork: nil,
            localPrefix: 0,
            protocol: .TCP,
            direction: .outbound
        )
        
        let excludeLocal = NENetworkRule(
            remoteNetwork: NWHostEndpoint(hostname: "127.0.0.0", port: "0"),
            remotePrefix: 8,
            localNetwork: nil,
            localPrefix: 0,
            protocol: .TCP,
            direction: .outbound
        )
        
        settings.includedNetworkRules = [includeAllTCP]
        
        // Build exclusion list: localhost, VPS server, private/LAN ranges, link-local
        func makeExcludeRule(_ host: String, prefix: Int) -> NENetworkRule {
            NENetworkRule(
                remoteNetwork: NWHostEndpoint(hostname: host, port: "0"),
                remotePrefix: prefix,
                localNetwork: nil,
                localPrefix: 0,
                protocol: .TCP,
                direction: .outbound
            )
        }
        
        settings.excludedNetworkRules = [
            makeExcludeRule("127.0.0.0", prefix: 8),       // loopback
            makeExcludeRule("136.109.162.167", prefix: 32), // VPS itself (avoid loop)
            makeExcludeRule("10.0.0.0", prefix: 8),
            makeExcludeRule("172.16.0.0", prefix: 12),
            makeExcludeRule("192.168.0.0", prefix: 16),
            makeExcludeRule("169.254.0.0", prefix: 16),
            makeExcludeRule("::1", prefix: 128),            // IPv6 loopback
        ]
        
        setTunnelNetworkSettings(settings) { error in
            if let error = error {
                os_log(.error, log: log, "Settings FAILED: %{public}@", error.localizedDescription)
            } else {
                os_log(.default, log: log, "Tunnel started OK")
            }
            completionHandler(error)
        }
    }
    
    override func stopProxy(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        os_log(.default, log: log, "stopProxy reason: %{public}d", reason.rawValue)
        completionHandler()
    }
    
    // MARK: - Flow Handling
    
    override func handleNewFlow(_ flow: NEAppProxyFlow) -> Bool {
        guard let tcpFlow = flow as? NEAppProxyTCPFlow,
              let endpoint = tcpFlow.remoteEndpoint as? NWHostEndpoint else {
            return false
        }
        
        let hostname = endpoint.hostname
        if !shouldProxy(hostname: hostname) {
            os_log(.default, log: log, "PASS-THROUGH (Direct): %{public}@:%{public}@", hostname, endpoint.port)
            return false
        }
        
        os_log(.default, log: log, "INTERCEPTED (Proxy): %{public}@:%{public}@", hostname, endpoint.port)
        
        // Connect to local Go Client via SOCKS5
        let socks5Endpoint = NWHostEndpoint(hostname: "127.0.0.1", port: "1080")
        let conn = createTCPConnection(to: socks5Endpoint, enableTLS: false, tlsParameters: nil, delegate: nil)
        
        observeConnection(conn, flow: tcpFlow, target: endpoint)
        return true
    }
    
    private func observeConnection(_ conn: NWTCPConnection, flow: NEAppProxyTCPFlow, target: NWHostEndpoint) {
        switch conn.state {
        case .connected:
            os_log(.default, log: log, "SOCKS5 ready, handshake for %{public}@:%{public}@", target.hostname, target.port)
            performSOCKS5Handshake(flow: flow, conn: conn, target: target)
        case .cancelled, .disconnected:
            os_log(.error, log: log, "SOCKS5 conn failed state: %{public}d", conn.state.rawValue)
            flow.closeReadWithError(nil)
            flow.closeWriteWithError(nil)
        default:
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.observeConnection(conn, flow: flow, target: target)
            }
        }
    }
    
    // MARK: - SOCKS5 Handshake
    
    private func performSOCKS5Handshake(flow: NEAppProxyTCPFlow, conn: NWTCPConnection, target: NWHostEndpoint) {
        conn.write(Data([0x05, 0x01, 0x00])) { error in
            if let error = error {
                os_log(.error, log: log, "S5 init err: %{public}@", error.localizedDescription)
                flow.closeReadWithError(error); return
            }
            conn.readMinimumLength(2, maximumLength: 2) { data, error in
                guard error == nil, let data = data, data.count == 2, data[0] == 0x05, data[1] == 0x00 else {
                    os_log(.error, log: log, "S5 auth fail: %{public}@", String(describing: error))
                    flow.closeReadWithError(nil); conn.cancel(); return
                }
                
                // CONNECT request: [ver=5, cmd=1, rsv=0, atyp=DOMAIN]
                var req = Data([0x05, 0x01, 0x00, 0x03])
                let hostname = target.hostname.data(using: .utf8)!
                req.append(UInt8(hostname.count))
                req.append(hostname)
                let port = UInt16(target.port) ?? 80
                req.append(UInt8(port >> 8))
                req.append(UInt8(port & 0xFF))
                
                conn.write(req) { error in
                    if let error = error {
                        os_log(.error, log: log, "S5 connect err: %{public}@", error.localizedDescription)
                        flow.closeReadWithError(error); conn.cancel(); return
                    }
                    conn.readMinimumLength(10, maximumLength: 10) { [weak self] data, error in
                        guard error == nil, let data = data, data.count >= 2, data[1] == 0x00 else {
                            os_log(.error, log: log, "S5 rejected: %{public}@", String(describing: error))
                            flow.closeReadWithError(nil); conn.cancel(); return
                        }
                        
                        os_log(.default, log: log, "SOCKS5_OK %{public}@:%{public}@", target.hostname, target.port)
                        
                        flow.open(withLocalEndpoint: nil) { error in
                            if let error = error {
                                os_log(.error, log: log, "flow open err: %{public}@", error.localizedDescription)
                                conn.cancel(); return
                            }
                            self?.pumpFlowToConn(flow: flow, conn: conn)
                            self?.pumpConnToFlow(conn: conn, flow: flow)
                        }
                    }
                }
            }
        }
    }
    
    // MARK: - Data Pump
    
    private func pumpFlowToConn(flow: NEAppProxyTCPFlow, conn: NWTCPConnection) {
        flow.readData { [weak self] data, error in
            if let error = error {
                os_log(.error, log: log, "F->C read err: %{public}@", error.localizedDescription)
                conn.cancel(); return
            }
            guard let data = data, !data.isEmpty else {
                os_log(.default, log: log, "F->C EOF")
                return
            }
            os_log(.default, log: log, "F->C %{public}d bytes", data.count)
            conn.write(data) { error in
                if let error = error {
                    os_log(.error, log: log, "F->C write err: %{public}@", error.localizedDescription)
                    flow.closeReadWithError(error); conn.cancel(); return
                }
                self?.pumpFlowToConn(flow: flow, conn: conn)
            }
        }
    }
    
    private func pumpConnToFlow(conn: NWTCPConnection, flow: NEAppProxyTCPFlow) {
        os_log(.default, log: log, "C->F pump start, conn state: %{public}d, hasBetterPath: %{public}d", conn.state.rawValue, conn.hasBetterPath ? 1 : 0)
        conn.readMinimumLength(1, maximumLength: 65536) { [weak self] data, error in
            if let error = error {
                os_log(.error, log: log, "C->F read err: %{public}@", error.localizedDescription)
                flow.closeWriteWithError(error); return
            }
            if let data = data, !data.isEmpty {
                os_log(.default, log: log, "C->F %{public}d bytes", data.count)
                flow.write(data) { error in
                    if let error = error {
                        os_log(.error, log: log, "C->F write err: %{public}@", error.localizedDescription)
                        conn.cancel(); return
                    }
                    self?.pumpConnToFlow(conn: conn, flow: flow)
                }
            } else {
                os_log(.default, log: log, "C->F EOF")
                flow.closeWriteWithError(nil)
            }
        }
    }
}


