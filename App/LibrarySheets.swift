import SwiftUI
import UIKit

struct HistorySheet: View {
    @ObservedObject var store: BrowserStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var filtered: [HistoryEntry] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return store.history }
        return store.history.filter {
            $0.title.lowercased().contains(q) || $0.url.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.history.isEmpty {
                    ContentUnavailableView(
                        "尚無歷史紀錄",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("瀏覽過的網頁會出現在這裡。\n私密分頁不會留下紀錄。"))
                } else {
                    List {
                        ForEach(filtered) { entry in
                            Button {
                                dismiss()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                    store.openURLString(entry.url)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    FaviconView(urlString: entry.url, size: 36, cornerRadius: 10)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.title)
                                            .font(.subheadline)
                                            .lineLimit(1)
                                            .foregroundStyle(Color.primary)
                                        Text(URLTools.displayDomain(for: entry.url))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text(entry.date, style: .time)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    store.removeHistory(entry)
                                } label: {
                                    Label("刪除", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .searchable(text: $query, prompt: "搜尋歷史紀錄")
                }
            }
            .navigationTitle("歷史紀錄")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                if !store.history.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("清除最近 1 小時", role: .destructive) {
                                store.clearHistory(since: Date().addingTimeInterval(-3600))
                            }
                            Button("清除今天", role: .destructive) {
                                store.clearHistory(since: Calendar.current.startOfDay(for: Date()))
                            }
                            Button("清除全部", role: .destructive) {
                                store.clearHistory(since: nil)
                            }
                        } label: {
                            Text("清除")
                        }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct FavoritesSheet: View {
    @ObservedObject var store: BrowserStore
    @Environment(\.dismiss) private var dismiss
    @State private var exportURL: URL?
    @State private var folderTarget: Favorite?
    @State private var newFolderName = ""

    private var folders: [String] {
        Array(Set(store.favorites.map { $0.folder })).sorted()
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.favorites.isEmpty {
                    ContentUnavailableView(
                        "還沒有我的最愛",
                        systemImage: "star",
                        description: Text("瀏覽網頁時點地址列左邊的選單，\n選「加入最愛」就會出現在這裡。"))
                } else {
                    List {
                      ForEach(folders, id: \.self) { folder in
                        Section(folder.isEmpty ? "未分類" : folder) {
                        ForEach(store.favorites.filter { $0.folder == folder }) { favorite in
                            Button {
                                dismiss()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                    store.openURLString(favorite.url)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    FaviconView(urlString: favorite.url, size: 36, cornerRadius: 10)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(favorite.title)
                                            .font(.subheadline)
                                            .lineLimit(1)
                                            .foregroundStyle(Color.primary)
                                        Text(URLTools.displayDomain(for: favorite.url))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "star.fill")
                                        .font(.caption)
                                        .foregroundStyle(Color.yellow)
                                }
                            }
                            .contextMenu {
                                Button {
                                    folderTarget = favorite
                                    newFolderName = favorite.folder
                                } label: {
                                    Label("移動到資料夾", systemImage: "folder")
                                }
                                Button(role: .destructive) {
                                    store.removeFavorite(favorite)
                                } label: {
                                    Label("移除我的最愛", systemImage: "star.slash")
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    store.removeFavorite(favorite)
                                } label: {
                                    Label("刪除", systemImage: "trash")
                                }
                            }
                        }
                        }
                      }
                    }
                }
            }
            .navigationTitle("我的最愛")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                if !store.favorites.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            exportURL = store.exportBookmarksJSON()
                        } label: {
                            Label("匯出 JSON", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .sheet(item: $exportURL) { url in
            ShareSheet(url: url)
                .presentationDetents([.medium, .large])
        }
        .alert("移動到資料夾", isPresented: Binding(
            get: { folderTarget != nil },
            set: { if !$0 { folderTarget = nil } }
        )) {
            TextField("資料夾名稱（空白 = 未分類）", text: $newFolderName)
            Button("取消", role: .cancel) { folderTarget = nil }
            Button("移動") {
                if let target = folderTarget,
                   let index = store.favorites.firstIndex(where: { $0.id == target.id }) {
                    store.favorites[index].folder = newFolderName.trimmingCharacters(in: .whitespaces)
                    store.savePersisted()
                }
                folderTarget = nil
            }
        }
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
