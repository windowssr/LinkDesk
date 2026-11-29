import SwiftUI
import AppKit

struct RemoteConnectionCard: View {
    @ObservedObject var remote: RemoteManager
    @State private var showSetup = false
    @State private var showDownload = true
    @State private var server = ""
    @State private var token = ""
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 15) {
                    Image(systemName: "network").font(.system(size: 38, weight: .light)).foregroundStyle(accent)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(remote.connected ? remote.phoneName : "随时连接你的手机").font(.system(size: 21, weight: .semibold))
                        Label(remote.connected ? remote.route : remote.paired ? "等待手机连接" : "局域网优先 · 跨网络自动转接", systemImage: remote.connected ? "checkmark.shield.fill" : "wifi").font(.system(size: 12)).foregroundStyle(accent)
                    }
                    Spacer()
                }
                Text(remote.detail).font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !remote.error.isEmpty { Text(remote.error).font(.system(size: 12)).foregroundStyle(.orange).textSelection(.enabled) }
                if !remote.configured {
                    Text("先配置你自己的 HTTPS 转接服务器。管理密钥只保存在这台 Mac 的钥匙串里。").font(.system(size: 12)).foregroundStyle(.secondary)
                    Button("配置服务器") { showSetup.toggle() }.buttonStyle(FilledButton())
                } else {
                    HStack(spacing: 10) {
                        if remote.connected {
                            Button { remote.showMirror() } label: { Label("打开远程画面", systemImage: "play.rectangle") }.buttonStyle(FilledButton())
                        } else if !remote.paired {
                            Button { remote.createPair() } label: { Label(remote.busy ? "正在生成…" : "配对手机", systemImage: "qrcode") }.buttonStyle(FilledButton()).disabled(remote.busy)
                        } else { ProgressView().controlSize(.small); Text("手机打开 LinkDesk → 开始连接").font(.system(size: 12)) }
                        Spacer()
                        if remote.paired { Button("取消配对") { remote.unpair() }.buttonStyle(QuietButton()).disabled(remote.busy) }
                    }
                    if !remote.qr.isEmpty, let image = makeQRImage(remote.qr) {
                        HStack(alignment: .center, spacing: 20) {
                            Image(nsImage: image).interpolation(.none).resizable().frame(width: 210, height: 210).padding(12).background(.white, in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 12) {
                                Text("在手机配套 App 中扫码").font(.system(size: 15, weight: .semibold))
                                Text("不是系统的“无线调试”扫码。\n配对完成后自动收起，一次扫码即可。\n仅向你自己的手机展示连接码。").font(.system(size: 12)).foregroundStyle(.secondary)
                                Button("复制配对码") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(remote.qr, forType: .string) }.buttonStyle(QuietButton())
                            }
                        }
                    }
                    if remote.connected && !remote.accessibility { Label("请在手机启用 LinkDesk 远程操作权限，才能查看画面与控制；文件传输可直接使用。", systemImage: "hand.tap").font(.system(size: 12)).foregroundStyle(.orange) }
                    Divider()
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("第一次使用？先安装安卓配套 App").font(.system(size: 12, weight: .medium))
                            Text("支持 Android 11 及以上；不用开启 USB 调试。").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("手机扫码安装") { showDownload.toggle() }.buttonStyle(QuietButton())
                    }
                    if showDownload, let base = try? RemoteStore.server(remote.serverURL), let image = makeQRImage(base.appendingPathComponent("downloads/LinkDeskCompanion.apk").absoluteString) {
                        HStack(spacing: 18) {
                            Image(nsImage: image).interpolation(.none).resizable().frame(width: 150, height: 150).padding(10).background(.white, in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 10) {
                                Text("用手机浏览器或相机扫码下载 APK").font(.system(size: 13, weight: .medium))
                                Text("安装完成后，打开手机 LinkDesk 扫描上方的配对码。首次手动安装时，系统可能需要允许此来源安装。").font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                Button("复制下载地址") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(base.appendingPathComponent("downloads/LinkDeskCompanion.apk").absoluteString, forType: .string) }.buttonStyle(QuietButton())
                            }
                        }
                    }
                    if !remote.paired { Button("修改服务器") { server = remote.serverURL; showSetup.toggle() }.buttonStyle(TextActionButton()).font(.caption) }
                }
                if showSetup {
                    TextField("https://你的服务器/linkdesk", text: $server).textFieldStyle(.roundedBorder)
                    SecureField("服务器管理密钥", text: $token).textFieldStyle(.roundedBorder)
                    HStack { Button("保存配置") { remote.configure(server: server, token: token); if remote.error.isEmpty { token = ""; showSetup = false } }.buttonStyle(FilledButton()); Button("取消") { token = ""; showSetup = false }.buttonStyle(QuietButton()) }
                }
            }
        }
        Card {
            VStack(alignment: .leading, spacing: 12) {
                Text("连接一次，以后自动选择网络").font(.system(size: 15, weight: .semibold))
                Label("同一网络且可直连：手机与 Mac 直接传输", systemImage: "wifi").font(.system(size: 12))
                Label("离开 Wi-Fi 或直连不可用：自动经过服务器", systemImage: "globe").font(.system(size: 12))
                Text("远程画面约 2 帧/秒，适合点按、查看和传文件。需要流畅画面时可用 USB 或 Wi-Fi 调试投屏。手机可随时从通知栏停止连接。").font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct RemotePhoneFilesCard: View {
    @ObservedObject var remote: RemoteManager
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    Label("手机 → Mac · 共享文件", systemImage: "arrow.down.left").font(.system(size: 16, weight: .semibold)); Spacer()
                    Text(remote.route).font(.system(size: 11)).foregroundStyle(accent)
                    Button("刷新") { remote.listFiles() }.buttonStyle(QuietButton())
                }
                Text("在手机 LinkDesk 中点“选择共享文件”，这里即可保存到 Mac。仅能访问你主动共享的文件。").font(.system(size: 12)).foregroundStyle(.secondary)
                if remote.sharedFiles.isEmpty { Text("暂时没有共享文件").font(.system(size: 12)).foregroundStyle(.secondary).padding(.vertical, 8) }
                ForEach(remote.sharedFiles.prefix(60)) { item in
                    HStack {
                        Image(systemName: "doc").foregroundStyle(accent)
                        Text(item.name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if item.size >= 0 { Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)).font(.system(size: 10)).foregroundStyle(.secondary) }
                        Button("保存到 Mac") { remote.files.download(item) }.buttonStyle(TextActionButton()).font(.system(size: 12))
                    }.padding(.vertical, 4)
                }
            }
        }
    }
}
