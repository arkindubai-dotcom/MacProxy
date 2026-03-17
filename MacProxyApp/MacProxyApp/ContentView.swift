//
//  ContentView.swift
//  MacProxyApp
//

import SwiftUI

struct ContentView: View {
    @StateObject private var proxyManager = ProxyManager()
    
    var body: some View {
        VStack(spacing: 0) {
            // Header
            VStack {
                HStack(spacing: 15) {
                    Image(systemName: "shield.fill")
                        .resizable()
                        .frame(width: 30, height: 35)
                        .foregroundColor(proxyManager.isEnabled ? .cyan : .gray)
                    
                    VStack(alignment: .leading) {
                        Text("MacProxy")
                            .font(.headline)
                        Text(proxyManager.statusText)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    
                    Spacer()
                    
                    Button(action: {
                        proxyManager.toggle()
                    }) {
                        Text(proxyManager.isEnabled ? "停止" : "启动")
                            .frame(width: 60)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(proxyManager.isEnabled ? .red : .blue)
                }
                .padding()
                
                TextField("服务器地址 (IP:端口)", text: $proxyManager.serverAddress)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal)
                    .padding(.bottom, 10)
            }
            .background(Color(NSColor.windowBackgroundColor))
            
            Divider()
            
            // Tab View for Traffic Logs and Rules
            TabView {
                // Traffic Monitoring
                VStack(spacing: 0) {
                    HStack {
                        Text("实时流量监控")
                            .font(.caption.bold())
                        Spacer()
                        Text(proxyManager.logStatus)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Text("(\(proxyManager.logs.count) 条记录)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .padding(8)
                    .background(Color.secondary.opacity(0.05))
                    
                    List(proxyManager.logs) { log in
                        HStack {
                            Text(log.localTime)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundColor(.secondary)
                                .frame(width: 60, alignment: .leading)
                            
                            Text(log.target)
                                .font(.caption)
                                .lineLimit(1)
                            
                            Spacer()
                            
                            // 显著区分分流标识
                            Text(log.localizedAction)
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(log.action == "Direct" ? Color.green.opacity(0.8) : Color.blue.opacity(0.8))
                                .foregroundColor(.white)
                                .cornerRadius(4)
                            
                            Button(action: {
                                if log.action == "Direct" {
                                    proxyManager.addRule(for: log.target)
                                } else {
                                    proxyManager.removeRule(for: log.target)
                                }
                            }) {
                                Image(systemName: log.action == "Direct" ? "globe" : "text.badge.minus")
                                    .font(.caption)
                            }
                            .buttonStyle(.plain)
                            .help(log.action == "Direct" ? "加入代理列表" : "从代理中移除")
                        }
                        .padding(.vertical, 2)
                    }
                    .listStyle(.inset)
                }
                .tabItem {
                    Label("流量监控", systemImage: "chart.bar.doc.horizontal")
                }
                
                // Rules Editing
                VStack(spacing: 0) {
                    HStack {
                        Text("代理规则 (每行一个域名, 命中则走代理)")
                            .font(.caption.bold())
                        Spacer()
                    }
                    .padding(8)
                    .background(Color.secondary.opacity(0.05))
                    
                    TextEditor(text: $proxyManager.rulesText)
                        .font(.system(.caption, design: .monospaced))
                        .padding(5)
                }
                .tabItem {
                    Label("代理规则", systemImage: "list.bullet.indent")
                }
            }
        }
        .frame(width: 450, height: 600)
        .onAppear {
            proxyManager.refreshStatus()
        }
    }
}

#Preview {
    ContentView()
}
