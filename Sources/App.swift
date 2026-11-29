import AppKit
import SwiftUI
import UniformTypeIdentifiers
import Combine

let ink = Color(red: 0.12, green: 0.19, blue: 0.21)
let accent = Color(red: 0.04, green: 0.48, blue: 0.42)
let paper = Color(red: 0.97, green: 0.98, blue: 0.975)

struct Phone: Decodable, Identifiable {
    let id: String
    let name: String
    let status: String
    let transport: String
    var connectionLabel: String { transport == "wifi" ? "Wi-Fi" : "USB" }
}
struct WirelessService: Decodable, Identifiable {
    let id: String
    let kind: String
    let endpoint: String
}
struct PairingState: Decodable {
    var status = "idle"
    var detail = "手机和 Mac 连接同一 Wi-Fi"
    var qr: String?
    var expiresAt: Double?
}
struct Peer: Decodable, Identifiable {
    let id: String
    let name: String
    let ip: String
    let model: String
}
struct Job: Decodable, Identifiable {
    let id: String
    let title: String
    let detail: String
    let status: String
    let progress: Double
    let kind: String?
    let bytesDone: Int64?
    let bytesTotal: Int64?
    let rate: Double?
    let retryable: Bool?
    let savedPaths: [String]?
}
struct Offer: Decodable, Identifiable {
    let id: String
    let name: String
    let files: [String]
    let size: Int64
}
struct ServiceState: Decodable {
    var usb: [Phone] = []
    var wireless: [Phone] = []
    var wirelessServices: [WirelessService] = []
    var pairing = PairingState()
    var usbError = ""
    var peers: [Peer] = []
    var offers: [Offer] = []
    var jobs: [Job] = []
    var alias = "LinkDesk"
    var lanReady = false
    var lanError = ""
    var mirroring: [String] = []
    var mirrorSessions: [MirrorSession]?
    var downloadDirectory = ""
}
struct PhoneFile: Decodable, Identifiable {
    let id: String
    let name: String
    let directory: Bool
}
struct MirrorSession: Decodable, Identifiable {
    let id: String
    let pid: Int32
    let pinned: Bool?
}
struct NavigationFeedback {
    let id = UUID()
    var text: String
    var busy = false
    var failed = false
}

@MainActor final class DeskModel: ObservableObject {
    let remote = RemoteManager()
    private var remoteChanges: AnyCancellable?
    @Published var state = ServiceState()
    @Published var tab = 0
    @Published var selectedDevice = ""
    @Published var connectionMode = UserDefaults.standard.integer(forKey: "connectionMode")
    @Published var preparingQR = false
    @Published var recipient = ""
    @Published var files: [PhoneFile] = []
    @Published var phoneFolder = "/sdcard/Download"
    @Published var listing = false
    @Published var message = ""
    @Published var error = ""
    @Published var ready = false
    @Published var browseError = ""
    @Published var transferNotice: Job?
    @Published var transferScrollRequest = 0
    @Published var navigationFeedback: [String: NavigationFeedback] = [:]
    @Published var mirrorPinBusy: Set<String> = []
    private var seenJobStates: [String: String] = [:]
    var service: Process?
    var port = 0
    let token = UUID().uuidString + UUID().uuidString
    var timer: Timer?
    var coordinator: Coordinator?
    var tempFiles: [URL] = []
    var connectedPhones: [Phone] { (state.usb + state.wireless).filter { $0.status == "device" } }
    var preferredPhones: [Phone] { (connectionMode == 1 ? state.wireless : state.usb).filter { $0.status == "device" } }
    var activePhone: Phone? { preferredPhones.first { $0.id == selectedDevice } ?? preferredPhones.first }
    var selectedPhoneID: String { activePhone?.id ?? "" }
    var transferJobs: [Job] { remote.jobs + state.jobs.filter { $0.kind == "transfer" } }
    var runningTransfers: Int { transferJobs.filter { $0.status == "running" }.count }

