import SwiftUI
import AppKit
import CoreImage

struct WirelessConnectionCard: View {
    @ObservedObject var model: DeskModel
    @State private var pairingEndpoint = ""
    @State private var pairingCode = ""
    @State private var connectionEndpoint = ""
    var pairing: PairingState { model.state.pairing }
    var pairingBusy: Bool { pairing.status == "pairing" }
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Label(model.state.wireless.contains { $0.status == "device" } ? "手机已无线连接" : "手机扫一下，开始无线连接", systemImage: "wifi")
                        .font(.system(size: 17, weight: .semibold))
                    Spacer()
                    Text("Android 11+").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if model.state.wireless.contains(where: { $0.status == "device" }) {
                    HStack(spacing: 13) {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 32)).foregroundStyle(accent)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("可以拔掉数据线了").font(.system(size: 16, weight: .semibold))
                            Text("投屏、鼠标键盘操作和文件互传都可走 Wi-Fi。").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let phone = model.state.wireless.first(where: { $0.status == "device" }) {
                            Button("断开") { model.action("/wireless/disconnect", ["device": phone.id]) }.buttonStyle(QuietButton())
                        }
                    }.padding(.vertical, 8)
                } else {
                    HStack(alignment: .center, spacing: 24) {
                        VStack(spacing: 9) {
                            if let payload = pairing.qr, let image = makeQRImage(payload) {
                                Image(nsImage: image).interpolation(.none).resizable().frame(width: 174, height: 174)
                                    .padding(11).background(.white, in: RoundedRectangle(cornerRadius: 14))
                                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(accent.opacity(0.15)).allowsHitTesting(false))
                                    .accessibilityLabel("安卓无线调试连接二维码")
                            } else {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 14).fill(accent.opacity(0.055))
                                    if pairingBusy { ProgressView().tint(accent) }
                                    else { Image(systemName: pairing.status == "paired" ? "checkmark.circle" : "qrcode").font(.system(size: 52, weight: .ultraLight)).foregroundStyle(accent) }
                                }.frame(width: 196, height: 196)
                            }
                            Button { model.startWirelessQR() } label: { Label("刷新连接码", systemImage: "arrow.clockwise") }
                                .buttonStyle(TextActionButton()).font(.system(size: 11)).disabled(pairingBusy || model.preparingQR)
                        }
                        VStack(alignment: .leading, spacing: 15) {
                            instruction("1", "手机和 Mac 连接同一 Wi-Fi")
                            instruction("2", "手机：开发者选项 → 无线调试")
                            instruction("3", "点“使用二维码配对”，扫描左侧")
                            Text("请使用无线调试里的扫码入口。首次配对后通常可自动重连，无需安装手机应用。")
                                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    HStack(spacing: 7) {
                        Circle().fill(pairing.status == "error" ? Color.orange : accent).frame(width: 6, height: 6)
                        Text(pairing.detail).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !model.state.wireless.contains(where: { $0.status == "device" }) {
                    ForEach(model.state.wirelessServices.filter { $0.kind == "connect" }) { service in
                        HStack {
                            Label(service.endpoint, systemImage: "iphone.gen3").font(.system(size: 12)).foregroundStyle(.secondary)
                            Spacer()
                            Button("连接这台手机") { model.action("/wireless/connect", ["endpoint": service.endpoint]) }
                                .buttonStyle(QuietButton()).disabled(pairingBusy || pairing.status == "connecting")
                        }
                    }
                }
                DisclosureGroup("使用配对码，或手动连接") {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("手机点“使用配对码配对”，输入弹窗里的地址与 6 位码。").font(.system(size: 11)).foregroundStyle(.secondary)
                        HStack {
                            TextField("配对地址  192.168.1.8:37123", text: $pairingEndpoint).textFieldStyle(.roundedBorder)
                            SecureField("6 位码", text: $pairingCode).textFieldStyle(.roundedBorder).frame(width: 85)
                            Button("配对") {
                                model.action("/wireless/pair", ["endpoint": pairingEndpoint, "code": pairingCode])
                                pairingCode = ""
                            }.buttonStyle(QuietButton()).disabled(pairingBusy)
                        }
                        if !model.state.wirelessServices.filter({ $0.kind == "pair" && !$0.id.hasPrefix("studio-") }).isEmpty {
                            HStack {
                                Text("发现配对地址").font(.system(size: 11)).foregroundStyle(.secondary)
                                ForEach(model.state.wirelessServices.filter { $0.kind == "pair" && !$0.id.hasPrefix("studio-") }) { service in
                                    Button(service.endpoint) { pairingEndpoint = service.endpoint }.buttonStyle(TextActionButton()).font(.system(size: 11))
                                }
                            }
                        }
                        Divider()
                        Text("已配对却未自动连接？输入无线调试主页的“IP 地址和端口”。这个端口与配对端口不同。").font(.system(size: 11)).foregroundStyle(.secondary)
                        HStack {
                            TextField("连接地址  192.168.1.8:39821", text: $connectionEndpoint).textFieldStyle(.roundedBorder)
                            Button("连接") { model.action("/wireless/connect", ["endpoint": connectionEndpoint]) }.buttonStyle(QuietButton())
                        }
                    }.padding(.top, 14)
                }.font(.system(size: 12))
            }
        }.onAppear {
            if pairing.status == "idle" && model.state.wireless.isEmpty { model.startWirelessQR() }
        }
    }
    func instruction(_ number: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Text(number).font(.system(size: 11, weight: .semibold)).foregroundStyle(accent).frame(width: 20, height: 20).background(accent.opacity(0.08), in: Circle())
            Text(text).font(.system(size: 12, weight: .medium)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

func makeQRImage(_ text: String) -> NSImage? {
    guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
    filter.setValue(Data(text.utf8), forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")
    guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 7, y: 7)),
          let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
    return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
}

struct CheckStroke: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.width * 0.25, y: rect.height * 0.52))
        path.addLine(to: CGPoint(x: rect.width * 0.43, y: rect.height * 0.7))
        path.addLine(to: CGPoint(x: rect.width * 0.76, y: rect.height * 0.33))
        return path
    }
}
struct SuccessBadge: View {
    let trigger: String
    @State private var progress: CGFloat = 0
    @State private var scale: CGFloat = 0.7
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    var body: some View {
        ZStack {
            Circle().fill(accent)
            CheckStroke().trim(from: 0, to: progress).stroke(.white, style: StrokeStyle(lineWidth: 2.3, lineCap: .round, lineJoin: .round))
        }.scaleEffect(scale).onAppear { animate() }.onChange(of: trigger) { animate() }.accessibilityLabel("识别成功")
    }
    func animate() {
        progress = reduceMotion ? 1 : 0
        scale = reduceMotion ? 1 : 0.7
        withAnimation(.spring(response: 0.38, dampingFraction: 0.65)) { scale = 1 }
        withAnimation(.easeOut(duration: reduceMotion ? 0 : 0.38).delay(0.08)) { progress = 1 }
    }
}
