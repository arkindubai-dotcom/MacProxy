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
    
    override func startProxy(options: [String : Any]?, completionHandler: @escaping (Error?) -> Void) {
        os_log(.default, log: log, "startProxy called")
        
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
        settings.excludedNetworkRules = [excludeLocal]
        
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
        
        os_log(.default, log: log, "INTERCEPTED %{public}@:%{public}@", endpoint.hostname, endpoint.port)
        
        // Connect DIRECTLY to the target using createTCPConnection (bypasses our proxy).
        // NOTE: SOCKS5 mode doesn't work when Go Server is on the same Mac because
        // the server's outbound connections get re-intercepted by our proxy (loop).
        // When the Go Server runs on a REMOTE machine, switch back to SOCKS5 mode.
        let conn = createTCPConnection(to: endpoint, enableTLS: false, tlsParameters: nil, delegate: nil)
        
        observeConnection(conn, flow: tcpFlow, target: endpoint)
        return true
    }
    
    private func observeConnection(_ conn: NWTCPConnection, flow: NEAppProxyTCPFlow, target: NWHostEndpoint) {
        switch conn.state {
        case .connected:
            os_log(.default, log: log, "CONNECTED %{public}@:%{public}@", target.hostname, target.port)
            // Directly pump data (no SOCKS5 handshake needed)
            flow.open(withLocalEndpoint: nil) { [weak self] error in
                if let error = error {
                    os_log(.error, log: log, "flow open err: %{public}@", error.localizedDescription)
                    conn.cancel(); return
                }
                self?.pumpFlowToConn(flow: flow, conn: conn)
                self?.pumpConnToFlow(conn: conn, flow: flow)
            }
        case .cancelled, .disconnected:
            os_log(.error, log: log, "conn failed %{public}@:%{public}@ state: %{public}d", target.hostname, target.port, conn.state.rawValue)
            flow.closeReadWithError(nil)
            flow.closeWriteWithError(nil)
        default:
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.observeConnection(conn, flow: flow, target: target)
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