    func start() {
        remote.onChange = { [weak self] in
            guard let self else { return }
            self.objectWillChange.send()
            if let job = self.remote.jobs.first(where: { $0.status != "running" && self.seenJobStates[$0.id] != $0.status }) {
                self.seenJobStates[job.id] = job.status; self.transferNotice = job
            }
        }
        remoteChanges = remote.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self else { return }; self.objectWillChange.send()
            if self.remote.connected && (self.recipient.isEmpty || self.connectionMode == 2) { self.recipient = "remote:phone" }
            if !self.remote.connected && self.recipient == "remote:phone" { self.recipient = "" }
            NSApp.dockTile.badgeLabel = self.runningTransfers > 0 ? String(self.runningTransfers) : nil
        }
        remote.start()
        guard let resources = Bundle.main.resourceURL else { return }
        let process = Process()
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("LinkDesk")
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent("LinkDesk")
        do {
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = [resources.appendingPathComponent("backend/service.py").path,
                                 "--tools", resources.appendingPathComponent("tools").path,
                                 "--data", support.path, "--downloads", downloads.path]
            process.environment = ProcessInfo.processInfo.environment.merging(["LINKDESK_TOKEN": token, "PYTHONDONTWRITEBYTECODE": "1"]) { _, new in new }
            let pipe = Pipe()
            process.standardOutput = pipe
            let logURL = support.appendingPathComponent("service.log")
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            process.standardError = try FileHandle(forWritingTo: logURL)
            process.terminationHandler = { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.service != nil else { return }
                    self.ready = false
                    self.error = "连接服务已退出，请退出并重新打开 LinkDesk。"
                }
            }
            try process.run()
            service = process
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let data = pipe.fileHandleForReading.availableData
                let port = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Int])?["port"]
                Task { @MainActor in
                    guard let self else { return }
                    guard let port else { self.error = "连接服务启动失败，请查看 service.log。"; return }
                    self.port = port
                    self.ready = true
                    await self.refresh()
                    if self.connectionMode == 1 && self.state.wireless.isEmpty && self.state.pairing.status == "idle" { self.startWirelessQR() }
                    self.timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                        Task { @MainActor in await self?.refresh() }
                    }
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    func request(_ path: String, body: [String: Any]? = nil, query: [URLQueryItem] = [], timeout: TimeInterval = 20) async throws -> Data {
        guard port > 0 else { throw NSError(domain: "LinkDesk", code: 1, userInfo: [NSLocalizedDescriptionKey: "连接服务正在启动…"]) }
        var components = URLComponents(string: "http://127.0.0.1:\(port)\(path)")!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!, timeoutInterval: timeout)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let text = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String ?? "操作失败，请重试。"
            throw NSError(domain: "LinkDesk", code: 2, userInfo: [NSLocalizedDescriptionKey: text])
        }
        return data
    }
    func refresh() async {
        do {
            let next = try JSONDecoder().decode(ServiceState.self, from: await request("/state"))
            let oldID = selectedPhoneID
            let changed = (next.usb + next.wireless).map { $0.id + $0.status } != (state.usb + state.wireless).map { $0.id + $0.status }
            state = next
            coordinator?.mirrorControls?.update(next.mirrorSessions ?? [])
            let newTransfers = next.jobs.filter { $0.kind == "transfer" && seenJobStates[$0.id] == nil }
            let finished = next.jobs.filter { $0.kind == "transfer" && $0.status != "running" && seenJobStates[$0.id] != $0.status }
            for job in next.jobs { seenJobStates[job.id] = job.status }
            if !newTransfers.isEmpty { transferScrollRequest += 1 }
            if let latest = finished.first {
                transferNotice = latest
                if latest.status == "done" {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 8_000_000_000)
                        if transferNotice?.id == latest.id { transferNotice = nil }
                    }
                }
            }
            NSApp.dockTile.badgeLabel = runningTransfers > 0 ? String(runningTransfers) : nil
            if (!state.wirelessServices.isEmpty || !state.wireless.isEmpty) && message.hasPrefix("局域网自动发现暂不可用") { message = "" }
            if connectionMode != 2 && state.usb.isEmpty && state.wireless.contains(where: { $0.status == "device" }) { connectionMode = 1 }
            if !preferredPhones.contains(where: { $0.id == selectedDevice }) { selectedDevice = preferredPhones.first?.id ?? "" }
            if connectionMode != 2 && (recipient.isEmpty || recipient == "adb:" + oldID), let phone = activePhone { recipient = "adb:" + phone.id }
            if recipient.hasPrefix("adb:") && !connectedPhones.contains(where: { "adb:" + $0.id == recipient }) { recipient = "" }
            if changed && tab == 1 { await loadFiles() }
        } catch {
            if service?.isRunning == false { self.error = "连接服务已退出，请重新打开 LinkDesk。" }
        }
    }
    func selectConnectionMode() {
        UserDefaults.standard.set(connectionMode, forKey: "connectionMode")
        selectedDevice = preferredPhones.first?.id ?? ""
        if connectionMode == 2 { recipient = remote.connected ? "remote:phone" : "" }
        else if let phone = activePhone { recipient = "adb:" + phone.id }
        if connectionMode == 1 && state.pairing.status == "idle" && state.wireless.isEmpty { startWirelessQR() }
    }
    func startWirelessQR() {
        guard ready, !preparingQR else { return }
        preparingQR = true
        Task {
            defer { preparingQR = false }
            do { _ = try await request("/wireless/qr", body: [:]); await refresh() }
            catch { self.error = error.localizedDescription }
        }
    }
    func action(_ path: String, _ body: [String: Any], success: String = "") {
        error = ""
        if ["/send-usb", "/pull-usb", "/send-lan", "/jobs/retry"].contains(path) {
            tab = 1
            message = ""
            transferNotice = nil
            transferScrollRequest += 1
        }
        Task {
            do {
                _ = try await request(path, body: body)
                if !success.isEmpty { message = success }
                await refresh()
            } catch { self.error = error.localizedDescription }
        }
    }
    func mirror() {
        if connectionMode == 2 || (activePhone == nil && remote.connected) { remote.showMirror(); return }
        guard !selectedPhoneID.isEmpty else { tab = 0; error = "请先通过 USB 或无线调试连接手机。"; coordinator?.showMain(); return }
        if state.mirroring.contains(selectedPhoneID), let mirror = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "local.linkdesk.mirror" }) {
            mirror.activate(options: [.activateAllWindows])
            return
        }
        action("/mirror", ["device": selectedPhoneID], success: "投屏窗口正在打开。可用鼠标操作，⌘H 返回手机桌面。")
    }
    func navigate(_ action: String, device: String) {
        guard navigationFeedback[device]?.busy != true else { return }
        guard connectedPhones.contains(where: { $0.id == device }) else {
            navigationFeedback[device] = NavigationFeedback(text: "手机已断开", failed: true)
            return
        }
        navigationFeedback[device] = NavigationFeedback(text: "正在操作…", busy: true)
        Task { @MainActor in
            let feedback: NavigationFeedback
            do {
                struct Reply: Decodable { let message: String }
                let reply = try JSONDecoder().decode(Reply.self, from: await request("/navigate", body: ["device": device, "action": action], timeout: 12))
                feedback = NavigationFeedback(text: reply.message)
                if let session = state.mirrorSessions?.first(where: { $0.id == device }) {
                    NSRunningApplication(processIdentifier: session.pid)?.activate(options: [])
                }
            } catch { feedback = NavigationFeedback(text: error.localizedDescription, failed: true) }
            navigationFeedback[device] = feedback
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if navigationFeedback[device]?.id == feedback.id { navigationFeedback.removeValue(forKey: device) }
        }
    }
    func toggleMirrorPin(device: String) {
        guard !mirrorPinBusy.contains(device), let session = state.mirrorSessions?.first(where: { $0.id == device }) else { return }
        let pinned = session.pinned != true
        mirrorPinBusy.insert(device)
        Task { @MainActor in
            do {
                _ = try await request("/mirror/pin", body: ["device": device, "pinned": pinned], timeout: 6)
                await refresh()
                navigationFeedback[device] = NavigationFeedback(text: pinned ? "投屏已置顶" : "已取消置顶")
            } catch {
                navigationFeedback[device] = NavigationFeedback(text: error.localizedDescription, failed: true)
            }
            mirrorPinBusy.remove(device)
            let feedbackID = navigationFeedback[device]?.id
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if navigationFeedback[device]?.id == feedbackID { navigationFeedback.removeValue(forKey: device) }
        }
    }
    func chooseAndSend() {
        let panel = NSOpenPanel()
        panel.title = "选择要发送到手机的文件"
        panel.prompt = "发送"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            Task { @MainActor in self?.coordinator?.showMain(); self?.send(panel.urls) }
        }
    }
    func send(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let target = recipient.isEmpty ? (connectionMode == 2 ? "remote:phone" : (activePhone.map { "adb:" + $0.id } ?? "")) : recipient
        if target == "remote:phone" {
            tab = 1; transferScrollRequest += 1; remote.files.send(urls)
        } else if target.hasPrefix("adb:") {
            action("/send-usb", ["device": String(target.dropFirst(4)), "paths": urls.map(\.path)])
        } else if target.hasPrefix("lan:") {
            action("/send-lan", ["peer": String(target.dropFirst(4)), "paths": urls.map(\.path)])
        } else { error = "请先选择接收设备。无线调试连接后可直接传文件，也可以使用手机上的 LocalSend。" }
    }
    func loadFiles() async {
        guard !selectedPhoneID.isEmpty else { files = []; return }
        listing = true
        browseError = ""
        defer { listing = false }
        let device = selectedPhoneID, folder = phoneFolder
        do {
            struct Response: Decodable { let files: [PhoneFile] }
            let data = try await request("/phone-files", query: [.init(name: "device", value: device), .init(name: "path", value: folder)])
            if folder == phoneFolder && device == selectedPhoneID { files = try JSONDecoder().decode(Response.self, from: data).files }
        } catch { files = []; browseError = error.localizedDescription }
    }
    func pull(_ file: PhoneFile) {
        if file.directory { phoneFolder = file.id; Task { await loadFiles() }; return }
        let panel = NSOpenPanel()
        panel.title = "选择 Mac 保存位置"
        panel.prompt = "保存到这里"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let device = selectedPhoneID
        panel.begin { [weak self] response in
            guard response == .OK, let dest = panel.url else { return }
            Task { @MainActor in self?.coordinator?.showMain(); self?.action("/pull-usb", ["device": device, "path": file.id, "destination": dest.path]) }
        }
    }
    func quit() {
        remote.stop()
        timer?.invalidate()
        let owned = service
        service = nil
        owned?.terminate()
        tempFiles.forEach { try? FileManager.default.removeItem(at: $0) }
    }
}

