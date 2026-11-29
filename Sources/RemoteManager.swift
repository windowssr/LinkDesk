import AppKit
import Foundation
import Security
import Combine

struct RemotePair: Codable {
    let server: String
    let id: String
    let token: String
    let key: String
}

enum RemoteStore {
    static func read(_ name: String) -> Data? {
        var value: CFTypeRef?
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "local.linkdesk.remote", kSecAttrAccount as String: name, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        return SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess ? value as? Data : nil
    }
    static func save(_ name: String, _ data: Data?) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "local.linkdesk.remote", kSecAttrAccount as String: name]
        guard let data else { SecItemDelete(query as CFDictionary); return }
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query; item[kSecValueData as String] = data; item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw RemoteError.message("无法保存到钥匙串") }
        } else if status != errSecSuccess { throw RemoteError.message("无法更新钥匙串") }
    }
    static func server(_ text: String) throws -> URL {
        guard var c = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), c.scheme == "https", c.host != nil, c.user == nil, c.password == nil, c.query == nil, c.fragment == nil else { throw RemoteError.message("请输入有效的 HTTPS 转接地址") }
        while c.path.hasSuffix("/") { c.path.removeLast() }
        guard let url = c.url else { throw RemoteError.message("服务器地址无效") }; return url
    }
    static func configure(_ path: String) throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: String], let input = json["serverURL"], let token = json["adminToken"], token.count >= 32 else { throw RemoteError.message("配置文件无效") }
        let server = try server(input).absoluteString
        try save("admin", try JSONSerialization.data(withJSONObject: ["serverURL": server, "adminToken": token]))
    }
}
enum RemoteError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

