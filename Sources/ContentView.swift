import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 九号 TFT：体检通道 + .ntm 刷主题 + .bin 刷固件，全走 WiFi
struct ContentView: View {
    enum PickedKind { case none, theme, fw }

    @State private var host = "192.168.1.1"

    @State private var kind: PickedKind = .none
    @State private var payload: Data?
    @State private var fileName = ""
    @State private var ntmInfo: MthClient.NtmInfo?

    @State private var showPicker = false
    @State private var busy = false
    @State private var checking = false
    @State private var progress: Double = 0
    @State private var status = "先连车机热点，再点下面体检"
    @State private var linkOK = false
    @State private var log = ""

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    wifiCard
                    pickCard
                    fireButton
                    statusBox
                    if !log.isEmpty { logBox }
                    Spacer(minLength: 8)
                }
                .padding(18)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("九号 TFT")
            .navigationBarTitleDisplayMode(.inline)
        }
        .navigationViewStyle(.stack)
        .sheet(isPresented: $showPicker) {
            DocPicker { url in
                showPicker = false
                handlePick(url)
            }
            .ignoresSafeArea()
        }
    }

    // MARK: - WiFi / 体检

    private var wifiCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: linkOK ? "wifi.circle.fill" : "wifi")
                    .foregroundColor(linkOK ? .green : .secondary)
                TextField("车机地址", text: $host)
                    .keyboardType(.decimalPad)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .font(.system(.body, design: .monospaced))
                Text(":16868 / 16869")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(.secondary)
            }
            HStack {
                Text(linkOK ? "✓ 通道已通，能刷了" : "手机要先连 Ninebot-xxxx 热点")
                    .font(.caption)
                    .foregroundColor(linkOK ? .green : .secondary)
                Spacer()
                Button {
                    checkLink()
                } label: {
                    HStack(spacing: 4) {
                        if checking { ProgressView().scaleEffect(0.8) }
                        Text("体检通道")
                            .font(.subheadline.weight(.medium))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color(.tertiarySystemFill))
                    .cornerRadius(9)
                }
                .disabled(busy || checking)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    // MARK: - 选文件

    private var pickCard: some View {
        Button { showPicker = true } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: kind == .none ? "plus.circle.fill" : (kind == .theme ? "paintpalette.fill" : "memorychip"))
                        .font(.title3)
                        .foregroundColor(kind == .fw ? .red : .accentColor)
                    Text(kind == .none ? "选文件（.ntm 主题 / .bin 固件）" : fileName)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer()
                    if kind != .none {
                        Text("换")
                            .font(.footnote)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color(.tertiarySystemFill))
                            .cornerRadius(8)
                    }
                }
                if let i = ntmInfo, kind == .theme {
                    Text(i.title)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    HStack(spacing: 14) {
                        tag("\(byteStr(i.total))")
                        tag("\(i.w)×\(i.h)")
                        tag(i.slug)
                    }
                    if i.w != 854 || i.h != 480 {
                        Text("⚠︎ 画布不是 854×480，和你屏对不上")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                } else if kind == .fw, let d = payload {
                    HStack(spacing: 14) {
                        tag("固件")
                        tag(byteStr(d.count))
                    }
                    Text("⚠︎ 刷固件会动系统镜像，主题丢了能重传，固件错了要救砖")
                        .font(.caption)
                        .foregroundColor(.orange)
                } else {
                    Text(".ntm 走 16869 刷主题 · .bin 走 16868 刷固件")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground))
            .cornerRadius(14)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 刷写按钮

    private var fireButton: some View {
        Button { run() } label: {
            HStack(spacing: 8) {
                if busy { ProgressView().tint(.white) }
                Text(busy ? "跑着呢…" : (kind == .fw ? "刷固件" : "刷进仪表"))
                    .font(.headline)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(canFire ? (kind == .fw ? Color.red : Color.accentColor) : Color(.systemGray4))
            .foregroundColor(canFire ? .white : .secondary)
            .cornerRadius(14)
        }
        .disabled(!canFire)
    }

    private var canFire: Bool { payload != nil && !busy && !checking && !host.isEmpty }

    private var statusBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: linkOK && !busy ? "checkmark.seal.fill" : (busy ? "arrow.up.circle" : "info.circle"))
                    .foregroundColor(linkOK && !busy ? .green : .secondary)
                Text(status).font(.subheadline)
                Spacer()
                if busy && progress > 0 {
                    Text("\(Int(progress * 100))%")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(.secondary)
                }
            }
            if busy || progress > 0 {
                ProgressView(value: progress)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    private var logBox: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(log)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .id("logEnd")
            }
            .frame(height: 200)
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground))
            .cornerRadius(12)
            .onChange(of: log) { _ in
                withAnimation { proxy.scrollTo("logEnd", anchor: .bottom) }
            }
        }
    }

    private func tag(_ s: String) -> some View {
        Text(s)
            .font(.system(size: 11, design: .monospaced))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color(.tertiarySystemFill))
            .cornerRadius(6)
    }

    // MARK: - 逻辑

    private func say(_ s: String) {
        DispatchQueue.main.async { log += s + "\n" }
    }

    private func handlePick(_ url: URL) {
        do {
            let d = try Data(contentsOf: url)
            fileName = url.lastPathComponent
            payload = d
            progress = 0
            log = ""
            if url.pathExtension.lowercased() == "ntm" {
                let i = try MthClient.parseNtm(d)
                kind = .theme
                ntmInfo = i
                status = "主题已选好，点「刷进仪表」"
                log = "载入 \(fileName)\n\(d.count) 字节 · 画布 \(i.w)×\(i.h) · \(i.slug)\n"
            } else {
                kind = .fw
                ntmInfo = nil
                guard d.count > 1_000_000 else {
                    throw TCPError.refused("太小，不像完整固件包")
                }
                status = "固件已选好，点「刷固件」"
                log = "载入 \(fileName)\n\(d.count) 字节\n"
            }
        } catch {
            kind = .none
            payload = nil
            ntmInfo = nil
            status = "这文件不对"
            log = "✗ \(error.localizedDescription)\n"
        }
    }

    /// 体检：扫 16860-16880，顺带测 16869 是不是 MTH
    private func checkLink() {
        let h = host.trimmingCharacters(in: .whitespaces)
        checking = true
        linkOK = false
        status = "体检中…"
        log = ""
        Task.detached(priority: .userInitiated) {
            let c = MthClient()
            let out = await c.scan(h)
            let ok = out.contains("MTH") || out.contains("开")
            DispatchQueue.main.async {
                log += out + "\n"
                checking = false
                linkOK = ok
                status = ok ? "通道是通的，选文件刷吧" : "通道不通：没连上 Ninebot 热点，或车没通电"
            }
        }
    }

    private func run() {
        guard let data = payload else { return }
        let h = host.trimmingCharacters(in: .whitespaces)
        let isTheme = (kind == .theme)
        busy = true
        linkOK = false
        progress = 0
        status = isTheme ? "连 16869 传主题…" : "连 16868 刷固件…"
        log = ""

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(isTheme ? "up.ntm" : "up.bin")

        Task.detached(priority: .userInitiated) {
            do {
                try data.write(to: tmp, options: .atomic)
                if isTheme {
                    let c = MthClient()
                    c.onLog = { s in say(s) }
                    c.onProgress = { p in
                        DispatchQueue.main.async { progress = p }
                    }
                    try await c.connect(h)
                    c.abort()
                    try await c.upload(path: tmp)
                } else {
                    let c = OtaClient()
                    c.onLog = { s in say(s) }
                    c.onProgress = { p in
                        DispatchQueue.main.async { progress = p }
                    }
                    try await c.flash(path: tmp, host: h)
                }
                DispatchQueue.main.async {
                    progress = 1
                    busy = false
                    linkOK = true
                    status = isTheme ? "✓ 刷好了，抬头看屏" : "✓ 固件刷完，下电锁车 30 秒再上电"
                }
            } catch {
                DispatchQueue.main.async {
                    busy = false
                    status = "没成：\(error.localizedDescription)"
                    log += "✗ \(error)\n"
                }
            }
        }
    }
}

// MARK: - 系统文档选择器（asCopy 拷进沙盒，兼容性最好）
struct DocPicker: UIViewControllerRepresentable {
    var onPick: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
        vc.delegate = context.coordinator
        vc.allowsMultipleSelection = false
        vc.shouldShowFileExtensions = true
        return vc
    }

    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let u = urls.first { onPick(u) }
        }
    }
}