struct FilledButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold)).padding(.horizontal, 17).padding(.vertical, 10)
            .foregroundStyle(.white).background(accent.opacity(configuration.isPressed ? 0.78 : 1), in: RoundedRectangle(cornerRadius: 10))
            .modifier(ButtonHitArea(cornerRadius: 10, outline: .white))
    }
}
struct QuietButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium)).padding(.horizontal, 13).padding(.vertical, 9)
            .foregroundStyle(ink).background(Color.black.opacity(configuration.isPressed ? 0.08 : 0.045), in: RoundedRectangle(cornerRadius: 9))
            .modifier(ButtonHitArea())
    }
}
struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(22).frame(maxWidth: .infinity, alignment: .leading)
            .background(.white, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.black.opacity(0.055), lineWidth: 1).allowsHitTesting(false))
    }
}

struct MainView: View {
    @ObservedObject var model: DeskModel
    @ObservedObject var scanner: ScannerController
    let names = ["连接手机", "文件互传", "屏幕扫码"]
    let icons = ["iphone.gen3.radiowaves.left.and.right", "arrow.left.arrow.right", "qrcode.viewfinder"]
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 25, weight: .medium)).foregroundStyle(accent)
                    Text("LinkDesk").font(.system(size: 22, weight: .bold, design: .rounded))
                }.padding(.top, 30).padding(.bottom, 38)
                ForEach(0..<3) { index in
                    Button { model.tab = index; if index == 1 { Task { await model.loadFiles() } } } label: {
                        HStack(spacing: 12) {
                            Image(systemName: icons[index]).font(.system(size: 17)).frame(width: 22)
                            Text(names[index]).font(.system(size: 14, weight: model.tab == index ? .semibold : .regular)).lineLimit(1).layoutPriority(1)
                            Spacer(minLength: 0)
                            if index == 1 && model.runningTransfers > 0 {
                                Text(String(model.runningTransfers)).font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                    .frame(minWidth: 18, minHeight: 18).background(accent, in: Capsule())
                            }
                        }.padding(.horizontal, 13).padding(.vertical, 12)
                            .foregroundStyle(model.tab == index ? accent : ink.opacity(0.65))
                            .background(model.tab == index ? accent.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 11))
                            .contentShape(Rectangle())
                    }.buttonStyle(PlainActionButton()).padding(.bottom, 6)
                }
                Spacer()
                HStack(spacing: 7) {
                    Circle().fill(model.activePhone == nil && !model.remote.connected ? Color.gray.opacity(0.5) : accent).frame(width: 7, height: 7)
                    Text(model.remote.connected && model.connectionMode == 2 ? model.remote.route : (model.activePhone.map { $0.connectionLabel + " 已连接" } ?? "等待手机连接")).font(.system(size: 12))
                }.foregroundStyle(.secondary).padding(.bottom, 14)
                Button { model.coordinator?.toggleLauncher() } label: {
                    Label("快捷启动条", systemImage: "rectangle.bottomthird.inset.filled")
                }.buttonStyle(QuietButton())
                Text("随时连接 · 简单一点").font(.system(size: 10)).foregroundStyle(.tertiary).padding(.top, 15).padding(.bottom, 22)
            }.padding(.horizontal, 18).frame(width: 200).background(Color(red: 0.945, green: 0.96, blue: 0.95))
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(names[model.tab]).font(.system(size: 28, weight: .bold))
                            Text([model.connectionMode == 2 ? "局域网优先，跨网络自动转接。" : "插线，或通过 Wi-Fi 轻松连接。", "文件来回，不用绕路。", "把透明框移到二维码上，即可识别。"][model.tab])
                                .font(.system(size: 13)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !model.ready { ProgressView().controlSize(.small) }
                        Button { Task { await model.refresh(); if model.tab == 1 { await model.loadFiles() } } } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(QuietButton()).help("刷新连接状态")
                    }.padding(.bottom, 4).id("page-top")
                    if !model.error.isEmpty {
                        notice(model.error, color: .orange) { model.error = "" }
                    }
                    if !model.message.isEmpty {
                        notice(model.message, color: accent) { model.message = "" }
                    }
                    ForEach(model.state.offers) { offer in
                        Card {
                            VStack(alignment: .leading, spacing: 13) {
                                Label("\(offer.name) 想发送文件", systemImage: "arrow.down.circle.fill").font(.headline).foregroundStyle(accent)
                                Text(offer.files.prefix(4).joined(separator: "、") + (offer.files.count > 4 ? "…" : "")).font(.system(size: 13)).lineLimit(3)
                                Text("\(offer.files.count) 个文件 · \(ByteCountFormatter.string(fromByteCount: offer.size, countStyle: .file)) · 保存到 下载/LinkDesk").font(.caption).foregroundStyle(.secondary)
                                HStack {
                                    Button("接收") { model.action("/offer", ["id": offer.id, "accept": true]) }.buttonStyle(FilledButton())
                                    Button("拒绝") { model.action("/offer", ["id": offer.id, "accept": false]) }.buttonStyle(QuietButton())
                                }
                            }
                        }
                    }
                    if model.tab == 0 { connections }
                    if model.tab == 1 { transfers }
                    if model.tab == 2 { scanPage }
                }.padding(30).frame(maxWidth: .infinity, alignment: .leading)
            }.background(paper)
                .onChange(of: model.transferScrollRequest) { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("page-top", anchor: .top) } }
            }
        }.foregroundStyle(ink).frame(minWidth: 850, minHeight: 610)
            .overlay(alignment: .topTrailing) {
                if let notice = model.transferNotice {
                    TransferToast(job: notice, model: model).padding(18).transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: model.transferNotice?.id)
            .onChange(of: model.selectedDevice) { Task { await model.loadFiles() } }
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: nil) { providers in
                for provider in providers {
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in
                        guard let url else { return }
                        Task { @MainActor in model.tab = 1; model.send([url]) }
                    }
                }
                return true
            }
    }
    func notice(_ text: String, color: Color, close: @escaping () -> Void) -> some View {
        HStack(alignment: .top) {
            Image(systemName: "info.circle.fill").foregroundStyle(color)
            Text(text).font(.system(size: 12)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 10)).frame(width: 26, height: 26).contentShape(Rectangle()) }.buttonStyle(PlainActionButton())
        }.padding(13).background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 11))
    }
    var connections: some View {
        VStack(spacing: 18) {
            Picker("连接方式", selection: $model.connectionMode) {
                Text("USB 数据线").tag(0)
                Text("Wi-Fi 调试").tag(1)
                Text("远程 / 自动").tag(2)
            }.pickerStyle(.segmented).onChange(of: model.connectionMode) { model.selectConnectionMode() }
            if model.connectionMode == 2 { RemoteConnectionCard(remote: model.remote) }
            if model.connectionMode == 1 { WirelessConnectionCard(model: model) }
            if model.connectionMode != 2 && (model.connectionMode == 0 || model.activePhone != nil) {
            Card {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 18) {
                        Image(systemName: "iphone.gen3").font(.system(size: 48, weight: .light)).foregroundStyle(accent)
                            .frame(width: 76, height: 90).background(accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 18))
                        VStack(alignment: .leading, spacing: 8) {
                            Text(model.activePhone?.name ?? "连接你的安卓手机").font(.system(size: 21, weight: .semibold))
                            if model.activePhone != nil {
                                Label("\(model.activePhone!.connectionLabel) 已连接 · 可以开始", systemImage: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(accent)
                            } else {
                                Text(model.state.usb.contains { $0.status == "unauthorized" } ? "请在手机上点“允许 USB 调试”" : "使用支持数据传输的数据线连接 Mac").font(.system(size: 13)).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                    }
                    if model.preferredPhones.count > 1 {
                        Picker("选择手机", selection: $model.selectedDevice) {
                            ForEach(model.preferredPhones) { Text($0.name).tag($0.id) }
                        }
                    }
                    HStack {
                        Button { model.mirror() } label: { Label(model.state.mirroring.contains(model.selectedPhoneID) ? "查看投屏窗口" : "打开\(model.activePhone?.connectionLabel ?? "USB")投屏", systemImage: "play.rectangle") }.buttonStyle(FilledButton())
                        Button { model.tab = 1; Task { await model.loadFiles() } } label: { Label("传文件", systemImage: "arrow.left.arrow.right") }.buttonStyle(QuietButton())
                    }
                    if model.state.mirroring.contains(model.selectedPhoneID) {
                        PhoneNavigationButtons(model: model, device: model.selectedPhoneID)
                        Text("投屏正在运行。可直接拖文件到手机窗口发送；关闭该窗口即可结束投屏。")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
            }
            }
            if model.connectionMode == 0 {
            Card {
                VStack(alignment: .leading, spacing: 17) {
                    Text("首次连接，只需三步").font(.system(size: 15, weight: .semibold))
                    step("1", "用数据线连接手机和 Mac", "需要能传数据的数据线；仅充电的线无法识别手机。")
                    step("2", "在手机中打开 USB 调试", "设置 → 关于手机 → 连点版本号；再到开发者选项开启 USB 调试。")
                    step("3", "在手机弹窗中允许这台电脑", "自己的 Mac 可勾选“始终允许”。以后插线即可使用。")
                }
            }
            }
            if !model.state.usbError.isEmpty { Text(model.state.usbError).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
            if model.connectionMode != 2 { HStack(spacing: 8) {
                Image(systemName: "wifi").foregroundStyle(accent)
                Text("无线调试配对后可直接投屏和传文件；只传文件也可在手机使用 LocalSend。").font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Button("下载 LocalSend ↗") { NSWorkspace.shared.open(URL(string: "https://localsend.org/download")!) }.buttonStyle(TextActionButton())
            }.padding(.horizontal, 3) }
        }
    }
    func step(_ n: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 13) {
            Text(n).font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(accent).frame(width: 26, height: 26).background(accent.opacity(0.08), in: Circle())
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    var transfers: some View {
        VStack(spacing: 18) {
            if !model.transferJobs.isEmpty { TransferQueueView(model: model) }
            if model.remote.paired { RemotePhoneFilesCard(remote: model.remote) }
            Card {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Label("Mac → 手机", systemImage: "arrow.up.right").font(.system(size: 16, weight: .semibold))
                        Spacer()
                        Text("也可以把文件拖进这个窗口").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Picker("接收设备", selection: $model.recipient) {
                        Text("选择设备").tag("")
                        if model.remote.connected { Text("\(model.remote.phoneName) · \(model.remote.route)").tag("remote:phone") }
                        ForEach(model.connectedPhones) { Text("\($0.name) · \($0.connectionLabel)").tag("adb:" + $0.id) }
                        ForEach(model.state.peers) { Text("\($0.name) · Wi-Fi").tag("lan:" + $0.id) }
                    }.pickerStyle(.menu)
                    Button { model.chooseAndSend() } label: { Label("选择文件并发送", systemImage: "plus") }.buttonStyle(FilledButton())
                    Text(model.recipient == "remote:phone" ? "加密发送到手机 Download/LinkDesk，按可用网络自动切换线路。" : model.recipient.hasPrefix("lan:") ? "对方在 LocalSend 中确认后开始发送。" : "发送到手机的 Download 文件夹，自动避免覆盖同名文件。USB 和已配对的无线调试均支持。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            Card {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Label("手机 → Mac", systemImage: "arrow.down.left").font(.system(size: 16, weight: .semibold))
                        Spacer()
                        if model.listing { ProgressView().controlSize(.small) }
                        Button { Task { await model.loadFiles() } } label: { Image(systemName: "arrow.clockwise").frame(width: 28, height: 28).contentShape(Rectangle()) }.buttonStyle(PlainActionButton()).help("刷新手机文件")
                    }
                    if model.activePhone != nil {
                        HStack {
                            Picker("文件夹", selection: $model.phoneFolder) {
                                Text("下载").tag("/sdcard/Download")
                                Text("相机").tag("/sdcard/DCIM")
                                Text("图片").tag("/sdcard/Pictures")
                                Text("文档").tag("/sdcard/Documents")
                                if !["/sdcard/Download", "/sdcard/DCIM", "/sdcard/Pictures", "/sdcard/Documents"].contains(model.phoneFolder) {
                                    Text(model.phoneFolder.replacingOccurrences(of: "/sdcard/", with: "")).tag(model.phoneFolder)
                                }
                            }.onChange(of: model.phoneFolder) { Task { await model.loadFiles() } }
                            if model.phoneFolder.split(separator: "/").count > 2 {
                                Button("上一级") { model.phoneFolder = (model.phoneFolder as NSString).deletingLastPathComponent }.buttonStyle(TextActionButton())
                            }
                        }
                        if !model.browseError.isEmpty { Text(model.browseError).font(.caption).foregroundStyle(.orange) }
                        if model.files.isEmpty && !model.listing {
                            Text("这个文件夹里暂时没有文件。").font(.system(size: 12)).foregroundStyle(.secondary).padding(.vertical, 10)
                        }
                        ForEach(model.files.prefix(60)) { file in
                            HStack(spacing: 10) {
                                Image(systemName: file.directory ? "folder.fill" : "doc").foregroundStyle(file.directory ? accent : .secondary).frame(width: 20)
                                Text(file.name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 8)
                                Button(file.directory ? "打开" : "保存到 Mac") { model.pull(file) }.buttonStyle(TextActionButton()).font(.system(size: 12))
                            }.padding(.vertical, 4)
                        }
                        if model.files.count > 60 { Text("当前显示前 60 项；可进入子文件夹继续浏览。").font(.caption).foregroundStyle(.secondary) }
                    } else {
                        Text("通过 USB 或 Wi-Fi 无线调试连接后，可直接浏览手机文件。也可用 LocalSend 发送到下方的 Mac 名称。").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Divider().padding(.vertical, 3)
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: "wifi").foregroundStyle(accent)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(model.state.lanReady ? "无线接收名称：\(model.state.alias)" : "正在准备无线接收…").font(.system(size: 12, weight: .medium)).textSelection(.enabled)
                            Text("手机和 Mac 连接同一 Wi-Fi，打开 LocalSend 即可发现。接收前会在这里询问你。").font(.system(size: 11)).foregroundStyle(.secondary)
                            if !model.state.lanError.isEmpty { Text(model.state.lanError).font(.caption).foregroundStyle(.orange) }
                        }
                        Spacer()
                        Button("接收文件夹") { NSWorkspace.shared.open(URL(fileURLWithPath: model.state.downloadDirectory.isEmpty ? NSHomeDirectory() + "/Downloads" : model.state.downloadDirectory)) }.buttonStyle(TextActionButton()).font(.system(size: 11))
                    }
                }
            }
        }.task { await model.loadFiles() }
    }
    var scanPage: some View {
        VStack(spacing: 18) {
            Card {
                HStack(spacing: 24) {
                    Image(systemName: "qrcode.viewfinder").font(.system(size: 64, weight: .ultraLight)).foregroundStyle(accent).frame(width: 100, height: 110)
                    VStack(alignment: .leading, spacing: 13) {
                        Text("屏幕上的二维码，直接扫").font(.system(size: 20, weight: .semibold))
                        Text("扫码框的中央取景区透明，拖动顶栏对准二维码。识别在本机完成，不上传截图。").font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button { scanner.open() } label: { Label("打开扫码框", systemImage: "viewfinder") }.buttonStyle(FilledButton())
                            Button("从图片识别") { scanner.chooseImage() }.buttonStyle(QuietButton())
                        }
                    }
                }
            }
            if !scanner.result.isEmpty {
                Card { QRResultView(scanner: scanner, model: model) }
            }
            Card {
                VStack(alignment: .leading, spacing: 17) {
                    step("1", "首次使用允许屏幕录制", "macOS 需要此权限才能读取扫码框内的画面。只在扫码框打开时截图。")
                    step("2", "拖动顶栏移动，拖动四角或边缘缩放", "扫码时窗口置顶，中央透明；选择结果操作后自动收起，点“继续扫码”识别下一个。")
                    step("3", "登录码交给手机应用确认", "可把识别到的二维码图片发到手机，再用对应应用从相册识别。是否支持相册取决于该应用。")
                    Button("打开屏幕录制权限设置 ↗") { scanner.openPermissions() }.buttonStyle(TextActionButton()).font(.system(size: 12))
                }
            }
        }
    }
}

