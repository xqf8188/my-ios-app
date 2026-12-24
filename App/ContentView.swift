import SwiftUI
import Network
import WebKit
import UIKit

// edgeIP-forge iOS 版（只做模块一：CF 多地区优选）
// 运营商标签 / 勾选地区 / 测速端口多选 / 每地区保留行数
// 手机原生测速：抽样 CF 官方 IP × 选中端口测 TCP 延迟，
// 再对最快的一批直连 IP 请求 /cdn-cgi/trace 查落点机房（colo），按地区分组排名。

struct ContentView: View {
    var body: some View {
        TabView {
            SpeedTestView()
                .tabItem { Label("优选测速", systemImage: "bolt.horizontal.circle") }
            WebPageView(urlString: "https://edge.weibreeze.com")
                .ignoresSafeArea(edges: .bottom)
                .tabItem { Label("网页版", systemImage: "safari") }
            NotesView()
                .tabItem { Label("说明", systemImage: "info.circle") }
        }
    }
}

// MARK: - 地区与端口定义（与 cf-best.py 一致）

struct Region: Identifiable {
    let key: String
    let name: String
    let colos: [String]
    var id: String { key }
}

let allRegions: [Region] = [
    Region(key: "jp", name: "日本", colos: ["NRT", "KIX"]),
    Region(key: "kr", name: "韩国", colos: ["ICN"]),
    Region(key: "hk", name: "香港", colos: ["HKG"]),
    Region(key: "tw", name: "台湾", colos: ["TPE"]),
    Region(key: "sg", name: "新加坡", colos: ["SIN"]),
    Region(key: "nl", name: "荷兰", colos: ["AMS"]),
    Region(key: "de", name: "德国", colos: ["FRA"]),
    Region(key: "us", name: "美国", colos: ["LAX", "SJC", "SEA", "ORD", "DFW", "IAD", "ATL", "MIA", "EWR", "SFO", "PDX", "PHX", "DEN", "IAH", "BOS", "CLT"])
]

let allPorts = [443, 2053, 2083, 2087, 2096, 8443]

func regionKey(forColo colo: String) -> String {
    for region in allRegions where region.colos.contains(colo) {
        return region.key
    }
    return "other"
}

struct SpeedResult: Identifiable {
    let id = UUID()
    let ip: String
    let port: Int
    let ms: Double
    var colo: String = ""
    var region: String = "other"
}

// MARK: - 优选测速

struct SpeedTestView: View {
    @State private var domain = ""
    @State private var isp = "电信"
    @State private var selectedRegions: Set<String> = Set(allRegions.map { $0.key })
    @State private var selectedPorts: Set<Int> = Set(allPorts)
    @State private var keepPerRegion = 3
    @State private var sampleCount = 120
    @State private var phoneMode = true
    @State private var running = false
    @State private var progress = ""
    @State private var grouped: [(region: Region, items: [SpeedResult])] = []
    @State private var otherCount = 0
    @State private var copied = false

    let isps = ["电信", "联通", "移动", "其它"]

    var sortedPorts: [Int] { allPorts.filter { selectedPorts.contains($0) } }
    var sortedRegionKeys: [String] { allRegions.map { $0.key }.filter { selectedRegions.contains($0) } }

