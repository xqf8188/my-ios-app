import SwiftUI
import Network
import WebKit
import UIKit

// edgeIP-forge iOS 版
// 模块一：CF 多地区优选（手机近似测速 + 脚本命令生成）
// 模块二：中转 / 自建反代部署命令生成
// 网页版：打开 https://edge.weibreeze.com 完整生成器

struct ContentView: View {
    var body: some View {
        TabView {
            SpeedTestView()
                .tabItem { Label("优选测速", systemImage: "bolt.horizontal.circle") }
            RelayView()
                .tabItem { Label("中转部署", systemImage: "arrow.left.arrow.right.circle") }
            WebPageView(urlString: "https://edge.weibreeze.com")
                .ignoresSafeArea(edges: .bottom)
                .tabItem { Label("网页版", systemImage: "safari") }
            NotesView()
                .tabItem { Label("说明", systemImage: "info.circle") }
        }
    }
}

// MARK: - 模块一：优选测速

struct SpeedResult: Identifiable {
    let id = UUID()
    let ip: String
    let port: Int
    let ms: Double
}

struct SpeedTestView: View {
    @State private var domain = ""
    @State private var isp = "电信"
    @State private var sampleCount = 200
    @State private var showCount = 20
    @State private var running = false
    @State private var progress = ""
    @State private var results: [SpeedResult] = []
    @State private var copied = false

    let isps = ["电信", "联通", "移动", "其它"]

    var scriptCommand: String {
        let d = domain.trimmingCharacters(in: .whitespaces)
        var cmd = "curl -fsSL https://edge.weibreeze.com/cf-best.py -o cf-best.py && python3 cf-best.py --domain '\(d.isEmpty ? "tunnel.example.com" : d)'"
        if isp != "电信" { cmd += " --isp \(isp)" }
        return cmd
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("参数") {
                    TextField("隧道域名（必填）", text: $domain)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Picker("运营商标签", selection: $isp) {
                        ForEach(isps, id: \.self) { Text($0) }
                    }
                    Stepper("抽样个数：\(sampleCount)", value: $sampleCount, in: 50...600, step: 50)
                    Stepper("显示前几个：\(showCount)", value: $showCount, in: 5...50, step: 5)
                }
                Section("手机一键测速（近似版）") {
                    Text("先关掉 Surge 等代理再测。近似耗时，分不了地区；要准结果用下面脚本版。测速时别切后台、别锁屏。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button(running ? "测速中…" : "开始测速") {
                        Task { await runTest() }
                    }
                    .disabled(running)
                    if !progress.isEmpty {
                        Text(progress).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if !results.isEmpty {
                    Section("结果（按延迟排名，地址换成优选 IP，SNI / Host 保持隧道域名）") {
                        ForEach(results) { r in
                            HStack {
                                Text("\(r.ip):\(r.port)").font(.system(.body, design: .monospaced))
                                Spacer()
                                Text("\(Int(r.ms)) ms").foregroundStyle(.secondary)
                            }
                        }
                        Button(copied ? "已复制" : "复制全部结果") {
                            UIPasteboard.general.string = results.map { "\($0.ip):\($0.port)" }.joined(separator: "\n")
                            copied = true
                        }
                    }
                }
                Section("脚本版（完整版，电脑或 a-Shell mini 运行）") {
                    Text(scriptCommand)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                    Button("复制脚本命令") {
                        UIPasteboard.general.string = scriptCommand
                    }
                }
            }
            .navigationTitle("CF 多地区优选")
        }
    }

    func runTest() async {
        running = true
        copied = false
        results = []
        let ips = CFRanges.sample(count: sampleCount)
        var found: [SpeedResult] = []
        var done = 0
        let batchSize = 20
        var index = 0
        while index < ips.count {
            let batch = Array(ips[index..<min(index + batchSize, ips.count)])
            let batchResults = await withTaskGroup(of: SpeedResult?.self) { group in
                for ip in batch {
                    group.addTask {
                        if let ms = await TCPProbe.measure(ip: ip, port: 443) {
                            return SpeedResult(ip: ip, port: 443, ms: ms)
                        }
                        return nil
                    }
                }
                var out: [SpeedResult] = []
                for await r in group {
                    if let r { out.append(r) }
                }
                return out
            }
            found.append(contentsOf: batchResults)
            done += batch.count
            progress = "已测 \(done)/\(ips.count)，连通 \(found.count) 个"
            index += batchSize
        }
        results = Array(found.sorted { $0.ms < $1.ms }.prefix(showCount))
        progress = results.isEmpty ? "没有连通的结果，确认已关代理后重试" : "完成，连通 \(found.count) 个，显示最快 \(results.count) 个"
        running = false
    }
}

enum CFRanges {
    // Cloudflare 官方 IPv4 段
    static let cidrs: [(String, Int)] = [
        ("173.245.48.0", 20), ("103.21.244.0", 22), ("103.22.200.0", 22),
        ("103.31.4.0", 22), ("141.101.64.0", 18), ("108.162.192.0", 18),
        ("190.93.240.0", 20), ("188.114.96.0", 20), ("197.234.240.0", 22),
        ("198.41.128.0", 17), ("162.158.0.0", 15), ("104.16.0.0", 13),
        ("104.24.0.0", 14), ("172.64.0.0", 13), ("131.0.72.0", 22)
    ]

