import SwiftUI
import Network
import WebKit
import UIKit

// edgeIP-forge iOS 版（只做模块一：CF 多地区优选）
// 界面按网页版 edge.weibreeze.com 格式：黑底 + 亮蓝 Hero + 深灰卡片 + 胶囊勾选
// 运营商标签 / 勾选地区 / 测速端口多选 / 每地区保留行数
// 手机原生测速：抽样 CF 官方 IP × 选中端口测 TCP 延迟，
// 再对最快的一批直连 IP 请求 /cdn-cgi/trace 查落点机房（colo），按地区分组排名。

extension Color {
    init(hex: UInt) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
    static let pageBg = Color(hex: 0x0B0B0D)
    static let cardBg = Color(hex: 0x38383D)
    static let subCardBg = Color(hex: 0x222226)
    static let inputBg = Color(hex: 0x2A2A2E)
    static let heroTop = Color(hex: 0x5CA8FF)
    static let heroBottom = Color(hex: 0x3E8FEF)
    static let primaryBtn = Color(hex: 0xB5D6F5)
    static let primaryBtnText = Color(hex: 0x0F2E4D)
    static let descText = Color(hex: 0xB0B2B8)
    static let helpText = Color(hex: 0x8E8E96)
}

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
        .preferredColorScheme(.dark)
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
    var line: String { ip + ":" + String(port) }
}

// MARK: - 网页版样式组件

struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.cardBg)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.12), lineWidth: 1))
    }
}

struct SubCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.subCardBg)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.08), lineWidth: 1))
    }
}

struct FieldLabel: View {
    let title: String
    let help: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 14)).foregroundStyle(.white)
            Text(help).font(.system(size: 12)).foregroundStyle(Color.helpText)
        }
    }
}

struct PrimaryButton: View {
    let title: String
    var disabled: Bool = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(disabled ? Color.primaryBtnText.opacity(0.45) : Color.primaryBtnText)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(disabled ? Color.primaryBtn.opacity(0.55) : Color.primaryBtn)
                .clipShape(RoundedRectangle(cornerRadius: 11))
        }
        .disabled(disabled)
    }
}

