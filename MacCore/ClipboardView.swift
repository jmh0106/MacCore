import SwiftUI

struct ClipboardView: View {
    @ObservedObject var model: AppModel
    @State private var search = ""
    @State private var index = ClipboardSearch()
    @State private var matches: Set<UUID> = []
    @State private var completedSearch: ClipboardSearch.Request?
    @FocusState private var searchFocused: Bool
    @State private var listHeight: CGFloat = 64
    var body: some View {
        let request = ClipboardSearch.Request(query: search, revision: model.history.revision)
        let items = model.clipboard.filter { search.isEmpty || matches.contains($0.id) }
            .sorted { $0.pinned != $1.pinned ? $0.pinned : $0.date > $1.date }
        VStack(spacing: 12) {
            Toggle("복사 기록", isOn: Binding(get: { model.clipboardEnabled }, set: model.setClipboard))
                .toggleStyle(.switch).controlSize(.small)
            if !model.clipboardEnabled {
                Label("켜진 동안 복사한 내용만 기록합니다.\n기존 기록은 앱을 다시 열어도 유지됩니다.", systemImage: "lock.shield")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let error = model.history.error {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
            TextField("복사한 내용 검색", text: $search).textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .task { @MainActor in
                    guard !Task.isCancelled else { return }
                    model.focusClipboardSearch()
                    searchFocused = true
                }
                .task(id: request) {
                    do {
                        if !request.query.isEmpty, completedSearch?.query != request.query {
                            try await Task.sleep(for: .milliseconds(120))
                        }
                        let ids = try await index.matches(model.clipboard, query: request.query)
                        try Task.checkCancellation()
                        guard request.revision == model.history.revision, request.query == search else { return }
                        matches = ids
                        completedSearch = request
                    } catch is CancellationError { return }
                    catch { model.notify("복사 기록을 검색하지 못했습니다.") }
                }
            if items.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "clipboard").font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
                    Text(search.isEmpty ? "아직 복사 기록이 없습니다" : completedSearch == request ? "검색 결과가 없습니다" : "검색 중…").font(.callout).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, minHeight: 96)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(items) { item in
                            HStack(spacing: 9) {
                                Button { model.copyClipboard(item) } label: {
                                    ClipboardPreview(item: item, index: index)
                                }.buttonStyle(PanelButtonStyle()).help("다시 복사")
                                Button {
                                    if let i = model.clipboard.firstIndex(where: { $0.id == item.id }) { model.clipboard[i].pinned.toggle() }
                                } label: { Image(systemName: item.pinned ? "pin.fill" : "pin").frame(width: 28, height: 32).contentShape(Rectangle()) }
                                    .buttonStyle(PanelButtonStyle()).foregroundStyle(item.pinned ? .orange : .secondary).accessibilityLabel("기록 고정 전환")
                                Button(role: .destructive) { model.clipboard.removeAll { $0.id == item.id } } label: {
                                    Image(systemName: "trash").frame(width: 28, height: 32).contentShape(Rectangle())
                                }.buttonStyle(PanelButtonStyle()).foregroundStyle(.secondary)
                                    .help("기록 삭제").accessibilityLabel("기록 삭제")
                            }.padding(10).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                            .contextMenu { Button("기록 삭제", role: .destructive) { model.clipboard.removeAll { $0.id == item.id } } }
                        }
                    }
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { listHeight = $0 }
                }.frame(height: min(230, max(1, listHeight)))
            }
            HStack {
                Text("\(model.clipboard.count)개 · 기기 내 보관").font(.system(size: 10)).foregroundStyle(.secondary).padding(.leading, 8)
                Spacer()
                Button("전체 삭제", role: .destructive) { model.clipboard.removeAll() }.controlSize(.small).disabled(model.clipboard.isEmpty)
            }
        }
    }
}

private struct ClipboardPreview: View {
    let item: ClipboardItem
    let index: ClipboardSearch
    @State private var title = ""
    @State private var thumbnail: CGImage?

    private var isImage: Bool {
        switch item.payload {
        case .image, .imageFile: true
        default: false
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            if isImage {
                ZStack {
                    if let thumbnail {
                        Image(decorative: thumbnail, scale: 2).resizable().scaledToFit()
                    } else { Image(systemName: "photo").foregroundStyle(.secondary) }
                }
                .frame(width: 64, height: 48)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Image(systemName: item.symbol).foregroundStyle(.secondary).frame(width: 18)
            }
            Text(title).font(.system(size: 12)).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
        .contentShape(Rectangle())
        .task(id: item.id) {
            let label = await index.preview(item)
            guard !Task.isCancelled else { return }
            title = label.isEmpty ? "미리보기를 불러올 수 없습니다" : label
            if isImage {
                let image = await index.thumbnail(item)
                if !Task.isCancelled { thumbnail = image }
            }
        }
    }
}
