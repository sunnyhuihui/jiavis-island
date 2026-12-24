import SwiftUI
import VisionKit
import AVFoundation

struct PairScreen: View {
    @ObservedObject var store: MobileStore
    @State private var scanner = false
    @State private var help = false
    @State private var connecting = false
    @State private var pending: String?
    @State private var host = ""
    @Environment(\.accessibilityReduceMotion) private var lessMotion
    @State private var floated = false
    @ObservedObject var watch = PhoneWatch.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing:0) {
                    HStack {
                        HStack(spacing:6) {
                            Image(systemName:"lock.shield.fill").foregroundStyle(Color.jarvis)
                            Text("设备间加密").foregroundStyle(.secondary)
                        }.font(.footnote.weight(.medium))
                        Spacer()
                        Button { help = true } label: { Image(systemName:"questionmark.circle").font(.title2) }
                            .accessibilityLabel("如何连接")
                    }.padding(.top,12)
                    Image("Jarvis01").resizable().scaledToFit().frame(width:208,height:150)
                        .offset(y:floated && !lessMotion ? -5 : 4)
                        .animation(lessMotion ? nil : .easeInOut(duration:2.8).repeatForever(autoreverses:true),value:floated)
                        .padding(.top,56).padding(.bottom,20)
                        .accessibilityHidden(true)
                    Text("Jarvis").font(.system(size:46,weight:.bold,design:.rounded))
                    Text("把 Mac 上的任务带在身边").font(.title3.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.top,6)
                    VStack(alignment:.leading,spacing:14) {
                        Label("在 Mac 的设置里选择「iPhone」",systemImage:"macbook")
                        Label("生成配对码，用手机扫描",systemImage:"qrcode.viewfinder")
                        Label("从手机或手表处理请求",systemImage:"applewatch")
                    }.symbolRenderingMode(.hierarchical).foregroundStyle(.primary)
                        .font(.subheadline.weight(.medium)).padding(.vertical,36)
                    if !store.pairingError.isEmpty {
                        Text(store.pairingError).font(.footnote).foregroundStyle(.orange).padding(.bottom,16)
                    }
                    Button { Task { await startScanner() } } label: {
                        HStack(spacing:10) {
                            if connecting { ProgressView().tint(.black) }
                            else { Image(systemName:"qrcode.viewfinder") }
                            Text(connecting ? "正在安全连接" : "扫描配对码")
                        }.font(.headline).frame(maxWidth:.infinity).padding(.vertical,17)
                            .background(Color.lime,in:Capsule()).foregroundStyle(.black)
                    }.buttonStyle(.plain).accessibilityIdentifier("scan")
                    Button("先体验一下") { store.practice() }
                        .font(.body.weight(.semibold)).padding(.top,20).accessibilityIdentifier("practice")
                    Text("二维码仅一次有效 · 不需要同一 Wi-Fi")
                        .font(.caption).foregroundStyle(.secondary).padding(.top,32)
                }.padding(.horizontal,26).padding(.bottom,22).frame(maxWidth:550)
            }
            .frame(maxWidth:.infinity).disabled(connecting)
            .background {
                ZStack {
                    Color.paper
                    RadialGradient(colors:[Color.jarvis.opacity(0.16),.clear],center:UnitPoint(x:0.30,y:0.18),startRadius:10,endRadius:340)
                    RadialGradient(colors:[.blue.opacity(0.10),.clear],center:UnitPoint(x:0.85,y:0.27),startRadius:10,endRadius:240)
                }.ignoresSafeArea()
            }
            .onAppear { floated = true }
            .sheet(isPresented:$help) { instructions }
            .fullScreenCover(isPresented:$scanner) {
                NavigationStack {
                    Scanner { value in scanner = false; review(value) }
                        .navigationTitle("扫描 Mac 配对码").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { scanner = false } } }
                }
            }
            .alert("连接这台 Mac？",isPresented:Binding(get:{ pending != nil },set:{ if !$0 { pending = nil } }),presenting:pending) { value in
                Button("连接") { Task { connecting = true; await store.pair(value); connecting = false } }
                Button("取消",role:.cancel) {}
            } message: { _ in Text("中继地址 \(host)。请仅使用自己 Mac 设置中刚刚生成的二维码。") }
        }
    }
    private var instructions: some View {
        NavigationStack {
            List {
                Section("从 Mac 开始") {
                    Text("打开 Jarvis Island 的「设置 → iPhone」，选择要同步的内容，再点「生成配对码」。")
                    Text("在手机上扫码。配对码有效期为两分钟，请勿转发。")
                }
                Section("配对后") {
                    Text("Mac 需要保持运行并联网。iPhone 和 Mac 可以使用不同网络。")
                    Text("在手表上打开「Jarvis 随行」，通过已配对的 iPhone 查看提醒。未配对 Mac 时可用「先体验一下」测试。")
                    Label(watch.summary,systemImage:"applewatch").foregroundStyle(Color.jarvis)
                }
                Section("无法扫描时") {
                    PasteButton(payloadType:String.self) { values in
                        if let value = values.first { help = false; review(value) }
                    }
                    Text("仅粘贴来自自己设备的完整配对资料。").foregroundStyle(.secondary)
                }
            }.navigationTitle("连接帮助").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { help = false } }
        }
    }

    private func review(_ input: String) {
        let code = input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard let item = try? PhoneInvite.parse(code) else { store.pairingError = "配对码无效或已过期，请在 Mac 上重新生成。"; return }
        host = item.relay.endpoint.host ?? ""
        pending = code
    }
    private func startScanner() async {
        guard DataScannerViewController.isSupported else { store.pairingError = "这台设备不支持相机扫描，请点右上角查看连接帮助。"; return }
        guard await AVCaptureDevice.requestAccess(for:.video), DataScannerViewController.isAvailable else {
            store.pairingError = "请在设置中授权相机，或查看右上角的连接帮助。"; return
        }
        scanner = true
    }
}

private struct Scanner: UIViewControllerRepresentable {
    let scanned: (String) -> Void
    func makeCoordinator() -> Delegate { Delegate(scanned) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes:[.barcode(symbologies:[.qr])],qualityLevel:.accurate,
            recognizesMultipleItems:false,isHighFrameRateTrackingEnabled:false,isHighlightingEnabled:true)
        scanner.delegate = context.coordinator
        do { try scanner.startScanning() }
        catch { DispatchQueue.main.async { scanned("") } }
        return scanner
    }
    func updateUIViewController(_ uiViewController: DataScannerViewController,context: Context) {}
    static func dismantleUIViewController(_ uiViewController: DataScannerViewController,coordinator: Delegate) { uiViewController.stopScanning() }

    final class Delegate: NSObject, DataScannerViewControllerDelegate {
        let scanned: (String) -> Void
        var finished = false
        init(_ scanned: @escaping (String) -> Void) { self.scanned = scanned }
        func dataScanner(_ dataScanner: DataScannerViewController,didAdd addedItems: [RecognizedItem],allItems: [RecognizedItem]) {
            for item in addedItems {
                if !finished, case .barcode(let code) = item, let text = code.payloadStringValue, text.hasPrefix("JI1.") {
                    finished = true
                    dataScanner.stopScanning()
                    scanned(text)
                }
            }
        }
    }
}
