import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 只做一件事：把 .ntm 主题文件通过 WiFi 传进仪表（16869 / MTH1）
struct ContentView: View {
    @State private var host = "192.168.1.1"
    @State private var payload: Data?
    @State private var ntmName = ""
    @State private var ntmInfo: MthClient.NtmInfo?
    @State private var showPicker = false
    @State private var busy = false
    @State private var progress: Double = 0
    @State private var status = "选个 .ntm 主题文件"
    @State private var log = ""
    @State private var ok = false

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    hostBar
                    pickCard
                    fireButton
                    statusBox
                    if !log.isEmpty { logBox }
                    Spacer(minLength: 8)
                }
                .padding(18)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("仪表主题")
            .navigationBarTitleDisplayMode(.inline)
        }
        .navigationViewStyle(.stack)
        .fileImporter(isPresented: $showPicker,
                      allowedContentTypes: allowedTypes,
                      allowsMultipleSelection: false) { result in
            handlePick(result)
        }
    }

    // MARK: - 组件

    private var hostBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi")
                .foregroundColor(.secondary)
            TextField("仪表地址", text: $host)
                .keyboardType(.decimalPad)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
                .font(.system(.body, design: .monospaced))
            Text(":16869")
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(.secondary)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    private var pickCard: some View {
        Button {
            showPicker = true
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: payload == nil ? "plus.circle.fill" : "doc.zipper")
                        .font(.title3)
                    Text(payload == nil ? "选主题文件" : ntmName)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer()
                    if payload != nil {
                        Text("换")
                            .font(.footnote)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color(.tertiarySystemFill))
                            .cornerRadius(8)
                    }
                }
                if let i = ntmInfo {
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
                } else {
                    Text("从「文件」里挑 .ntm，只认这个格式")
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

    private var fireButton: some View {
        Button {
            run()
        } label: {
            HStack(spacing: 8) {
                if busy { ProgressView().tint(.white) }
                Text(busy ? "传着呢…" : "刷进仪表")
                    .font(.headline)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(canFire ? Color.accentColor : Color(.systemGray4))
            .foregroundColor(canFire ? .white : .secondary)
            .cornerRadius(14)
        }
        .disabled(!canFire)
    }

    private var canFire: Bool { payload != nil && !busy && !host.isEmpty }

    private var statusBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: ok ? "checkmark.seal.fill" : (busy ? "arrow.up.circle" : "info.circle"))
                    .foregroundColor(ok ? .green : .secondary)
                Text(status)
                    .font(.subheadline)
                Spacer()
                if busy {
                    Text("\(Int(progress * 100))%")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(.secondary)
                }
            }
            if busy || progress > 0 {
                ProgressView(value: progress)
                    .tint(ok ? .green : .accentColor)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    private var logBox: some View {
        ScrollView {
            Text(log)
                .font(.system(size: 11, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .frame(height: 190)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(12)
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

    private var allowedTypes: [UTType] {
        var t: [UTType] = []
        if let n = UTType(filenameExtension: "ntm") { t.append(n) }
        t.append(.data)
        return t
    }

    private func handlePick(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let d = try Data(contentsOf: url)
                let i = try MthClient.parseNtm(d)
                payload = d
                ntmInfo = i
                ntmName = url.lastPathComponent
                ok = false
                progress = 0
                status = "已选好，点下面刷"
                log = "载入 \(url.lastPathComponent)\n\(d.count) 字节 · 画布 \(i.w)×\(i.h) · \(i.slug)\n"
            } catch {
                payload = nil
                ntmInfo = nil
                status = "这文件不对"
                log = "✗ \(error.localizedDescription)\n"
            }
        case .failure(let e):
            status = "没选成：\(e.localizedDescription)"
        }
    }

    private func run() {
        guard let data = payload else { return }
        let h = host.trimmingCharacters(in: .whitespaces)
        busy = true
        ok = false
        progress = 0
        status = "连仪表…"
        log = ""

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("theme.ntm")

        Task.detached(priority: .userInitiated) {
            let c = MthClient()
            c.onLog = { s in
                DispatchQueue.main.async { log += s + "\n" }
            }
            c.onProgress = { p in
                DispatchQueue.main.async { progress = p }
            }
            do {
                try data.write(to: tmp, options: .atomic)
                try await c.connect(h)
                c.abort()
                try await c.upload(path: tmp)
                DispatchQueue.main.async {
                    progress = 1
                    ok = true
                    busy = false
                    status = "刷好了，抬头看屏"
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