    static func sample(count: Int) -> [String] {
        var set = Set<String>()
        while set.count < count {
            let (base, prefix) = cidrs.randomElement()!
            let parts = base.split(separator: ".").compactMap { UInt32($0) }
            guard parts.count == 4 else { continue }
            let baseValue = (parts[0] << 24) | (parts[1] << 16) | (parts[2] << 8) | parts[3]
            let hostBits = 32 - prefix
            let offset = UInt32.random(in: 1..<(UInt32(1) << UInt32(hostBits)))
            let value = baseValue + offset
            set.insert("\((value >> 24) & 255).\((value >> 16) & 255).\((value >> 8) & 255).\(value & 255)")
        }
        return Array(set)
    }
}

enum TCPProbe {
    static func measure(ip: String, port: UInt16) async -> Double? {
        await withCheckedContinuation { continuation in
            let connection = NWConnection(host: NWEndpoint.Host(ip),
                                          port: NWEndpoint.Port(rawValue: port)!,
                                          using: .tcp)
            let start = Date()
            let lock = NSLock()
            var finished = false
            func finish(_ value: Double?) {
                lock.lock()
                if finished { lock.unlock(); return }
                finished = true
                lock.unlock()
                connection.cancel()
                continuation.resume(returning: value)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(Date().timeIntervalSince(start) * 1000)
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + 2.5) {
                finish(nil)
            }
        }
    }
}

// MARK: - 模块二：中转 / 自建反代

struct RelayView: View {
    @State private var mode = "reverse"
    @State private var listenPort = "443"
    @State private var target = ""
    @State private var targetPort = "443"
    @State private var proto = "both"

    var deployCommand: String {
        var cmd = "curl -fsSL https://edge.weibreeze.com/relay.sh -o relay.sh && EF_MODE=\(mode) EF_LISTEN=\(listenPort) EF_TARGET=\(target.isEmpty ? "104.16.0.1" : target) EF_TARGET_PORT=\(targetPort)"
        if mode == "relay" { cmd += " EF_PROTOCOL=\(proto)" }
        cmd += " sh relay.sh"
        return cmd
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("模式") {
                    Picker("模式", selection: $mode) {
                        Text("自建反代（入口机 → Cloudflare）").tag("reverse")
                        Text("中转（入口机 → 现有节点）").tag("relay")
                    }
                    .pickerStyle(.inline)
                }
                Section("参数") {
                    HStack {
                        Text("监听端口")
                        Spacer()
                        TextField("443", text: $listenPort)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text(mode == "reverse" ? "目标优选 IP" : "目标节点地址")
                        Spacer()
                        TextField(mode == "reverse" ? "104.16.0.1" : "203.0.113.10", text: $target)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text("目标端口")
                        Spacer()
                        TextField("443", text: $targetPort)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                    if mode == "relay" {
                        Picker("协议", selection: $proto) {
                            Text("TCP + UDP 双开").tag("both")
                            Text("只 TCP").tag("tcp")
                            Text("只 UDP").tag("udp")
                        }
                    }
                    Text("NAT 机监听端口用商家映射端口；防火墙放行监听端口。SSH 密码不进命令，运行时当场输入。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("部署命令（在入口机上运行）") {
                    Text(deployCommand)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                    Button("复制部署命令") {
                        UIPasteboard.general.string = deployCommand
                    }
                }
                Section("卸载") {
                    Text("edgeIP-forge uninstall")
                        .font(.system(.footnote, design: .monospaced))
                    Button("复制卸载命令") {
                        UIPasteboard.general.string = "edgeIP-forge uninstall"
                    }
                    Text("只删本项目装的服务和文件。支持 Debian / Ubuntu / Alpine、amd64 / arm64。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("中转 / 自建反代")
        }
    }
}

// MARK: - 网页版

struct WebPageView: UIViewRepresentable {
    let urlString: String

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView()
        if let url = URL(string: urlString) {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// MARK: - 说明

struct NotesView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("注意") {
                    Text("关代理测速，晚高峰（20–23 点）测最准。")
                    Text("优选 IP 必须是 CF 官方 IP；地址填优选 IP，SNI / Host 填隧道域名。")
                    Text("DMIT 的 IP 不能当优选 IP。")
                    Text("某地区无落点属正常；优选 IP 会失效，变卡就重测。")
                    Text("电信 / 联通 / 移动分开测、分开用。")
                }
                Section("链接") {
                    Link("生成器网页版 edge.weibreeze.com", destination: URL(string: "https://edge.weibreeze.com")!)
                    Link("GitHub 仓库 XWF8188/edgeIP-forge", destination: URL(string: "https://github.com/XWF8188/edgeIP-forge")!)
                }
                Section("关于") {
                    Text("edgeIP-forge：CF 多地区优选 + 中转 / 自建反代。手机测速为近似版，分不了地区；完整版用脚本。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("说明")
        }
    }
}

#Preview {
    ContentView()
}
