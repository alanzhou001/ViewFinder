import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct DevelopView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var renderer = DevelopRenderer()
    @State private var selection: PhotosPickerItem?
    @State private var importFile = false
    @State private var frame: DevelopFrame?
    @State private var adjusted: CGImage?
    @State private var settings = DevelopAdjustments()
    @State private var undoStack: [DevelopAdjustments] = []
    @State private var parameter = DevelopAdjustments.Parameter.exposure
    @State private var comparing = false
    @State private var job: Task<Void, Never>?
    @State private var saving = false
    @State private var committing = false
    @State private var message: String?
    @State private var jobID = UUID()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if let frame {
                        editor(frame)
                    } else {
                        ContentUnavailableView("选择一张照片", systemImage: "camera.filters",
                            description: Text("在本机调整光色，导出时另存副本。\n支持 JPEG、HEIC 和可解码的 RAW。"))
                            .padding(.top, 70)
                    }
                    HStack(spacing: 20) {
                        PhotosPicker(selection: $selection, matching: .images, preferredItemEncoding: .current) {
                            Label("照片", systemImage: "photo.on.rectangle")
                        }
                        Button("文件", systemImage: "folder") { importFile = true }
                    }
                    .buttonStyle(.bordered)
                    .disabled(job != nil)
                    if job != nil {
                        ProgressView(committing ? "已提交，等待相册确认…" : saving ? "正在另存…" : "正在读取…")
                        if !committing { Button("取消", role: .cancel) { job?.cancel() } }
                    }
                }
                .padding()
            }
            .navigationTitle("调色")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu("另存副本", systemImage: "square.and.arrow.down") {
                        ForEach(DevelopOutput.allCases, id: \.self) { output in
                            Button("保存为 " + output.rawValue) {
                                guard let frame else { return }
                                saving = true
                                let recipe = settings
                                perform {
                                    try await renderer.save(frame, settings: recipe, format: output) { committing = true }
                                    message = "已将新副本添加到照片。"
                                }
                            }
                        }
                    }.disabled(frame == nil || job != nil)
                }
            }
            .fileImporter(isPresented: $importFile, allowedContentTypes: [.image, .rawImage]) { result in
                switch result {
                case .success(let url): perform { try await open(renderer.loadDocument(url)) }
                case .failure(let error): message = error.localizedDescription
                }
            }
            .onChange(of: selection) { _, item in
                guard let item else { return }
                selection = nil
                perform {
                    guard let copy = try await item.loadTransferable(type: DevelopFile.self) else {
                        throw DevelopFailure.unreadable
                    }
                    try await open(renderer.load(copy))
                }
            }
            .alert("调色", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("好") { message = nil }
            } message: { Text(message ?? "") }
            .onDisappear { if !committing { job?.cancel() } }
            .interactiveDismissDisabled(saving)
        }
        .tint(.mint)
    }

    @ViewBuilder private func editor(_ frame: DevelopFrame) -> some View {
        Image(decorative: comparing ? frame.before : adjusted ?? frame.before, scale: 1)
            .resizable().scaledToFit().frame(maxHeight: 380)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .topLeading) {
                Text(comparing ? "原图" : frame.format + (frame.isRaw ? " · RAW 解码" : ""))
                    .font(.caption.bold()).padding(7).background(.black.opacity(0.6), in: Capsule()).padding(8)
            }
            .task(id: settings) {
                do {
                    let rendered = try await renderer.preview(frame, settings: settings)
                    try Task.checkCancellation()
                    if self.frame?.file === frame.file { adjusted = rendered }
                } catch is CancellationError {} catch { message = error.localizedDescription }
            }
        HStack {
            Button("撤销", systemImage: "arrow.uturn.backward") {
                if let previous = undoStack.popLast() { settings = previous }
            }.disabled(undoStack.isEmpty)
            Spacer()
            Button(comparing ? "看调整" : "看原图") { comparing.toggle() }
            Spacer()
            Button("重置") { apply(.init()) }.disabled(settings == .init())
        }.disabled(saving)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(DevelopAdjustments.Parameter.allCases) { value in
                    Button(value.rawValue) { parameter = value }
                        .buttonStyle(.bordered)
                        .tint(value == parameter ? .mint : .secondary)
                }
            }
        }
        HStack {
            Slider(value: $settings[dynamicMember: parameter.key], in: parameter.range, step: parameter.step) { editing in
                if editing { remember(); comparing = false }
            }
            Text(parameter.text(settings)).font(.caption.monospacedDigit()).frame(minWidth: 65)
        }.disabled(saving)
        HStack {
            Text(frame.advice.message).font(.footnote).foregroundStyle(.secondary)
            Spacer()
            Button("采用建议") { apply(frame.advice.settings) }.disabled(saving)
        }
    }

    private func remember() {
        if undoStack.last != settings { undoStack.append(settings) }
        if undoStack.count > 50 { undoStack.removeFirst() }
    }

    private func apply(_ values: DevelopAdjustments) {
        guard settings != values else { return }
        remember()
        comparing = false
        settings = values
    }

    private func open(_ loaded: DevelopFrame) throws {
        try Task.checkCancellation()
        frame = loaded
        adjusted = nil
        settings = .init()
        comparing = false
        undoStack.removeAll()
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        job?.cancel()
        let id = UUID()
        jobID = id
        job = Task { @MainActor in
            defer { if id == jobID { saving = false; committing = false; job = nil } }
            do { try await operation() }
            catch is CancellationError {}
            catch { if id == jobID { message = error.localizedDescription } }
        }
    }
}