    var scriptCommand: String {
        let d = domain.trimmingCharacters(in: .whitespaces)
        var cmd = "curl -fsSL https://edge.weibreeze.com/cf-best.py -o cf-best.py && python3 cf-best.py --domain '\(d.isEmpty ? "tunnel.example.com" : d)' --isp \(isp)"
        if sortedRegionKeys.count != allRegions.count {
            cmd += " --regions \(sortedRegionKeys.joined(separator: ","))"
        }
        if keepPerRegion != 3 {
            cmd += " --keep \(keepPerRegion)"
        }
        if sortedPorts.count != allPorts.count {
            cmd += " --ports \(sortedPorts.map(String.init).joined(separator: ","))"
        }
        if phoneMode {
            cmd += " --phone"
        }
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
                    VStack(alignment: .leading, spacing: 8) {
                        Text("运营商标签")
                        Picker("运营商标签", selection: $isp) {
                            ForEach(isps, id: \.self) { Text($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    Stepper("每地区保留行数：\(keepPerRegion)", value: $keepPerRegion, in: 1...10)
                    Stepper("抽样 IP 个数：\(sampleCount)", value: $sampleCount, in: 40...400, step: 20)
                }

                Section("勾选地区（可多选）") {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(allRegions) { region in
                            chip(title: region.name, selected: selectedRegions.contains(region.key)) {
                                toggle(region.key, in: &selectedRegions)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("测速端口（可多选）") {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(allPorts, id: \.self) { port in
                            chip(title: String(port), selected: selectedPorts.contains(port)) {
                                toggle(port, in: &selectedPorts)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    Text("共 \(sampleCount) 个 IP × \(selectedPorts.count) 个端口 = \(sampleCount * selectedPorts.count) 个组合。不同端口在运营商处封锁/限速程度可能不同，节点端口填测出的那个，SNI 不变。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("手机一键测速") {
                    Text("先关掉 Surge 等代理再测，晚高峰测最准。测完按落点地区分组排名，地址换成优选 IP、端口换成测出的端口，SNI / Host 保持隧道域名。测速时别切后台、别锁屏。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button(running ? "测速中…" : "开始测速") {
                        Task { await runTest() }
                    }
                    .disabled(running || selectedRegions.isEmpty || selectedPorts.isEmpty)
                    if selectedRegions.isEmpty || selectedPorts.isEmpty {
                        Text("至少勾选一个地区和一个端口。")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    if !progress.isEmpty {
                        Text(progress).font(.footnote).foregroundStyle(.secondary)
                    }
                }

                ForEach(grouped, id: \.region.key) { group in
                    Section("\(group.region.name)（\(isp)）") {
                        ForEach(group.items) { r in
                            HStack {
                                Text("\(r.ip):\(r.port)").font(.system(.body, design: .monospaced))
                                Spacer()
                                Text(r.colo).foregroundStyle(.secondary)
                                Text("\(Int(r.ms)) ms").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !grouped.isEmpty {
                    Section {
                        if otherCount > 0 {
                            Text("另有 \(otherCount) 个结果落在未勾选地区或未识别，已隐藏。某地区无落点属正常。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Button(copied ? "已复制" : "复制全部结果") {
                            UIPasteboard.general.string = copyText()
                            copied = true
                        }
                    }
                }

                Section("脚本版（完整版，电脑或 a-Shell mini 运行）") {
                    Toggle("手机脚本模式（--phone）", isOn: $phoneMode)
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

    func chip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                Text(title)
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(selected ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.08))
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    func toggle<T: Hashable>(_ value: T, in set: inout Set<T>) {
        if set.contains(value) {
            set.remove(value)
        } else {
            set.insert(value)
        }
    }

    func copyText() -> String {
        var lines = ["edgeIP-forge 优选结果（\(isp)）"]
        for group in grouped {
            lines.append("")
            lines.append("[\(group.region.name)]")
            for r in group.items {
                lines.append("\(r.ip):\(r.port)")
            }
        }
        return lines.joined(separator: "\n")
    }

    func runTest() async {
        running = true
        copied = false
        grouped = []
        otherCount = 0
        let ips = CFRanges.sample(count: sampleCount)
        let ports = sortedPorts
        var combos: [(String, Int)] = []
        for ip in ips {
            for port in ports {
                combos.append((ip, port))
            }
        }
        combos.shuffle()
        var found: [SpeedResult] = []
        var done = 0
        let batchSize = 24
        var index = 0
        while index < combos.count {
            let batch = Array(combos[index..<min(index + batchSize, combos.count)])
            let batchResults = await withTaskGroup(of: SpeedResult?.self) { group in
                for (ip, port) in batch {
                    group.addTask {
                        if let ms = await TCPProbe.measure(ip: ip, port: UInt16(port)) {
                            return SpeedResult(ip: ip, port: port, ms: ms)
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
            progress = "延迟初筛 \(done)/\(combos.count)，连通 \(found.count) 个"
            index += batchSize
        }
        if found.isEmpty {
            progress = "全部连接失败，确认已关代理、网络能直连外网后重试"
            running = false
            return
        }
        // 取延迟最低的一批查落点地区
        let candidates = Array(found.sorted { $0.ms < $1.ms }.prefix(80))
        progress = "初筛通过 \(found.count) 个，正在查最快 \(candidates.count) 个的落点地区…"
        let host = domain.trimmingCharacters(in: .whitespaces)
        var traced: [SpeedResult] = []
        var tIndex = 0
        let tBatch = 10
        while tIndex < candidates.count {
            let batch = Array(candidates[tIndex..<min(tIndex + tBatch, candidates.count)])
            let batchResults = await withTaskGroup(of: SpeedResult.self) { group in
                for item in batch {
                    group.addTask {
                        var r = item
                        var colo = await TraceProbe.colo(ip: item.ip, port: UInt16(item.port), host: host.isEmpty ? "www.cloudflare.com" : host)
                        if colo == nil && !host.isEmpty {
                            colo = await TraceProbe.colo(ip: item.ip, port: UInt16(item.port), host: "www.cloudflare.com")
                        }
                        if let colo {
                            r.colo = colo
                            r.region = regionKey(forColo: colo)
                        }
                        return r
                    }
                }
                var out: [SpeedResult] = []
                for await r in group { out.append(r) }
                return out
            }
            traced.append(contentsOf: batchResults)
            tIndex += tBatch
            progress = "查落点 \(min(tIndex, candidates.count))/\(candidates.count)"
        }
        var groups: [(region: Region, items: [SpeedResult])] = []
        var hidden = 0
        for region in allRegions where selectedRegions.contains(region.key) {
            let items = traced
                .filter { $0.region == region.key }
                .sorted { $0.ms < $1.ms }
            if !items.isEmpty {
                groups.append((region: region, items: Array(items.prefix(keepPerRegion))))
            }
        }
        hidden = traced.filter { !selectedRegions.contains($0.region) }.count
        grouped = groups
        otherCount = hidden
        progress = groups.isEmpty
            ? "没有结果落在勾选地区，换个时间或多勾几个地区再测"
            : "完成（\(isp)），\(groups.count) 个地区有结果"
        running = false
    }
}

// MARK: - CF IP 段抽样

enum CFRanges {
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

// MARK: - TCP 延迟探测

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

// MARK: - /cdn-cgi/trace 查落点

enum TraceProbe {
    static func colo(ip: String, port: UInt16, host: String) async -> String? {
        await withCheckedContinuation { continuation in
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, host)
            let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
            let connection = NWConnection(host: NWEndpoint.Host(ip),
                                          port: NWEndpoint.Port(rawValue: port)!,
                                          using: parameters)
            let lock = NSLock()
            var finished = false
            var buffer = Data()
            func finish(_ value: String?) {
                lock.lock()
                if finished { lock.unlock(); return }
                finished = true
                lock.unlock()
                connection.cancel()
                continuation.resume(returning: value)
            }
            func parse(_ data: Data) -> String? {
                guard let text = String(data: data, encoding: .utf8) else { return nil }
                for line in text.split(separator: "\n") {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("colo=") {
                        let code = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                        if code.count == 3 { return code }
                    }
                }
                return nil
            }
            func receive() {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, isComplete, error in
                    if let data, !data.isEmpty {
                        buffer.append(data)
                        if let code = parse(buffer) {
                            finish(code)
                            return
                        }
                    }
                    if isComplete || error != nil {
                        finish(parse(buffer))
                        return
                    }
                    receive()
                }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let request = "GET /cdn-cgi/trace HTTP/1.1\r\nHost: \(host)\r\nUser-Agent: edgeIP-forge-ios\r\nAccept: */*\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(request.utf8), completion: .contentProcessed { error in
                        if error != nil {
                            finish(nil)
                        } else {
                            receive()
                        }
                    })
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                finish(parse(buffer))
            }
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
                    Text("edgeIP-forge：CF 多地区优选。手机测速按落点机房分组；完整版（含下载测速）用脚本。")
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