@MainActor final class RemoteLink {
    let kind: String
    let id = UUID()
    let pair: RemotePair
    weak var manager: RemoteManager?
    private let session = URLSession(configuration: .ephemeral)
    private var socket: URLSessionWebSocketTask?
    private var reader: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    private var queue: [URLSessionWebSocketTask.Message] = []
    private var crypto: RemoteCrypto?
    private var nonce: Data?
    private var relayPeerOnline = false
    private var stopped = false
    private(set) var authenticated = false
    var lastInbound = Date()
    private var lastPingAt = Date.distantPast
    private var pendingPing: Date?
    var readyAt = Date()
    init(kind: String, pair: RemotePair, url: URL, manager: RemoteManager) {
        self.kind = kind; self.pair = pair; self.manager = manager
        var request = URLRequest(url: url, timeoutInterval: 12)
        if kind == "relay" { request.setValue("Bearer " + pair.token, forHTTPHeaderField: "Authorization") }
        let task = session.webSocketTask(with: request); task.maximumMessageSize = 1_048_576; socket = task; task.resume()
        reader = Task { [weak self] in
            while !Task.isCancelled {
                do { let message = try await task.receive(); guard let self, !self.stopped else { return }; try self.receive(message) }
                catch { let e = error as NSError; if let self { RemoteDiagnostics.record(self.kind + " receive error " + e.domain + ":" + String(e.code)); self.close() }; return }
            }
        }
        if kind == "lan" { hello() }
    }
    private func hello() {
        guard nonce == nil, let key = Data(remoteBase64: pair.key) else { return }
        let value = RemoteCrypto.random(); nonce = value; crypto = nil; authenticated = false; lastInbound = Date()
        text(["type": "hello", "role": "mac", "nonce": value.remoteBase64, "proof": RemoteCrypto.macProof(key: key, pair: pair.id, nonce: value.remoteBase64)])
    }
    private func text(_ json: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: json), let string = String(data: data, encoding: .utf8) else { return }; enqueue(.string(string))
    }
    private func enqueue(_ message: URLSessionWebSocketTask.Message) {
        guard !stopped else { return }
        guard queue.count < 24 else { close(); return }; queue.append(message)
        if writer != nil { return }
        writer = Task { [weak self] in
            while let self, !self.stopped, !self.queue.isEmpty {
                let next = self.queue.removeFirst()
                do { try await self.socket?.send(next) } catch { self.close(); return }
            }
            self?.writer = nil
        }
    }
    func send(_ json: [String: Any]) {
        guard let crypto, authenticated || json["type"] as? String == "ready" else { return }
        do { enqueue(.data(try crypto.seal(Data([1]) + JSONSerialization.data(withJSONObject: json)))) } catch { close() }
    }
    private func receive(_ message: URLSessionWebSocketTask.Message) throws {
        switch message {
        case .string(let string):
            guard string.utf8.count < 4096, let data = string.data(using: .utf8), let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw RemoteWireError.invalid }
            if json["type"] as? String == "relay.status", kind == "relay" {
                let was = authenticated
                relayPeerOnline = json["online"] as? Bool == true
                authenticated = false; crypto = nil; nonce = nil; pendingPing = nil; queue.removeAll()
                if was { manager?.linkChanged(self) }
                if relayPeerOnline { hello() }
                return
            }
            guard json["type"] as? String == "hello_reply", let nonce, let echo = json["echo"] as? String, echo == nonce.remoteBase64,
                  let phone = json["nonce"] as? String, let phoneBytes = Data(remoteBase64: phone), let proof = json["proof"] as? String, let key = Data(remoteBase64: pair.key),
                  RemoteCrypto.validPhoneProof(proof, key: key, pair: pair.id, macNonce: echo, phoneNonce: phone) else { throw RemoteWireError.invalid }
            guard crypto == nil else { throw RemoteWireError.replayed }
            crypto = try RemoteCrypto(key: key, pair: pair.id, macNonce: nonce, phoneNonce: phoneBytes, isMac: true)
            send(["type": "ready"])
        case .data(let bytes):
            guard let crypto else { throw RemoteWireError.invalid }
            let plain = try crypto.open(bytes); guard let type = plain.first else { throw RemoteWireError.invalid }
            lastInbound = Date(); pendingPing = nil
            if type == 2 { guard authenticated else { throw RemoteWireError.invalid }; manager?.frame(Data(plain.dropFirst()), from: self); return }
            guard type == 1, let json = try JSONSerialization.jsonObject(with: Data(plain.dropFirst())) as? [String: Any] else { throw RemoteWireError.invalid }
            if !authenticated {
                guard json["type"] as? String == "ready_ack" else { throw RemoteWireError.invalid }; authenticated = true; readyAt = Date(); manager?.linkChanged(self)
            } else { manager?.message(json, from: self) }
        @unknown default: throw RemoteWireError.invalid
        }
    }
    var awaitingAuthentication: Bool { !authenticated && (kind == "lan" || relayPeerOnline) }
    func resumeHeartbeat() { pendingPing = nil; lastPingAt = .distantPast }
    func heartbeat(active: Bool) {
        let now = Date()
        if let pendingPing, now.timeIntervalSince(pendingPing) > (active ? 12 : 35) {
            RemoteDiagnostics.record(kind + " heartbeat timed out"); close(); return
        }
        if authenticated, pendingPing == nil, now.timeIntervalSince(lastPingAt) > (active ? 3 : 25) {
            lastPingAt = now; pendingPing = now; send(["type": "ping", "id": UUID().uuidString])
        }
    }
    func close() {
        guard !stopped else { return }; stopped = true; authenticated = false
        reader?.cancel(); writer?.cancel(); queue.removeAll(); socket?.cancel(with: .goingAway, reason: nil); session.invalidateAndCancel(); manager?.linkClosed(self)
    }
}