struct QRResultView: View {
    @ObservedObject var scanner: ScannerController
    @ObservedObject var model: DeskModel
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 9) {
                if scanner.result.isEmpty { Image(systemName: "iphone.and.arrow.forward").font(.system(size: 23)) }
                else { SuccessBadge(trigger: scanner.result).frame(width: 25, height: 25) }
                Text(scanner.result.isEmpty ? "交给手机微信" : "识别成功").font(.system(size: 14, weight: .semibold))
            }.foregroundStyle(accent)
            ScrollView { Text(scanner.result.isEmpty ? "已截取取景框内的图像。可在电脑投屏窗口中查看微信识别结果。" : scanner.result).font(.system(size: 13)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 75)
            HStack {
                if !scanner.result.isEmpty {
                    Button("复制内容") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(scanner.result, forType: .string); scanner.status = "已复制"; scanner.close() }.buttonStyle(QuietButton())
                }
                if let url = scanner.webURL { Button("打开链接 ↗") { scanner.close(); NSWorkspace.shared.open(url) }.buttonStyle(QuietButton()) }
                Button("继续扫码") { scanner.open(); scanner.resume() }.buttonStyle(QuietButton())
            }
            if scanner.lastImage != nil {
                Button { scanner.handToWeChat() } label: {
                    HStack {
                        if scanner.handingToWeChat { ProgressView().controlSize(.small) }
                        Label(scanner.handingToWeChat ? "正在交给微信…" : "用手机微信识别", systemImage: "iphone.and.arrow.forward")
                    }
                }.buttonStyle(FilledButton()).disabled(scanner.handingToWeChat)
                Button { scanner.sendImageToPhone() } label: { Label("把二维码图片发到手机", systemImage: "iphone.and.arrow.forward") }.buttonStyle(TextActionButton()).font(.system(size: 12))
            }
            Text(scanner.status).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(4).textSelection(.enabled)
        }
    }
}

