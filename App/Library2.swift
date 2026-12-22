import SwiftUI
import UIKit
import QuickLook
import AVFoundation

// MARK: - 資料模型

/// 閱讀清單項目：保存當下擷取的內文，離線也能讀。
struct ReadingItem: Codable, Identifiable, Hashable {
    var id: UUID
    var title: String
    var url: String
    var text: String
    var date: Date
    var isRead: Bool
}

/// 下載紀錄：path 為檔案在裝置上的完整路徑，檔案刪除由 store 處理。
struct DownloadRecord: Codable, Identifiable, Hashable {
    var id: UUID
    var filename: String
    var path: String
    var date: Date
    var size: Int64
}

// MARK: - 閱讀清單

struct ReadingListSheet: View {
    @ObservedObject var store: BrowserStore
    @Environment(\.dismiss) private var dismiss

    private enum Filter: String, CaseIterable, Identifiable {
        case unread = "未讀"
        case all = "全部"
        var id: String { rawValue }
    }

    @State private var filter: Filter = .all
    @State private var selectedItem: ReadingItem?

    private var filtered: [ReadingItem] {
        switch filter {
        case .all:
            return store.readingList
        case .unread:
            return store.readingList.filter { !$0.isRead }
        }
    }

    private var unreadCount: Int {
        store.readingList.filter { !$0.isRead }.count
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("篩選", selection: $filter) {
                    ForEach(Filter.allCases) { option in
                        Text(option == .unread && unreadCount > 0
                             ? "未讀（\(unreadCount)）"
                             : option.rawValue)
                            .tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 10)

                Divider()

                content
            }
            .navigationTitle("閱讀清單")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(item: $selectedItem) { item in
                ReadingDetailView(item: item) {
                    openOriginal(item)
                }
                .onAppear {
                    store.markReadingItemRead(item)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private var content: some View {
        if store.readingList.isEmpty {
            ContentUnavailableView(
                "閱讀清單是空的",
                systemImage: "eyeglasses",
                description: Text("瀏覽網頁時把文章加入閱讀清單，\n之後就能離線慢慢讀。"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if filtered.isEmpty {
            ContentUnavailableView(
                "沒有未讀項目",
                systemImage: "checkmark.circle",
                description: Text("都讀完了，切到「全部」可以重讀。"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(filtered) { item in
                    Button {
                        selectedItem = item
                    } label: {
                        row(for: item)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            store.removeReadingItem(item)
                        } label: {
                            Label("刪除", systemImage: "trash")
                        }
                    }
                }
            }
            .listStyle(.plain)
            .animation(Anim.morphFast, value: filter)
        }
    }

    private func row(for item: ReadingItem) -> some View {
        HStack(spacing: 12) {
            FaviconView(urlString: item.url, size: 36, cornerRadius: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title.isEmpty ? URLTools.displayDomain(for: item.url) : item.title)
                    .font(.subheadline.weight(item.isRead ? .regular : .semibold))
                    .lineLimit(2)
                    .foregroundStyle(Color.primary)
                Text("\(URLTools.displayDomain(for: item.url)) · \(item.date.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if !item.isRead {
                Circle()
                    .fill(Color.blue)
                    .frame(width: 9, height: 9)
                    .accessibilityLabel("未讀")
            }
        }
        .contentShape(Rectangle())
    }

    private func openOriginal(_ item: ReadingItem) {
        selectedItem = nil
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            store.openURLString(item.url)
        }
    }
}

/// 閱讀檢視：顯示保存的內文，字級可調，可跳回原網頁。
private struct ReadingDetailView: View {
    let item: ReadingItem
    var onOpenOriginal: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var fontSize: CGFloat = 17

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(item.title.isEmpty ? URLTools.displayDomain(for: item.url) : item.title)
                        .font(.title2.bold())
                    Text("\(URLTools.displayDomain(for: item.url)) · \(item.date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Divider()

                    if item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("（這篇沒有保存到內文，可以開啟原網頁閱讀。）")
                            .font(.system(size: fontSize))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(item.text)
                            .font(.system(size: fontSize))
                            .lineSpacing(fontSize * 0.45)
                            .textSelection(.enabled)
                    }

                    Button {
                        onOpenOriginal()
                    } label: {
                        Label("開啟原網頁", systemImage: "safari")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 10)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("閱讀")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("關閉") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        fontSize = max(13, fontSize - 1)
                    } label: {
                        Image(systemName: "textformat.size.smaller")
                    }
                    .disabled(fontSize <= 13)
                    .accessibilityLabel("縮小字級")

                    Button {
                        fontSize = min(28, fontSize + 1)
                    } label: {
                        Image(systemName: "textformat.size.larger")
                    }
                    .disabled(fontSize >= 28)
                    .accessibilityLabel("放大字級")
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - 下載

struct DownloadsSheet: View {
    @ObservedObject var store: BrowserStore
    @Environment(\.dismiss) private var dismiss
    @State private var previewRecord: DownloadRecord?

    /// 新到舊
    private var sorted: [DownloadRecord] {
        store.downloads.sorted { $0.date > $1.date }
    }

    private var totalSize: Int64 {
        store.downloads.reduce(0) { $0 + $1.size }
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.downloads.isEmpty {
                    ContentUnavailableView(
                        "尚無下載項目",
                        systemImage: "arrow.down.circle",
                        description: Text("下載的檔案會出現在這裡，\n點一下就能預覽。"))
                } else {
                    List {
                        Section {
                            ForEach(sorted) { record in
                                row(for: record)
                                    .swipeActions(edge: .trailing) {
                                        Button(role: .destructive) {
                                            store.removeDownload(record)
                                        } label: {
                                            Label("刪除", systemImage: "trash")
                                        }
                                    }
                            }
                        } footer: {
                            Text("共 \(store.downloads.count) 個檔案 · 總計 \(Self.formatSize(totalSize))")
                        }
                    }
                }
            }
            .navigationTitle("下載項目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(item: $previewRecord) { record in
                NavigationStack {
                    QuickLookPreview(url: URL(fileURLWithPath: record.path))
                        .ignoresSafeArea(edges: .bottom)
                        .navigationTitle(record.filename)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("完成") { previewRecord = nil }
                            }
                        }
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func row(for record: DownloadRecord) -> some View {
        let exists = FileManager.default.fileExists(atPath: record.path)
        return Button {
            if exists {
                previewRecord = record
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: Self.iconName(for: record.filename))
                    .font(.title3)
                    .foregroundStyle(exists ? Color.accentColor : Color.secondary)
                    .frame(width: 36, height: 36)
                    .background(Color.secondary.opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(record.filename)
                        .font(.subheadline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(exists ? Color.primary : Color.secondary)
                    if exists {
                        Text("\(Self.formatSize(record.size)) · \(record.date.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Label("檔案已不存在", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if exists {
                    Image(systemName: "eye")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .contentShape(Rectangle())
        }
        .disabled(!exists)
    }

    private static func formatSize(_ size: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    private static func iconName(for filename: String) -> String {
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "pdf":
            return "doc.richtext"
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "svg":
            return "photo"
        case "mp4", "mov", "m4v", "webm":
            return "film"
        case "mp3", "m4a", "wav", "aac", "flac":
            return "music.note"
        case "zip", "rar", "7z", "tar", "gz":
            return "archivebox"
        case "txt", "md", "rtf", "doc", "docx", "pages":
            return "doc.text"
        case "xls", "xlsx", "csv", "numbers":
            return "tablecells"
        case "ppt", "pptx", "key":
            return "rectangle.on.rectangle"
        default:
            return "doc"
        }
    }
}

/// QuickLook 預覽包裝（單一檔案）。
private struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {
        if context.coordinator.url != url {
            context.coordinator.url = url
            uiViewController.reloadData()
        }
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL

        init(url: URL) {
            self.url = url
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
            1
        }

        func previewController(_ controller: QLPreviewController,
                               previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}

// MARK: - QR 掃描

struct QRScannerSheet: View {
    var onCode: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// nil = 還在確認相機狀態
    @State private var cameraReady: Bool?
    @State private var fallbackReason = ""
    @State private var showManual = false
    @State private var manualText = ""
    @State private var scanLineOffset: CGFloat = -104

    var body: some View {
        NavigationStack {
            Group {
                if showManual || cameraReady == false {
                    manualEntry
                } else if cameraReady == true {
                    scanner
                } else {
                    ProgressView("正在準備相機…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("掃描 QR Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                if cameraReady == true && !showManual {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("手動輸入") {
                            withAnimation(reduceMotion ? Anim.reduced : Anim.morphFast) {
                                showManual = true
                            }
                        }
                    }
                }
            }
            .onAppear(perform: prepareCamera)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    // MARK: 相機掃描畫面

    private var scanner: some View {
        ZStack {
            QRScannerView(
                onCode: { code in
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    finish(with: code)
                },
                onFailure: {
                    fallbackReason = "相機啟動失敗，可能是裝置不支援或被其他 App 占用。"
                    cameraReady = false
                })
                .ignoresSafeArea(edges: .bottom)

            // 掃描框 overlay
            VStack(spacing: 18) {
                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(Color.white.opacity(0.95), lineWidth: 3)
                        .frame(width: 240, height: 240)
                        .shadow(color: .black.opacity(0.35), radius: 8)
                    Capsule()
                        .fill(Color.green.opacity(0.9))
                        .frame(width: 208, height: 3)
                        .offset(y: reduceMotion ? 0 : scanLineOffset)
                        .opacity(reduceMotion ? 0.55 : 1)
                }
                Text("把 QR Code 放進框框裡")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.black.opacity(0.45), in: Capsule())
            }
            .allowsHitTesting(false)
        }
        .onAppear {
            guard !reduceMotion else { return }
            scanLineOffset = -104
            withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
                scanLineOffset = 104
            }
        }
    }

    // MARK: 手動輸入 fallback

    private var manualEntry: some View {
        VStack(spacing: 18) {
            Image(systemName: "qrcode.viewfinder")
                .font(.system(size: 52))
                .foregroundStyle(.secondary)
                .padding(.top, 36)

            if !fallbackReason.isEmpty {
                Text(fallbackReason)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Text("也可以直接貼上網址：")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                TextField("貼上或輸入網址", text: $manualText)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit(submitManual)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(Color.secondary.opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                Button {
                    if let pasted = UIPasteboard.general.string {
                        manualText = pasted
                    }
                } label: {
                    Image(systemName: "doc.on.clipboard")
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("從剪貼簿貼上")
            }
            .padding(.horizontal)

            Button(action: submitManual) {
                Text("前往")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.horizontal)
            .disabled(manualText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if cameraReady == true {
                Button("回到相機掃描") {
                    withAnimation(reduceMotion ? Anim.reduced : Anim.morphFast) {
                        showManual = false
                    }
                }
                .font(.subheadline)
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 邏輯

    private func prepareCamera() {
        guard cameraReady == nil else { return }

        #if targetEnvironment(simulator)
        fallbackReason = "模擬器沒有相機，無法掃描 QR Code。"
        cameraReady = false
        #else
        guard AVCaptureDevice.default(for: .video) != nil else {
            fallbackReason = "這台裝置找不到可用的相機。"
            cameraReady = false
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            cameraReady = true
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted {
                        cameraReady = true
                    } else {
                        fallbackReason = "尚未允許使用相機。可以在「設定」裡開啟相機權限，或直接貼上網址。"
                        cameraReady = false
                    }
                }
            }
        default:
            fallbackReason = "相機權限未開啟。可以在「設定」裡允許使用相機，或直接貼上網址。"
            cameraReady = false
        }
        #endif
    }

    private func submitManual() {
        let value = manualText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        finish(with: value)
    }

    private func finish(with code: String) {
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            onCode(code)
        }
    }
}

/// AVCaptureSession 掃 QR 的 UIView 包裝。
private struct QRScannerView: UIViewRepresentable {
    var onCode: (String) -> Void
    var onFailure: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCode: onCode)
    }

    func makeUIView(context: Context) -> CameraPreviewView {
        let view = CameraPreviewView()
        view.backgroundColor = .black
        view.previewLayer.videoGravity = .resizeAspectFill
        if context.coordinator.configure(previewLayer: view.previewLayer) {
            context.coordinator.start()
        } else {
            DispatchQueue.main.async { onFailure() }
        }
        return view
    }

    func updateUIView(_ uiView: CameraPreviewView, context: Context) {
        context.coordinator.onCode = onCode
    }

    static func dismantleUIView(_ uiView: CameraPreviewView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        var onCode: (String) -> Void
        private let session = AVCaptureSession()
        private var didScan = false

        init(onCode: @escaping (String) -> Void) {
            self.onCode = onCode
        }

        /// 設定 session 並接上預覽層；失敗回傳 false。
        func configure(previewLayer: AVCaptureVideoPreviewLayer) -> Bool {
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else {
                return false
            }
            session.beginConfiguration()
            session.addInput(input)

            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else {
                session.commitConfiguration()
                return false
            }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            guard output.availableMetadataObjectTypes.contains(.qr) else {
                session.commitConfiguration()
                return false
            }
            output.metadataObjectTypes = [.qr]
            session.commitConfiguration()

            previewLayer.session = session
            return true
        }

        func start() {
            let session = self.session
            DispatchQueue.global(qos: .userInitiated).async {
                if !session.isRunning {
                    session.startRunning()
                }
            }
        }

        func stop() {
            let session = self.session
            DispatchQueue.global(qos: .userInitiated).async {
                if session.isRunning {
                    session.stopRunning()
                }
            }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput,
                            didOutput metadataObjects: [AVMetadataObject],
                            from connection: AVCaptureConnection) {
            guard !didScan,
                  let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  object.type == .qr,
                  let value = object.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else {
                return
            }
            didScan = true
            stop()
            onCode(value)
        }
    }
}

/// layer 本身就是 AVCaptureVideoPreviewLayer 的 UIView。
private final class CameraPreviewView: UIView {
    override class var layerClass: AnyClass {
        AVCaptureVideoPreviewLayer.self
    }

    var previewLayer: AVCaptureVideoPreviewLayer {
        // layerClass 已指定，型別保證成立
        layer as! AVCaptureVideoPreviewLayer
    }
}