struct Chip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: selected ? "checkmark" : "plus")
                    .font(.system(size: 11, weight: .semibold))
                Text(title).font(.system(size: 13))
            }
            .foregroundStyle(selected ? Color.white : Color.descText)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(selected ? Color.heroBottom.opacity(0.35) : Color.clear)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(selected ? Color.heroTop : Color.white.opacity(0.3), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 优选测速

struct SpeedTestView: View {
    @State private var domain = ""
    @State private var isp = "电信"
    @State private var selectedRegions: Set<String> = Set(allRegions.map { $0.key })
    @State private var selectedPorts: Set<Int> = Set(allPorts)
    @State private var keepPerRegion = 3
    @State private var sampleCount = 120
    @State private var running = false
    @State private var stopRequested = false
    @State private var progress = "还没开始。测速时别切后台、别锁屏。"
    @State private var grouped: [(region: Region, items: [SpeedResult])] = []
    @State private var otherCount = 0
    @State private var copiedAll = false
    @State private var copiedLine = ""

    let isps = ["电信", "联通", "移动", "其它"]

    var sortedPorts: [Int] { allPorts.filter { selectedPorts.contains($0) } }
    var sortedRegionKeys: [String] { allRegions.map { $0.key }.filter { selectedRegions.contains($0) } }
    var trimmedDomain: String { domain.trimmingCharacters(in: .whitespaces) }
    var canGenerate: Bool { !trimmedDomain.isEmpty && !selectedRegions.isEmpty && !selectedPorts.isEmpty }

    func scriptArgs(phone: Bool) -> String {
        var args = "--domain '\(trimmedDomain)' --isp \(isp)"
        if sortedRegionKeys.count != allRegions.count {
            args += " --regions \(sortedRegionKeys.joined(separator: ","))"
        }
        if keepPerRegion != 3 {
            args += " --keep \(keepPerRegion)"
        }
        if sortedPorts.count != allPorts.count {
            args += " --ports \(sortedPorts.map(String.init).joined(separator: ","))"
        }
        if phone {
            args += " --phone"
        }
        return args
    }

    var macCommand: String {
        "curl -fsSL https://edge.weibreeze.com/cf-best.py -o cf-best.py && python3 cf-best.py \(scriptArgs(phone: false))"
    }
    var windowsCommand: String {
        "curl.exe -fsSL https://edge.weibreeze.com/cf-best.py -o cf-best.py; py cf-best.py \(scriptArgs(phone: false))"
    }
    var phoneCommand: String {
        "curl -fsSL https://edge.weibreeze.com/cf-best.py -o cf-best.py\npython3 cf-best.py \(scriptArgs(phone: true))"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                hero
                moduleCard
                resultsSection
                notesCard
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Color.pageBg.ignoresSafeArea())
    }

    var hero: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("CF BEST IP GENERATOR")
                .font(.system(size: 11, weight: .semibold))
                .tracking(2)
                .foregroundStyle(.white.opacity(0.75))
            Text("优选 IP 测速，\n按地区排名")
                .font(.system(size: 30, weight: .heavy))
                .foregroundStyle(.white)
                .lineSpacing(4)
            Text("填参数，复制命令运行即可。含 CF 优选、手机测速、脚本版。")
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.85))
            HStack(spacing: 10) {
                heroStat(value: "8", label: "优选地区")
                heroStat(value: "电信 / 联通 / 移动", label: "分开测分开用")
                heroStat(value: "本地运行", label: "不上传参数")
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [Color.heroTop, Color.heroBottom],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .padding(.top, 8)
    }

    func heroStat(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
            Text(label).font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.18))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    var moduleCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                Text("模块一 · CF 多地区优选")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(.white)
                Text("给隧道节点找快的入口 IP，测完把节点地址换成优选 IP 即可。")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.descText)
            }

            VStack(alignment: .leading, spacing: 8) {
                FieldLabel(title: "隧道域名 必填", help: "隧道绑定的域名，SNI / Host 保持填它。")
                TextField("tunnel.example.com", text: $domain)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .font(.system(size: 15))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 46)
                    .background(Color.inputBg)
                    .clipShape(RoundedRectangle(cornerRadius: 11))
                    .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.white.opacity(0.15), lineWidth: 1))
            }

            VStack(alignment: .leading, spacing: 8) {
                FieldLabel(title: "运营商标签", help: "选当前线路的运营商。")
                HStack(spacing: 8) {
                    ForEach(isps, id: \.self) { item in
                        Chip(title: item, selected: isp == item) { isp = item }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                FieldLabel(title: "勾选地区", help: "某地区可能无落点，属正常。")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 86), alignment: .leading)], alignment: .leading, spacing: 8) {
                    ForEach(allRegions) { region in
                        Chip(title: "\(region.name) \(region.key)",
                             selected: selectedRegions.contains(region.key)) {
                            toggle(region.key, in: &selectedRegions)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                FieldLabel(title: "测速端口（可多选）", help: "默认六个全测；想快点只留 443。节点端口填测出的那个。")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), alignment: .leading)], alignment: .leading, spacing: 8) {
                    ForEach(allPorts, id: \.self) { port in
                        Chip(title: String(port),
                             selected: selectedPorts.contains(port)) {
                            toggle(port, in: &selectedPorts)
                        }
                    }
                }
            }

            HStack {
                FieldLabel(title: "每地区保留行数", help: "一行一个 IP:端口。")
                Spacer()
                Stepper(value: $keepPerRegion, in: 1...10) {
                    Text(String(keepPerRegion))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .fixedSize()
            }

            Divider().overlay(Color.white.opacity(0.12))

            VStack(alignment: .leading, spacing: 6) {
                Text("本地运行命令")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                Text("本地电脑运行（Windows 用 PowerShell，不要用 cmd）。报告存到 cf-best-reports/ 文件夹。")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.helpText)
            }
            commandCard(label: "Mac / Linux", command: macCommand, buttonTitle: "复制 Mac / Linux 版")
            commandCard(label: "Windows PowerShell", command: windowsCommand, buttonTitle: "复制 Windows 版")

            Divider().overlay(Color.white.opacity(0.12))

            VStack(alignment: .leading, spacing: 6) {
                Text("手机一键测速")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                Text("先关掉 Surge 等代理，再点开始。按落点地区分组排名。")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.helpText)
            }
            HStack {
                FieldLabel(title: "抽样 IP 个数", help: "乘选中端口数一起测，共 \(sampleCount * selectedPorts.count) 个组合。")
                Spacer()
                Stepper(value: $sampleCount, in: 40...400, step: 20) {
                    Text(String(sampleCount))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .fixedSize()
            }
            HStack(spacing: 10) {
                PrimaryButton(title: running ? "测速中…" : "开始测速",
                              disabled: running || selectedRegions.isEmpty || selectedPorts.isEmpty) {
                    Task { await runTest() }
                }
                Button {
                    stopRequested = true
                } label: {
                    Text("停止")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(running ? .white : Color.helpText)
                        .frame(width: 84, height: 46)
                        .background(Color.inputBg)
                        .clipShape(RoundedRectangle(cornerRadius: 11))
                        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.white.opacity(0.15), lineWidth: 1))
                }
                .disabled(!running)
            }
            if selectedRegions.isEmpty || selectedPorts.isEmpty {
                Text("至少勾选一个地区和一个端口。")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }
            Text(progress)
                .font(.system(size: 12))
                .foregroundStyle(Color.helpText)

            Divider().overlay(Color.white.opacity(0.12))

            VStack(alignment: .leading, spacing: 6) {
                Text("手机脚本版（完整版，a-Shell mini）")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                Text("和电脑版一样，分地区、有下载测速。装 a-Shell mini，关掉代理，复制下面两行整段粘贴运行，不要拼成一行。")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.helpText)
            }
            commandCard(label: "a-Shell mini（edge.weibreeze.com）", command: phoneCommand, buttonTitle: "复制手机版命令")
        }
    }

    func commandCard(label: String, command: String, buttonTitle: String) -> some View {
        SubCard {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Color.descText)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.08))
                .clipShape(Capsule())
            if canGenerate {
                Text(command)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.9))
                    .textSelection(.enabled)
            } else {
                Text("先填隧道域名并至少勾选一个地区和一个端口，填好这里自动生成命令。")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.helpText)
            }
            PrimaryButton(title: buttonTitle, disabled: !canGenerate) {
                UIPasteboard.general.string = command
            }
        }
    }

    var resultsSection: some View {
        Group {
            if !grouped.isEmpty {
                Card {
                    Text("测速结果（\(isp)）")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("长按 IP:端口可手动选中复制，点右侧按钮复制整行。")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.helpText)
                    ForEach(grouped, id: \.region.key) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            Text("\(group.region.name)（\(isp)）")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color.heroTop)
                            ForEach(group.items) { r in
                                HStack(spacing: 8) {
                                    Text(verbatim: r.line)
                                        .font(.system(size: 15, design: .monospaced))
                                        .foregroundStyle(.white)
                                        .textSelection(.enabled)
                                    Spacer()
                                    Text(verbatim: r.colo + " " + String(Int(r.ms)) + " ms")
                                        .font(.system(size: 13))
                                        .foregroundStyle(Color.descText)
                                    Button {
                                        UIPasteboard.general.string = r.line
                                        copiedLine = r.line
                                    } label: {
                                        Image(systemName: copiedLine == r.line ? "checkmark" : "doc.on.doc")
                                            .font(.system(size: 14))
                                            .foregroundStyle(Color.heroTop)
                                            .frame(width: 34, height: 34)
                                            .background(Color.inputBg)
                                            .clipShape(RoundedRectangle(cornerRadius: 8))
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.subCardBg)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                        }
                    }
                    if otherCount > 0 {
                        Text("另有 \(otherCount) 个结果落在未勾选地区或未识别，已隐藏。某地区无落点属正常。")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.helpText)
                    }
                    PrimaryButton(title: copiedAll ? "已复制全部结果" : "复制全部结果") {
                        UIPasteboard.general.string = copyText()
                        copiedAll = true
                    }
                }
            }
        }
    }

    var notesCard: some View {
        Card {
            Text("注意")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 8) {
                noteLine("关代理测速，晚高峰（20–23 点）测最准。")
                noteLine("优选 IP 必须是 CF 官方 IP；地址填优选 IP，SNI / Host 填隧道域名。")
                noteLine("DMIT 的 IP 不能当优选 IP。")
                noteLine("某地区无落点属正常；优选 IP 会失效，变卡就重测。")
                noteLine("电信 / 联通 / 移动分开测、分开用。")
            }
        }
    }

    func noteLine(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("•").foregroundStyle(Color.heroTop)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Color.descText)
        }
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
                lines.append(r.line)
            }
        }
        return lines.joined(separator: "\n")
    }

    func runTest() async {
        running = true
        stopRequested = false
        copiedAll = false
        copiedLine = ""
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
        while index < combos.count && !stopRequested {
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
        if stopRequested {
            progress = "已停止。初筛 \(done)/\(combos.count)，连通 \(found.count) 个"
            running = false
            return
        }
        if found.isEmpty {
            progress = "全部连接失败，确认已关代理、网络能直连外网后重试"
            running = false
            return
        }
        let candidates = Array(found.sorted { $0.ms < $1.ms }.prefix(80))
        progress = "初筛通过 \(found.count) 个，正在查最快 \(candidates.count) 个的落点地区…"
        let host = trimmedDomain
        var traced: [SpeedResult] = []
        var tIndex = 0
        let tBatch = 10
        while tIndex < candidates.count && !stopRequested {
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
        for region in allRegions where selectedRegions.contains(region.key) {
            let items = traced
                .filter { $0.region == region.key }
                .sorted { $0.ms < $1.ms }
            if !items.isEmpty {
                groups.append((region: region, items: Array(items.prefix(keepPerRegion))))
            }
        }
        grouped = groups
        otherCount = traced.filter { !selectedRegions.contains($0.region) }.count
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