final class DragHandle: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
}
struct DragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragHandle { DragHandle() }
    func updateNSView(_ nsView: DragHandle, context: Context) {}
}

struct LauncherView: View {
    @ObservedObject var model: DeskModel
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "circle.grid.2x2.fill").font(.system(size: 12)).foregroundStyle(accent.opacity(0.7)).frame(width: 25, height: 50).overlay(DragArea()).help("拖动快捷启动条")
            launch("扫码", "qrcode.viewfinder") { model.coordinator?.launcherDock?.collapse(); model.coordinator?.scanner.open() }
            launch("投屏", "iphone.gen3") { model.coordinator?.launcherDock?.collapse(); model.mirror() }
            launch("传文件", "arrow.left.arrow.right") { model.coordinator?.launcherDock?.collapse(); model.tab = 1; model.coordinator?.showMain() }
            Divider().frame(height: 24).padding(.horizontal, 4)
            Button { model.coordinator?.launcherDock?.collapse(); model.coordinator?.showMain() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 13)).frame(width: 25, height: 46).contentShape(Rectangle()) }.buttonStyle(PlainActionButton()).help("打开主窗口")
        }.padding(.horizontal, 10).padding(.vertical, 7).foregroundStyle(ink)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 19))
            .overlay(RoundedRectangle(cornerRadius: 19).stroke(.white.opacity(0.8), lineWidth: 1).allowsHitTesting(false))
    }
    func launch(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) { Image(systemName: symbol).font(.system(size: 18)); Text(title).font(.system(size: 10, weight: .medium)) }.frame(width: 56, height: 48).contentShape(Rectangle())
        }.buttonStyle(PlainActionButton())
    }
}

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor final class Coordinator: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = DeskModel()
    let scanner = ScannerController()
    var mainWindow: NSWindow!
    var launcher: NSPanel!
    var launcherDock: LauncherDockController?
    var statusItem: NSStatusItem!
    var mirrorControls: MirrorControlsController?
    private var noticePanel: FloatingPanel?
    private var noticeRevision = UUID()
    private var interfaceReady = false
    private var pendingWidgetAction: LaunchAction?
    private var widgetActionRevision = UUID()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.coordinator = self
        scanner.model = model
        NSApp.setActivationPolicy(.regular)
        let appMenu = NSMenu()
        let appItem = NSMenuItem()
        let submenu = NSMenu()
        submenu.addItem(withTitle: "关于 LinkDesk", action: #selector(about), keyEquivalent: "")
        submenu.addItem(.separator())
        submenu.addItem(withTitle: "显示主窗口", action: #selector(showMain), keyEquivalent: "1")
        submenu.addItem(withTitle: "显示 / 隐藏快捷启动条", action: #selector(toggleLauncher), keyEquivalent: "2")
        submenu.addItem(withTitle: "打开扫码框", action: #selector(openScanner), keyEquivalent: "3")
        submenu.addItem(.separator())
        submenu.addItem(withTitle: "退出 LinkDesk", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for item in submenu.items where item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
        appItem.submenu = submenu
        appMenu.addItem(appItem)
        let edit = NSMenuItem(title: "编辑", action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.submenu = editMenu
        appMenu.addItem(edit)
        NSApp.mainMenu = appMenu

        mainWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 700), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        mainWindow.title = "LinkDesk"
        mainWindow.titlebarAppearsTransparent = true
        mainWindow.backgroundColor = NSColor(paper)
        mainWindow.contentView = ActionHostingView(rootView: MainView(model: model, scanner: scanner).firstClickActions().preferredColorScheme(.light))
        mainWindow.minSize = NSSize(width: 850, height: 640)
        mainWindow.isReleasedWhenClosed = false
        mainWindow.setFrameAutosaveName("LinkDesk.Main")
        mainWindow.center()
        mainWindow.delegate = self

        launcher = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 269, height: 66), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        launcher.title = "LinkDesk 快捷启动条"
        launcher.isOpaque = false
        launcher.backgroundColor = .clear
        launcher.hasShadow = true
        launcher.level = .floating
        launcher.hidesOnDeactivate = false
        launcher.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        launcher.isReleasedWhenClosed = false
        launcherDock = LauncherDockController(panel: launcher, model: model)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "point.3.connected.trianglepath.dotted", accessibilityDescription: "LinkDesk")
        let menu = NSMenu()
        menu.addItem(withTitle: "打开 LinkDesk", action: #selector(showMain), keyEquivalent: "")
        menu.addItem(withTitle: "显示 / 隐藏快捷启动条", action: #selector(toggleLauncher), keyEquivalent: "")
        menu.addItem(withTitle: "屏幕扫码", action: #selector(openScanner), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        for item in menu.items where item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
        statusItem.menu = menu
        mirrorControls = MirrorControlsController(model: model)
        model.start()
        interfaceReady = true
        if (UserDefaults.standard.object(forKey: "launcherVisible") as? Bool) ?? true { launcherDock?.show() }
        if let action = pendingWidgetAction {
            pendingWidgetAction = nil
            performWidgetAction(action)
        }
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let action = urls.compactMap({ LaunchAction(url: $0) }).first else { return }
        if interfaceReady { performWidgetAction(action) }
        else { pendingWidgetAction = action }
    }
    private func performWidgetAction(_ action: LaunchAction) {
        widgetActionRevision = UUID()
        switch action {
        case .scan: scanner.open()
        case .files:
            scanner.close()
            model.tab = 1
            showMain()
        case .main: showMain()
        case .mirror:
            scanner.close()
            mainWindow.orderOut(nil)
            let revision = widgetActionRevision
            Task { @MainActor in
                for _ in 0..<20 {
                    guard widgetActionRevision == revision else { return }
                    if model.remote.connected || (model.ready && model.activePhone != nil) { model.mirror(); return }
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                guard widgetActionRevision == revision else { return }
                showNotice("还没有连接到手机。请从菜单栏打开 LinkDesk，连接后再点投屏。", failed: true)
            }
        }
    }
    @objc func showMain() { mainWindow.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
    func showNotice(_ text: String, failed: Bool = false) {
        if noticePanel == nil {
            let panel = FloatingPanel(contentRect: CGRect(x: 0, y: 0, width: 360, height: 82), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.title = "LinkDesk 提示"
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.level = .floating
            panel.hasShadow = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false
            noticePanel = panel
        }
        noticePanel?.contentView = NSHostingView(rootView:
            HStack(spacing: 11) {
                Image(systemName: failed ? "exclamationmark.circle" : "checkmark.circle")
                    .font(.system(size: 20)).foregroundStyle(failed ? Color.orange : accent)
                Text(text).font(.system(size: 12)).foregroundStyle(ink).lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.padding(16).frame(width: 360, height: 82)
                .background(paper, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(.black.opacity(0.09)))
        )
        if let screen = NSScreen.main?.visibleFrame {
            noticePanel?.setFrameOrigin(CGPoint(x: screen.maxX - 380, y: screen.minY + 110))
        }
        noticeRevision = UUID()
        let revision = noticeRevision
        noticePanel?.orderFrontRegardless()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: failed ? 7_000_000_000 : 4_000_000_000)
            if noticeRevision == revision { noticePanel?.orderOut(nil) }
        }
    }
    @objc func toggleLauncher() {
        if launcher.isVisible { launcherDock?.hide() } else { launcherDock?.show() }
    }
    @objc func openScanner() { scanner.open() }
    @objc func about() {
        let alert = NSAlert()
        alert.messageText = "LinkDesk 0.3 开发版"
        alert.informativeText = "安卓手机的桌面工具箱\nUSB / Wi-Fi 投屏 · 公网远程连接 · 文件互传 · 动态扫码框\n\n投屏：scrcpy 5.0.1（Apache 2.0）\n无线互传：兼容 LocalSend v2 协议\n扫码：Apple Vision / ScreenCaptureKit\n\n本机开发版，尚未公证分发。"
        alert.runModal()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showMain(); return true }
    func applicationWillTerminate(_ notification: Notification) {
        launcherDock?.stop()
        scanner.close()
        mirrorControls?.stop()
        model.quit()
    }
}

#if !SCREENSHOT_EXPORT
@main struct LinkDeskApp {
    @MainActor static func main() {
        if let index = CommandLine.arguments.firstIndex(of: "--configure-remote"), CommandLine.arguments.count > index + 1 {
            do { try RemoteStore.configure(CommandLine.arguments[index + 1]); UserDefaults.standard.set(2, forKey: "connectionMode"); print("Remote server configuration saved to Keychain") } catch { fputs("Remote configuration failed\n", stderr); exit(1) }; return
        }
        if CommandLine.arguments.contains("--capture-frame") { CaptureWorker.run() }
        if CommandLine.arguments.contains("--capture-worker-self-test") {
            do { try CaptureWorker.selfTest() } catch { fputs("Capture self-test failed: \(error)\n", stderr); exit(1) }; return
        }
        if CommandLine.arguments.contains("--self-test") { ScannerController.selfTest(); return }
        if CommandLine.arguments.contains("--navigation-self-test") { NavigationPlacement.selfTest(); return }
        if CommandLine.arguments.contains("--widget-link-self-test") { LaunchAction.selfTest(); return }
        if CommandLine.arguments.contains("--launcher-self-test") { LauncherPlacement.selfTest(); return }
        if CommandLine.arguments.contains("--diagnostics") {
            print("Screen capture permission: \(CGPreflightScreenCaptureAccess())")
            print("Main bundle: \(Bundle.main.bundlePath)")
            print("Bonjour declarations: \(Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") ?? "missing")")
            return
        }
        let delegate = Coordinator()
        let app = NSApplication.shared
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }
}
#endif
