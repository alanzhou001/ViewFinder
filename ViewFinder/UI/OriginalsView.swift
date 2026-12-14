import SwiftUI

struct OriginalsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var records = [OriginalRecord]()
    @State private var busy = false
    @State private var message: String?
    @State private var permissions = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("相册添加权限", systemImage: "photo.badge.plus") { permissions = true }
                } footer: {
                    Text("已获授权时，原件通过检查后会尝试存入相册。其余文件可在「文件」中的 ViewFinder / Originals 查看。卸载会清除本机暂存。")
                }
                if records.isEmpty && !busy {
                    ContentUnavailableView("还没有拍摄记录", systemImage: "photo.stack")
                }
                ForEach(records) { record in
                    Section {
                        Label(record.title, systemImage: record.status == .saved ? "checkmark.circle" : "exclamationmark.circle")
                            .foregroundStyle(record.status == .saved ? Color.mint : .orange)
                        Text(record.message)
                        if !record.readback.isEmpty {
                            DisclosureGroup("文件检查") {
                                ForEach(Array(record.readback.enumerated()), id: \.offset) { item in
                                    Text(item.element).font(.footnote.monospacedDigit())
                                }
                            }
                        }
                        ForEach(record.files, id: \.self) { url in
                            ShareLink(item: url) { Label("导出 " + url.pathExtension.uppercased(), systemImage: "square.and.arrow.up") }
                        }
                        if record.canRetry && !record.receiptUncertain {
                            Button("重试存入相册") { Task { await refresh(retrying: record.id) } }.disabled(busy)
                        }
                    } header: { Text(record.date.formatted()) }
                }
            }
            .navigationTitle("拍摄记录").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("刷新", systemImage: "arrow.clockwise") { Task { await refresh() } }.disabled(busy)
                }
            }
            .overlay { if busy { ProgressView() } }
            .task { await refresh() }
            .sheet(isPresented: $permissions) { PermissionSheet() }
            .alert("拍摄记录", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("好") { message = nil }
            } message: { Text(message ?? "") }
        }
    }

    private func refresh(retrying id: UUID? = nil) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            if let id { message = try await OriginalStore.shared.retry(id).message }
            records = try await OriginalStore.shared.history()
        } catch { message = error.localizedDescription }
    }
}

struct PermissionSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            PermissionView().toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }
}
