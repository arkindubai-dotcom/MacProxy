//
//  ContentView.swift
//  MacProxyApp
//
//  Created by Arkin Wang on 16/3/2026.
//

import SwiftUI

struct ContentView: View {
    @StateObject private var proxyManager = ProxyManager()
    
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "network")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 60, height: 60)
                .foregroundColor(proxyManager.isEnabled ? .green : .gray)
            
            Text("Mac 全局高速代理")
                .font(.headline)
            
            Text(proxyManager.statusText)
                .foregroundColor(.secondary)
            
            Button(action: {
                proxyManager.toggle()
            }) {
                Text(proxyManager.isEnabled ? "停止代理" : "开启全局代理")
                    .padding(.horizontal, 40)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .tint(proxyManager.isEnabled ? .red : .blue)
            
            Divider()
            
            VStack(alignment: .leading, spacing: 10) {
                Label("流量去向: Docker Go 服务器", systemImage: "server.rack")
                Label("传输协议: Yamux (多路复用)", systemImage: "bolt.fill")
                Label("本地入口: 127.0.0.1:1080", systemImage: "door.left.hand.open")
            }
            .font(.caption)
            .padding()
            .background(Color.secondary.opacity(0.1))
            .cornerRadius(8)
        }
        .padding(40)
        .frame(width: 400, height: 450)
        .onAppear {
            proxyManager.refreshStatus()
        }
    }
}


#Preview {
    ContentView()
}