@MainActor final class RemoteManager: NSObject, ObservableObject, @preconcurrency NetServiceBrowserDelegate, @preconcurrency NetServiceDelegate {
    @Published var configured = false
    @Published var paired = false
    @Published var connected = false
    @Published var phoneName = "安卓手机"
    @Published var route = "未连接"
    @Published var detail = "安装手机配套 App，扫码配对一次即可连接。"
    @Published var error = ""
    @Published var qr = ""
    @Published var busy = false
    @Published var accessibility = false
    @Published var sharedFiles: [RemoteFileItem] = []
    @Published var jobs: [Job] = []
    var serverURL = ""
    var onChange: (() -> Void)?
    private var admin = ""
    private(set) var pair: RemotePair?
    private var relay: RemoteLink?
    private var lan: RemoteLink?
    private(set) var active: RemoteLink?
    private var browser: NetServiceBrowser?
    private var services: [NetService] = []
    private var lanHint: URL?
    private var nextLANAttempt = Date.distantPast
    private var timer: Timer?
    private var started = false
    private var nextRelayAttempt = Date.distantPast
    private var relayFailures = 0
    private var framesReceived = 0
    private var controlsSent = 0
    private var controlAcks = 0
    private var phoneInForeground = true
    private var phoneBatteryExempt = false
    private var phoneServiceAge = 0
    private var lastStatusWrite = Date.distantPast
    private var lastTick = Date()
    private var qrExpiry: Date?
    private var mirror: RemoteMirrorWindow?
    private var controls: [String: Date] = [:]
    lazy var files = RemoteFilesClient(manager: self)
    var viewing: Bool { mirror?.window?.isVisible == true }
    func start() {
        guard !started else { return }; started = true
        if let data = RemoteStore.read("admin"), let value = (try? JSONSerialization.jsonObject(with: data)) as? [String: String], let url = value["serverURL"], let token = value["adminToken"] { serverURL = url; admin = token; configured = true }
        if let data = RemoteStore.read("pair"), let value = try? JSONDecoder().decode(RemotePair.self, from: data) { pair = value; paired = true; serverURL = value.server; connect() }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
    }
    func stop() {
        started = false; timer?.invalidate(); browser?.stop(); browser = nil; services.removeAll()
        let old = [relay, lan]; relay = nil; lan = nil; active = nil; old.forEach { $0?.close() }; files.stop(); mirror?.close()
    }
    func configure(server: String, token: String) {
        do {
            let url = try RemoteStore.server(server).absoluteString
            guard token.count >= 32 else { throw RemoteError.message("管理密钥至少需要 32 个字符") }
            try RemoteStore.save("admin", try JSONSerialization.data(withJSONObject: ["serverURL": url, "adminToken": token]))
            serverURL = url; admin = token; configured = true; error = ""
        } catch { self.error = error.localizedDescription }
    }
    private func api(_ path: String, token: String, body: [String: Any]? = nil, method: String = "GET") async throws -> [String: Any] {
        let base = try RemoteStore.server(serverURL)
        var request = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: 12); request.httpMethod = method
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body); request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode), data.count < 131072 else { throw RemoteError.message("服务器操作失败，请检查地址、网络与管理密钥") }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
    func createPair() {
        guard !busy, !paired, configured else { return }; busy = true; error = ""
        Task {
            defer { busy = false }
            do {
                let json = try await api("v1/pairs", token: admin, body: ["name": "LinkDesk Mac"], method: "POST")
                guard let id = json["id"] as? String, UUID(uuidString: id) != nil, let token = json["macToken"] as? String, let ticket = json["ticket"] as? String else { throw RemoteWireError.invalid }
                let key = RemoteCrypto.random().remoteBase64
                let value = RemotePair(server: serverURL, id: id, token: token, key: key)
                try RemoteStore.save("pair", JSONEncoder().encode(value)); pair = value; paired = true
                let payload: [String: Any] = ["v": 1, "server": serverURL, "id": id, "ticket": ticket, "key": key]
                qr = "linkdesk-remote://pair?payload=" + (try JSONSerialization.data(withJSONObject: payload)).remoteBase64
                qrExpiry = Date().addingTimeInterval(180); detail = "手机打开 LinkDesk → 扫码配对；连接码 3 分钟内有效。"; connect()
            } catch { self.error = error.localizedDescription }
        }
    }
    func unpair() {
        guard let pair, !busy else { return }; busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await api("v1/pairs/" + pair.id, token: admin.isEmpty ? pair.token : admin, method: "DELETE")
                stop(); try RemoteStore.save("pair", nil); self.pair = nil; paired = false; connected = false; qr = ""; route = "未连接"; sharedFiles = []; start()
            } catch { self.error = "取消配对失败，请恢复网络后重试，原连接仍保留。" }
        }
    }
    private func connect() {
        guard let pair, started else { return }
        connectRelay()
        if browser == nil { let b = NetServiceBrowser(); browser = b; b.delegate = self; b.searchForServices(ofType: "_linkdesk._tcp.", inDomain: "local.") }
        detail = "正在查找已配对手机；请保持手机连接服务开启。"
        _ = pair
    }
    private func connectRelay() {
        guard relay == nil, Date() >= nextRelayAttempt, let pair, started, var c = URLComponents(string: pair.server) else { return }
        c.scheme = "wss"; c.path += "/v1/connect/" + pair.id + "/mac"
        if let url = c.url { relay = RemoteLink(kind: "relay", pair: pair, url: url, manager: self) }
    }
    func linkChanged(_ link: RemoteLink) {
        chooseRoute()
        if link.authenticated { if link.kind == "relay" { relayFailures = 0 }; qr = ""; qrExpiry = nil; error = "" }
    }
    func linkClosed(_ link: RemoteLink) {
        if relay === link { relay = nil; relayFailures += 1; nextRelayAttempt = Date().addingTimeInterval(min(30, pow(2, Double(min(relayFailures, 5))))) }
        if lan === link { lan = nil; nextLANAttempt = Date().addingTimeInterval(5) }
        chooseRoute()
    }
    private func chooseRoute() {
        let candidate: RemoteLink?
        if let lan, lan.authenticated, Date().timeIntervalSince(lan.readyAt) >= 1.2 { candidate = lan }
        else if let relay, relay.authenticated { candidate = relay }
        else { candidate = nil }
        guard active !== candidate else { return }
        let previous = active; active = candidate; connected = candidate != nil
        if let candidate {
            candidate.send(["type": "route"]); candidate.send(["type": "stream", "enabled": viewing]); previous?.send(["type": "stream", "enabled": false])
            RemoteDiagnostics.record("route selected " + candidate.kind)
            route = candidate.kind == "lan" ? "局域网直连" : "服务器转接"
            detail = candidate.kind == "lan" ? "数据直接在手机与 Mac 之间传输，不经过服务器。" : "跨网络已连接，画面与文件经过加密转接。"
            files.resume(); listFiles()
        } else { route = "正在重连"; detail = "请保持手机连接服务开启，网络恢复后会自动重连。" }
        mirror?.refresh(); onChange?()
    }
    private func tick() {
        guard started else { return }
        if Date().timeIntervalSince(lastTick) > 5 { relay?.resumeHeartbeat(); lan?.resumeHeartbeat() }
        lastTick = Date()
        if let expiry = qrExpiry, Date() > expiry { qr = ""; qrExpiry = nil; detail = "连接码已过期；尚未配对时，取消配对后重新生成。" }
        let activeSession = viewing || jobs.contains(where: { $0.status == "running" })
        for link in [relay, lan].compactMap({ $0 }) {
            if link.authenticated { link.heartbeat(active: activeSession) }
            else if link.awaitingAuthentication && Date().timeIntervalSince(link.lastInbound) > 12 { RemoteDiagnostics.record(link.kind + " authentication timed out"); link.close() }
        }
        if Date().timeIntervalSince(lastStatusWrite) > 2 {
            lastStatusWrite = Date()
            RemoteDiagnostics.status(["connected": connected, "route": active?.kind ?? "none", "relayReady": relay?.authenticated == true, "lanReady": lan?.authenticated == true, "accessibility": accessibility, "frames": framesReceived, "phoneForeground": phoneInForeground, "phoneBatteryExempt": phoneBatteryExempt, "phoneServiceAge": phoneServiceAge, "controlsSent": controlsSent, "controlAcks": controlAcks, "updatedAt": Date().timeIntervalSince1970, "bonjourServices": services.count, "pendingControls": controls.count, "runningTransfers": jobs.filter { $0.status == "running" }.count])
        }
        chooseRoute(); if relay == nil { connectRelay() }
        if lan == nil, Date() >= nextLANAttempt {
            if let hint = lanHint, let pair { lan = RemoteLink(kind: "lan", pair: pair, url: hint, manager: self) }
            else { for service in services where service.port > 0 { connectLAN(service); if lan != nil { break } } }
        }
        let expired = controls.filter { Date().timeIntervalSince($0.value) > 8 }
        if !expired.isEmpty { for id in expired.keys { controls.removeValue(forKey: id) }; error = "手机操作没有及时返回，请检查远程操作权限。"; mirror?.refresh() }
        files.tick()
    }
    func send(_ json: [String: Any]) { active?.send(json) }
    func message(_ json: [String: Any], from link: RemoteLink) {
        let type = json["type"] as? String ?? ""
        if type == "status" {
            if let name = json["name"] as? String { phoneName = name }
            accessibility = json["accessibility"] as? Bool == true
            if let visible = json["uiForeground"] as? Bool { phoneInForeground = visible }
            if let exempt = json["batteryExempt"] as? Bool { phoneBatteryExempt = exempt }
            if let age = json["serviceAge"] as? Int { phoneServiceAge = age }
            if json["lanAvailable"] as? Bool == false { lanHint = nil; lan?.close() }
            if let host = json["lanHost"] as? String, let port = json["lanPort"] as? Int, let url = RemoteLANAddress.url(host: host, port: port) {
                if lanHint != url { lanHint = url; nextLANAttempt = .distantPast; RemoteDiagnostics.record("received authenticated LAN endpoint") }
            }
            mirror?.refresh(); return
        }
        #if REMOTE_INTEGRATION_TEST
        if type.hasPrefix("file.") { print("File response:", link.kind, type, "active:", link === active, "offset:", json["offset"] ?? "none") }
        #endif
        guard link === active else { return }
        if type == "control.result" {
            if let id = json["id"] as? String, controls.removeValue(forKey: id) != nil { controlAcks += 1 }
            if json["ok"] as? Bool != true { error = json["message"] as? String ?? "手机未执行操作"; mirror?.refresh() }
        } else if type == "screen.error" { mirror?.showError(json["message"] as? String ?? "暂时无法读取手机画面") }
        else if type == "files.list", let items = json["files"] as? [[String: Any]] { sharedFiles = items.compactMap(RemoteFileItem.init) }
        else if type.hasPrefix("file.") { files.receive(json) }
    }
    func frame(_ bytes: Data, from link: RemoteLink) { if link === active, viewing { framesReceived += 1; mirror?.image(bytes) } }
    func control(_ action: String, fields: [String: Any] = [:]) {
        guard connected, accessibility else { error = "请在手机中启用 LinkDesk 远程操作权限"; mirror?.refresh(); return }
        error = ""
        let id = UUID().uuidString; var json = fields; json["type"] = "control"; json["action"] = action; json["id"] = id
        controlsSent += 1; controls[id] = Date(); send(json)
    }
    func showMirror() {
        guard connected else { error = "手机尚未连接，请先打开手机端连接服务"; return }
        if mirror == nil { mirror = RemoteMirrorWindow(manager: self) }
        mirror?.showWindow(nil); mirror?.window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        send(["type": "stream", "enabled": true]); mirror?.refresh()
    }
    func stopStream() { send(["type": "stream", "enabled": false]) }
    func listFiles() { send(["type": "files.list"]) }
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) { services.append(service); service.delegate = self; service.resolve(withTimeout: 5) }
    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) { services.removeAll { $0 == service } }
    func netServiceDidResolveAddress(_ sender: NetService) { RemoteDiagnostics.record("bonjour service resolved"); connectLAN(sender) }
    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) { RemoteDiagnostics.record("bonjour search failed " + String(errorDict[NetService.errorCode]?.intValue ?? 0)); if !connected { detail = "自动发现暂不可用；仍可通过服务器连接。请检查 macOS 的本地网络权限。" } }
    private func connectLAN(_ service: NetService) {
        guard lan == nil, Date() >= nextLANAttempt, let pair, let txt = service.txtRecordData(), let data = NetService.dictionary(fromTXTRecord: txt)["pair"], String(data: data, encoding: .utf8) == pair.id, service.port > 0 else { return }
        for address in service.addresses ?? [] {
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = address.withUnsafeBytes { bytes -> Int32 in
                guard let ptr = bytes.baseAddress?.assumingMemoryBound(to: sockaddr.self), ptr.pointee.sa_family == sa_family_t(AF_INET) else { return -1 }
                return getnameinfo(ptr, socklen_t(address.count), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            }
            if result == 0, let url = URL(string: "ws://\(String(cString: host)):\(service.port)/linkdesk") { lan = RemoteLink(kind: "lan", pair: pair, url: url, manager: self); return }
        }
    }
    #if REMOTE_INTEGRATION_TEST
    func testConnect(_ value: RemotePair) { pair = value; paired = true; started = true; connectRelay() }
    func testLAN(_ url: URL) { if let pair { lan = RemoteLink(kind: "lan", pair: pair, url: url, manager: self) } }
    func testTick() { tick() }
    var testPendingControls: Int { controls.count }
    #endif

}
