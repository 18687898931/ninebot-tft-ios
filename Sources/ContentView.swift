import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class Store: ObservableObject {
    @Published var log: String = ""
    @Published var progress: Double = 0
    @Published var busy: Bool = false
    @Published var host: String = "192.168.1.1"
    @Published var status: String = "待连接"

    let ota = OtaClient()
    let mth = MthClient()

    init() {
        ota.onLog = { [weak self] s in self?.append(s) }
        ota.onProgress = { [weak self] p in self?.progress = p }
        mth.onLog = { [weak self] s in self?.append(s) }
        mth.onProgress = { [weak self] p in self?.progress = p }
    }

    func append(_ s: String) {
        log += s + "\n"
        if log.count > 40000 { log = String(log.suffix(30000)) }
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
            VStack(spacing: 12) {
                HStack {
                    Text("仪表地址")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    TextField("192.168.1.1", text: $store.host)
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                }
                .padding(.horizontal)

                if store.progress > 0 && store.progress < 1 {
                    ProgressView(value: store.progress)
                        .padding(.horizontal)
                }

                HStack(spacing: 8) {
                    Button { run { try await store.ota.testConnect(host: store.host) } } label: {
                        Label("测试", systemImage: "bolt.horizontal")
                    }
                    Button { run { let r = await store.mth.scan(store.host); store.append(r) } } label: {
                        Label("扫端口", systemImage: "magnifyingglass")
                    }
                    Button { run { try await listThemes() } } label: {
                        Label("主题", systemImage: "square.grid.2x2")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(store.busy)

                HStack(spacing: 8) {
                    Button { showBinPicker = true } label: {
                        Label("刷固件", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.borderedProminent)

                    Button { showNtmPicker = true } label: {
                        Label("传主题", systemImage: "paintpalette")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                }
                .disabled(store.busy)

                if store.busy {
                    ProgressView().padding(.top, 2)
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        Text(store.log.isEmpty ? "点上面的按钮开始。\n\n刷之前：车通电、手机连 Ninebot 热点、关掉无线局域网助理。" : store.log)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .id("log")
                    }
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal)
                    .onChange(of: store.log) { _ in
                        proxy.scrollTo("log", anchor: .bottom)
                    }
                }

                Text("刷完务必下电锁车 30 秒再上电，别立刻扫端口")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 6)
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
            .fileImporter(isPresented: $showBinPicker,
                          allowedContentTypes: [UTType(filenameExtension: "bin") ?? .data, .data],
                          allowsMultipleSelection: false) { result in
                guard case .success(let urls) = result, let u = urls.first else { return }
                run {
                    let ok = u.startAccessingSecurityScopedResource()
                    defer { if ok { u.stopAccessingSecurityScopedResource() } }
                    try await store.ota.flash(path: u, host: store.host)
                }
            }
            .fileImporter(isPresented: $showNtmPicker,
                          allowedContentTypes: [UTType(filenameExtension: "ntm") ?? .data, .data],
                          allowsMultipleSelection: false) { result in
                guard case .success(let urls) = result, let u = urls.first else { return }
                run {
                    let ok = u.startAccessingSecurityScopedResource()
                    defer { if ok { u.stopAccessingSecurityScopedResource() } }
                    try await store.mth.upload(path: u)
                }
            }
        }
    }

    private func listThemes() async throws {
        try await store.mth.connect(store.host)
        let (active, slots) = try await store.mth.list()
        store.append("当前激活槽 \(active == 255 ? "内置(原厂)" : "\(active)")")
        for s in slots {
            let mark = s.slot == active ? "  ←当前" : ""
            store.append("  槽\(s.slot) \(s.used ? "占用" : "空  ") \(byteStr(s.size)) \(s.title)\(mark)")
        }
    }

    private func run(_ body: @escaping () async throws -> Void) {
        guard !store.busy else { return }
        store.busy = true
        store.progress = 0
        store.status = "运行中"
        Task {
            do {
                try await body()
                store.status = "完成"
            } catch {
                store.append("✗ \(error.localizedDescription)")
                store.status = "出错"
            }
            store.busy = false
        }
    }
}
