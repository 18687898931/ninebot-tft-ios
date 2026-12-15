import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 全局状态。所有 UI 变更统一回主线程，避免并发隔离问题。
final class Store: ObservableObject {
    @Published var log: String = ""
    @Published var progress: Double = 0
    @Published var busy: Bool = false
    @Published var host: String = "192.168.1.1"
    @Published var status: String = "待连接"

    let ota = OtaClient()
    let mth = MthClient()

    init() {
        ota.onLog = { [weak self] s in self?.pushLog(s) }
        ota.onProgress = { [weak self] p in self?.pushProgress(p) }
        mth.onLog = { [weak self] s in self?.pushLog(s) }
        mth.onProgress = { [weak self] p in self?.pushProgress(p) }
    }

    func pushLog(_ s: String) {
        DispatchQueue.main.async {
            self.log += s + "\n"
            if self.log.count > 40000 {
                self.log = String(self.log.suffix(30000))
            }
        }
    }

    func pushProgress(_ p: Double) {
        DispatchQueue.main.async {
            self.progress = max(0, min(1, p))
        }
    }

    func setBusy(_ b: Bool, _ msg: String? = nil) {
        DispatchQueue.main.async {
            self.busy = b
            if let m = msg { self.status = m }
        }
    }

    func clear() {
        log = ""
        progress = 0
    }
}

struct ContentView: View {
    @StateObject private var store = Store()
    @State private var showBinPicker = false
    @State private var showNtmPicker = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Text("仪表地址")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    TextField("192.168.1.1", text: $store.host)
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                .padding(.horizontal)

                if store.busy {
                    ProgressView(value: store.progress)
                        .padding(.horizontal)
                }

                HStack(spacing: 8) {
                    Button {
                        act { try await store.ota.testConnect(host: store.host) }
                    } label: {
                        Label("测试", systemImage: "bolt.horizontal")
                    }

                    Button {
                        act {
                            let r = await store.mth.scan(store.host)
                            store.pushLog(r)
                        }
                    } label: {
                        Label("扇端口", systemImage: "magnifyingglass")
                    }

                    Button {
                        act { try await listThemes() }
                    } label: {
                        Label("主题", systemImage: "square.grid.2x2")
                    }
                }
                .font(.footnote)
                .buttonStyle(.bordered)
                .disabled(store.busy)

                HStack(spacing: 8) {
                    Button {
                        showNtmPicker = true
                    } label: {
                        Label("传主题 (.ntm)", systemImage: "paintpalette")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)

                    Button {
                        showBinPicker = true
                    } label: {
                        Label("刷固件", systemImage: "arrow.down.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .font(.footnote)
                .disabled(store.busy)

                ScrollViewReader { proxy in
                    ScrollView {
                        Text(store.log.isEmpty
                             ? "① 车通电\n② iPhone 连车机热点 Ninebot-…\n③ 关掉「无线局域网助理」\n④ 点「传主题」选 .ntm"
                             : store.log)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .id("logBottom")
                    }
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal)
                    .onChange(of: store.log) { _ in
                        proxy.scrollTo("logBottom", anchor: .bottom)
                    }
                }

                Text("刷固件后务必下电锁车 30 秒再上电")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 4)
            }
            .padding(.top, 6)
            .navigationTitle("九号 TFT 刷机台")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("清空") { store.clear() }
                        .font(.footnote)
                }
            }
            .fileImporter(isPresented: $showNtmPicker,
                          allowedContentTypes: [UTType.data],
                          allowsMultipleSelection: false) { result in
                guard case .success(let urls) = result, let u = urls.first else { return }
                act {
                    let ok = u.startAccessingSecurityScopedResource()
                    defer { if ok { u.stopAccessingSecurityScopedResource() } }
                    try await store.mth.upload(path: u)
                }
            }
            .fileImporter(isPresented: $showBinPicker,
                          allowedContentTypes: [UTType.data],
                          allowsMultipleSelection: false) { result in
                guard case .success(let urls) = result, let u = urls.first else { return }
                act {
                    let ok = u.startAccessingSecurityScopedResource()
                    defer { if ok { u.stopAccessingSecurityScopedResource() } }
                    try await store.ota.flash(path: u, host: store.host)
                }
            }
        }
    }

    private func listThemes() async throws {
        try await store.mth.connect(store.host)
        let r = try await store.mth.list()
        store.pushLog("当前激活槽 \(r.active == 255 ? "内置(原厂)" : "\(r.active)")")
        for s in r.slots {
            let mark = s.slot == r.active ? "  ←当前" : ""
            store.pushLog("  槽\(s.slot) \(s.used ? "占用" : "空  ") \(byteStr(s.size)) \(s.title)\(mark)")
        }
        store.mth.abort()
    }

    private func act(_ body: @escaping () async throws -> Void) {
        guard !store.busy else { return }
        store.busy = true
        store.progress = 0
        store.status = "运行中"
        Task {
            do {
                try await body()
                store.pushLog("— 完成 —")
                store.setBusy(false, "完成")
            } catch {
                store.pushLog("✗ \(error.localizedDescription)")
                store.setBusy(false, "出错")
            }
        }
    }
}
