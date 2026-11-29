import SwiftUI
import AppKit

struct TransferQueueView: View {
    @ObservedObject var model: DeskModel
    var jobs: [Job] { model.transferJobs }
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 17) {
                HStack {
                    Label(model.runningTransfers > 0 ? "正在传输 · \(model.runningTransfers) 项" : "传输记录", systemImage: "arrow.up.arrow.down.circle")
                        .font(.system(size: 16, weight: .semibold))
                    Spacer()
                    if jobs.contains(where: { $0.status != "running" }) {
                        Button("清除已结束") { model.remote.jobs.removeAll { $0.status != "running" }; model.action("/jobs/clear", [:]); model.transferNotice = nil }.buttonStyle(TextActionButton()).font(.system(size: 11))
                    }
                }
                ForEach(Array(jobs.prefix(6).enumerated()), id: \.element.id) { index, job in
                    if index > 0 { Divider() }
                    TransferRow(job: job, model: model)
                }
                if jobs.count > 6 { Text("显示最近 6 项传输").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

struct TransferRow: View {
    let job: Job
    @ObservedObject var model: DeskModel
    var running: Bool { job.status == "running" }
    var failed: Bool { job.status == "error" }
    var statusColor: Color { failed ? .orange : accent }
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: running ? "arrow.up.arrow.down" : failed ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .font(.system(size: 19)).foregroundStyle(statusColor).frame(width: 24, height: 27)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(job.title).font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text(running ? (job.progress > 0 ? "\(Int(job.progress * 100))%" : "准备中") : failed ? "传输失败" : "已完成")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(statusColor)
                }
                Text(job.detail).font(.system(size: 12)).foregroundStyle(failed ? Color.orange : .secondary)
                    .textSelection(.enabled).lineLimit(failed ? 4 : 2).frame(maxWidth: .infinity, alignment: .leading)
                if running {
                    if job.progress > 0 { ProgressView(value: job.progress).tint(accent) }
                    else { ProgressView().progressViewStyle(.linear).tint(accent) }
                    HStack {
                        Text(byteSummary).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                        Spacer()
                        if let rate = job.rate, rate > 0 {
                            Text(ByteCountFormatter.string(fromByteCount: Int64(rate), countStyle: .file) + "/s")
                                .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                        }
                    }
                }
                if !running {
                    HStack(spacing: 15) {
                        if failed && job.retryable == true {
                            Button("重试") { model.action("/jobs/retry", ["id": job.id]) }.buttonStyle(TextActionButton()).font(.system(size: 11, weight: .semibold))
                        }
                        if !failed, let paths = job.savedPaths, !paths.isEmpty {
                            Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) }) }.buttonStyle(TextActionButton()).font(.system(size: 11))
                        }
                        if !failed, let total = job.bytesTotal, total > 0 {
                            Text(ByteCountFormatter.string(fromByteCount: total, countStyle: .file)).font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
    var byteSummary: String {
        guard let total = job.bytesTotal, total > 0 else { return "等待传输数据…" }
        let done = min(job.bytesDone ?? 0, total)
        return ByteCountFormatter.string(fromByteCount: done, countStyle: .file) + " / " + ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }
}

struct TransferToast: View {
    let job: Job
    @ObservedObject var model: DeskModel
    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: job.status == "error" ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .font(.system(size: 21)).foregroundStyle(job.status == "error" ? Color.orange : accent)
            VStack(alignment: .leading, spacing: 6) {
                Text(job.status == "error" ? "文件传输失败" : "文件传输完成").font(.system(size: 13, weight: .semibold))
                Text(job.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                Button("查看传输") { model.tab = 1; model.transferScrollRequest += 1; model.transferNotice = nil }.buttonStyle(TextActionButton()).font(.system(size: 11))
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button { model.transferNotice = nil } label: { Image(systemName: "xmark").font(.system(size: 10)).frame(width: 28, height: 28).contentShape(Rectangle()) }.buttonStyle(PlainActionButton())
        }.padding(16).frame(width: 320).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.black.opacity(0.08)).allowsHitTesting(false))
            .shadow(color: .black.opacity(0.08), radius: 15, y: 5)
    }
}
