import AppKit
import CryptoKit

struct RemoteFileItem: Identifiable {
    let id: String
    let name: String
    let size: Int64
    init?(_ value: [String: Any]) {
        guard let id = value["id"] as? String, id.count == 64, let name = value["name"] as? String else { return nil }
        self.id = id; self.name = name; size = (value["size"] as? NSNumber)?.int64Value ?? -1
    }
}

@MainActor final class RemoteFilesClient {
    private unowned let manager: RemoteManager
    private let limit: Int64 = 2 * 1024 * 1024 * 1024
    private class Transfer {
        let id: String; let name: String; let url: URL; let outgoing: Bool
        var size: Int64 = 0; var hash = ""; var offset: Int64 = 0; var next: Int64 = 0
        var handle: FileHandle?; var partial: URL?; var destination: URL?
        var last = Date(); var started = Date(); var finishing = false
        var fileID = ""; var target = "downloads"
        init(id: String = UUID().uuidString, name: String, url: URL, outgoing: Bool) { self.id = id; self.name = name; self.url = url; self.outgoing = outgoing }
    }
    private var transfers: [String: Transfer] = [:]
    private var completed: [String: String] = [:]
    private var generation = UUID()
    init(manager: RemoteManager) { self.manager = manager }
    nonisolated static func digest(_ url: URL) throws -> (Int64, String) {
        let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
        var hash = SHA256(); var size: Int64 = 0
        while let data = try file.read(upToCount: 65536), !data.isEmpty { size += Int64(data.count); if size > 2 * 1024 * 1024 * 1024 { throw RemoteError.message("单个文件暂时最大支持 2 GiB") }; hash.update(data: data) }
        return (size, hash.finalize().map { String(format: "%02x", $0) }.joined())
    }
    private func update(_ file: Transfer, status: String = "running", detail: String? = nil, paths: [String]? = nil) {
        let prefix = file.outgoing ? "Mac → 手机" : "手机 → Mac"
        let job = Job(id: "remote-" + file.id, title: prefix + " · " + file.name, detail: detail ?? (manager.connected ? manager.route : "等待网络恢复，保留已传进度…"), status: status, progress: file.size > 0 ? Double(file.offset) / Double(file.size) : 0, kind: "transfer", bytesDone: file.offset, bytesTotal: file.size, rate: Double(file.offset) / max(1, Date().timeIntervalSince(file.started)), retryable: false, savedPaths: paths)
        if let i = manager.jobs.firstIndex(where: { $0.id == job.id }) { manager.jobs[i] = job } else { manager.jobs.insert(job, at: 0); if manager.jobs.count > 100 { manager.jobs.removeLast() } }
        manager.onChange?()
    }
    func send(_ urls: [URL], target: String = "downloads") {
        guard manager.connected else { manager.error = "请先连接手机"; return }
        for url in urls {
            guard transfers.count < 2 else { manager.error = "最多同时传输两个文件，请稍后继续添加"; return }
            let file = Transfer(name: url.lastPathComponent, url: url, outgoing: true); file.target = target
            transfers[file.id] = file; update(file, detail: "正在校验文件…")
            let revision = generation
            Task {
                do {
                    let (size, hash) = try await Task.detached(priority: .utility) { try Self.digest(url) }.value
                    guard generation == revision, transfers[file.id] === file else { return }
                    file.size = size; file.hash = hash; file.handle = try FileHandle(forReadingFrom: url); offer(file); update(file)
                } catch { if generation == revision { fail(file, error.localizedDescription) } }
            }
        }
    }
    func download(_ item: RemoteFileItem) {
        guard manager.connected, transfers.count < 2 else { manager.error = "请连接手机，并等待当前文件传输完成"; return }
        let panel = NSOpenPanel(); panel.title = "选择保存文件的文件夹"; panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true; panel.prompt = "保存到这里"
        panel.begin { [weak self] response in
            guard response == .OK, let directory = panel.url else { return }
            Task { @MainActor in self?.download(item, directory: directory) }
        }
    }
    func download(_ item: RemoteFileItem, directory: URL) {
        guard manager.connected, transfers.count < 2 else { return }
        let safe = Self.safeName(item.name)
        let file = Transfer(name: safe, url: directory, outgoing: false); file.fileID = item.id
        transfers[file.id] = file; update(file, detail: "正在准备手机文件…")
        transmit(["type": "file.get", "id": file.id, "file": item.id], file)
    }
    private nonisolated static func safeName(_ name: String) -> String {
        let value = String(name.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || $0 == "/" || $0 == "\\" ? "_" : String($0) }.joined().prefix(180))
        return value.isEmpty || value == "." || value == ".." ? "LinkDesk 文件" : value
    }
    private func transmit(_ json: [String: Any], _ file: Transfer) { file.last = Date(); manager.send(json) }
    private func offer(_ file: Transfer) {
        transmit(["type": "file.offer", "id": file.id, "name": file.name, "size": file.size, "sha256": file.hash, "target": file.target], file)
    }
    private func next(_ file: Transfer) throws {
        if file.offset == file.size { transmit(["type": "file.complete", "id": file.id], file); return }
        guard let handle = file.handle else { throw RemoteWireError.invalid }
        let ceiling = min(file.size, file.offset + 4 * 65536)
        while file.next < ceiling {
            try handle.seek(toOffset: UInt64(file.next))
            guard let data = try handle.read(upToCount: Int(min(65536, ceiling - file.next))), !data.isEmpty else { throw RemoteError.message("源文件已经发生变化，请重新发送") }
            let start = file.next; file.next += Int64(data.count)
            transmit(["type": "file.chunk", "id": file.id, "offset": start, "data": data.base64EncodedString()], file)
        }
    }
    func receive(_ json: [String: Any]) {
        guard let id = json["id"] as? String, UUID(uuidString: id) != nil, let type = json["type"] as? String else { return }
        if let name = completed[id], type == "file.offer" || type == "file.complete" || type == "file.status" { manager.send(["type": "file.done", "id": id, "name": name]); return }
        guard let file = transfers[id] else {
            if type == "file.offer" { manager.send(["type": "file.error", "id": id, "message": "请先在 Mac 选择保存位置"]) }; return
        }
        do {
            file.last = Date()
            switch type {
            case "file.offer":
                guard !file.outgoing, let size = (json["size"] as? NSNumber)?.int64Value, size >= 0, size <= limit,
                      let hash = json["sha256"] as? String, hash.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { throw RemoteWireError.invalid }
                if file.partial == nil {
                    let available = (try file.url.resourceValues(forKeys: [.volumeAvailableCapacityKey])).volumeAvailableCapacity ?? 0
                    guard available > size + 10_485_760 else { throw RemoteError.message("Mac 可用空间不足") }
                    let partial = file.url.appendingPathComponent(".linkdesk-" + id + ".partial")
                    let descriptor = Darwin.open(partial.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
                    guard descriptor >= 0 else { throw RemoteError.message("无法在所选文件夹创建文件") }
                    file.partial = partial; file.handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true); file.size = size; file.hash = hash
                } else { guard file.size == size, file.hash == hash else { throw RemoteWireError.invalid } }
                manager.send(["type": "file.accept", "id": id, "offset": file.offset]); update(file)
            case "file.accept":
                guard file.outgoing, let offset = (json["offset"] as? NSNumber)?.int64Value, offset >= 0, offset <= file.size else { throw RemoteWireError.invalid }
                file.offset = offset; file.next = offset; try next(file); update(file)
            case "file.ack":
                guard file.outgoing, let offset = (json["offset"] as? NSNumber)?.int64Value else { throw RemoteWireError.invalid }
                if offset <= file.next && offset > file.offset { file.offset = offset; update(file); try next(file) }
            case "file.chunk":
                guard !file.outgoing, !file.finishing, let offset = (json["offset"] as? NSNumber)?.int64Value,
                      let encoded = json["data"] as? String, encoded.count <= 100000, let bytes = Data(base64Encoded: encoded), !bytes.isEmpty, bytes.count <= 65536,
                      offset >= 0, offset <= file.size, Int64(bytes.count) <= file.size - offset, let handle = file.handle else { throw RemoteWireError.invalid }
                if offset == file.offset { try handle.write(contentsOf: bytes); file.offset += Int64(bytes.count) }
                else if offset + Int64(bytes.count) > file.offset { throw RemoteWireError.invalid }
                manager.send(["type": "file.ack", "id": id, "offset": file.offset]); update(file)
            case "file.complete":
                guard !file.outgoing, file.offset == file.size, let partial = file.partial else { throw RemoteWireError.invalid }
                if file.finishing { return }; file.finishing = true; try file.handle?.synchronize(); try file.handle?.close(); file.handle = nil
                update(file, detail: "正在核对完整性…")
                let revision = generation
                Task {
                    do {
                        let (size, hash) = try await Task.detached(priority: .utility) { try Self.digest(partial) }.value
                        guard generation == revision, transfers[id] === file else { return }
                        guard size == file.size, hash == file.hash else { throw RemoteError.message("文件校验失败，请重新传输") }
                        var destination: URL?
                        for index in 0..<1000 {
                            let base = file.name as NSString
                            let name = index == 0 ? file.name : base.deletingPathExtension + " (\(index))." + base.pathExtension
                            let candidate = file.url.appendingPathComponent(name)
                            if Darwin.link(partial.path, candidate.path) == 0 { destination = candidate; break }
                            if errno != EEXIST { throw RemoteError.message("无法保存到所选文件夹") }
                        }
                        guard let destination else { throw RemoteError.message("同名文件过多，请更换文件夹") }
                        try? FileManager.default.removeItem(at: partial); file.partial = nil; completed[id] = file.name
                        if completed.count > 100, let key = completed.keys.first { completed.removeValue(forKey: key) }
                        manager.send(["type": "file.done", "id": id, "name": file.name]); update(file, status: "done", detail: "已保存到 " + destination.path, paths: [destination.path]); transfers.removeValue(forKey: id)
                    } catch { if generation == revision { fail(file, error.localizedDescription) } }
                }
            case "file.done":
                guard file.outgoing else { return }; try? file.handle?.close(); file.handle = nil; file.offset = file.size
                update(file, status: "done", detail: "已保存到手机 " + (json["location"] as? String ?? "Download/LinkDesk")); transfers.removeValue(forKey: id); manager.listFiles()
            case "file.missing": if file.outgoing { offer(file) }
            case "file.error": fail(file, json["message"] as? String ?? "文件传输失败", notify: false)
            default: break
            }
        } catch { fail(file, error.localizedDescription) }
    }
    private func fail(_ file: Transfer, _ reason: String, notify: Bool = true) {
        try? file.handle?.close(); file.handle = nil
        if let partial = file.partial { try? FileManager.default.removeItem(at: partial) }
        transfers.removeValue(forKey: file.id); update(file, status: "error", detail: reason)
        if notify { manager.send(["type": "file.error", "id": file.id, "message": "传输已停止，请重新选择文件"]) }
    }
    func resume() {
        for file in transfers.values where !file.finishing {
            if file.outgoing { if !file.hash.isEmpty { offer(file) } }
            else { transmit(["type": "file.get", "id": file.id, "file": file.fileID], file) }
            update(file)
        }
    }
    func tick() {
        for file in Array(transfers.values) where !file.finishing {
            if Date().timeIntervalSince(file.last) > 300 { fail(file, "连接中断超过 5 分钟，请重新传输") }
        }
        if manager.connected, transfers.values.contains(where: { !$0.finishing && Date().timeIntervalSince($0.last) > 8 }) { resume() }
    }
    func stop() { generation = UUID(); for file in Array(transfers.values) { fail(file, "连接已停止", notify: false) }; transfers.removeAll() }
}
