import SwiftUI
import UniformTypeIdentifiers

@main
struct PianoCompanionApp: App {
    var body: some Scene {
        WindowGroup {
            LibraryView()
                .preferredColorScheme(.light)
                .tint(Studio.accent)
                .statusBarHidden()
        }
    }
}

enum Studio {
    static let paper = Color(red: 0.961, green: 0.963, blue: 0.941)
    static let white = Color(red: 1, green: 0.996, blue: 0.980)
    static let ink = Color(red: 0.107, green: 0.179, blue: 0.154)
    static let muted = Color(red: 0.32, green: 0.39, blue: 0.35)
    static let accent = Color(red: 0.09, green: 0.36, blue: 0.30)
    static let dark = Color(red: 0.075, green: 0.237, blue: 0.207)
    static let mint = Color(red: 0.800, green: 0.896, blue: 0.814)
    static let line = Color(red: 0.875, green: 0.898, blue: 0.855)
    static let amber = Color(red: 0.91, green: 0.77, blue: 0.57)
}

struct LibraryView: View {
    enum Category: String, CaseIterable {
        case exam = "中国音乐学院"
        case builtIn = "入门练习"
        case imported = "我的导入"

        var symbol: String {
            switch self {
            case .exam: "books.vertical"
            case .builtIn: "pianokeys"
            case .imported: "folder"
            }
        }
    }

    @StateObject private var store = LibraryStore()
    @State private var path: [Piece] = []
    @State private var category: Category = .exam
    @State private var grade = 1
    @State private var showImporter = false
    @State private var importEntry: ExamEntry?
    @State private var importing = false
    @State private var showPhotoImport = false
    @State private var editingPiece: Piece?
    @State private var alert: String?

    private var folders: [String] {
        Set(store.imported.compactMap(\.folder)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var recent: Piece? {
        let id = store.recentPiece
        return Piece.builtIn.first { $0.id == id }
            ?? store.imported.first { $0.id == id }
            ?? ExamCatalog.entries.first { $0.id == id }?.piece(imported: [])
    }

    var body: some View {
        NavigationStack(path: $path) {
            HStack(spacing: 0) {
                sidebar
                Divider().overlay(Studio.line)
                VStack(alignment: .leading, spacing: 0) {
                    libraryHeader
                    Divider().overlay(Studio.line)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 15) {
                            switch category {
                            case .exam: examRows
                            case .builtIn: pieceRows(Piece.builtIn)
                            case .imported:
                                if store.isLoaded { importedRows }
                                else { ProgressView() }
                            }
                        }
                        .frame(maxWidth: 840)
                        .padding(.horizontal, 21)
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity)
                    }
                    .id(category == .exam ? grade : category == .builtIn ? 7 : 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Studio.white)
            }
            .background(Studio.paper.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Piece.self) { piece in
                PracticeView(piece: piece)
            }
        }
        .task { await store.load() }
        .sheet(isPresented: $showPhotoImport) {
            PhotoScoreImportView(folders: folders) { draft, title, folder in
                _ = try await store.save(draft, title: title, folder: folder)
                category = .imported
            }
        }
        .sheet(item: $editingPiece) { piece in
            EditScoreDetailsView(piece: piece, folders: folders) { title, folder in
                try store.edit(piece, title: title, folder: folder)
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.xml, .init(filenameExtension: "musicxml") ?? .xml]) { result in
            let entry = importEntry
            importEntry = nil
            switch result {
            case .success(let url): importScore(url, for: entry)
            case .failure(let error): alert = error.localizedDescription
            }
        }
        .alert("曲谱", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
            Button("好") { alert = nil }
        } message: {
            Text(alert ?? "")
        }
        .foregroundStyle(Studio.ink)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("琴伴", systemImage: "pianokeys")
                .font(.system(size: 23, weight: .bold))
                .foregroundStyle(Studio.dark)
                .padding(.leading, 9)
                .frame(height: 51)
                .accessibilityAddTraits(.isHeader)
            ForEach(Category.allCases, id: \.self) { option in
                Button {
                    category = option
                } label: {
                    Label(option.rawValue, systemImage: option.symbol)
                        .font(.subheadline.weight(category == option ? .semibold : .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity, minHeight: 43, alignment: .leading)
                        .padding(.horizontal, 9)
                        .background(category == option ? Studio.mint : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(category == option ? .isSelected : [])
            }
            Spacer(minLength: 5)
            if let recent {
                Button { open(recent) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("最近练习", systemImage: "clock").font(.caption)
                        Text(recent.title).font(.subheadline.weight(.medium)).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .frame(width: 153)
        .frame(maxHeight: .infinity)
    }

    private var libraryHeader: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(category.rawValue)
                        .font(.title3.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                    if category == .exam {
                        Text(ExamCatalog.edition)
                            .font(.caption)
                            .foregroundStyle(Studio.muted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Menu {
                    Button("从图片录入", systemImage: "camera") { showPhotoImport = true }
                    Button("导入 MusicXML", systemImage: "square.and.arrow.down") { chooseFile(for: nil) }
                } label: {
                    if importing {
                        ProgressView().frame(width: 44, height: 44)
                    } else {
                        Image(systemName: "square.and.arrow.down")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .disabled(importing)
                .accessibilityLabel("导入曲谱")
                .help("导入曲谱")
                .accessibilityIdentifier("importScore")
            }
            if category == .exam {
                ViewThatFits(in: .horizontal) {
                    SegmentBar(options: Array(1...10), selected: grade, title: { "\($0) 级" }) { grade = $0 }
                    ScrollView(.horizontal, showsIndicators: false) {
                        SegmentBar(options: Array(1...10), selected: grade, title: { "\($0) 级" }) { grade = $0 }
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .accessibilityLabel("选择考级级别")
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    private var examRows: some View {
        ForEach(ExamEntry.Group.allCases, id: \.self) { group in
            VStack(alignment: .leading, spacing: 2) {
                Text(group.rawValue)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Studio.muted)
                    .accessibilityAddTraits(.isHeader)
                ForEach(ExamCatalog.entries.filter { $0.grade == grade && $0.group == group }) { entry in
                    if let piece = entry.piece(imported: store.imported) {
                        examLine(entry, symbol: "chevron.right", detail: nil) { open(piece) }
                            .contextMenu { examMenu(entry, piece: piece) }
                    } else if entry.referenceScore != nil {
                        examLine(entry, symbol: "ellipsis.circle", detail: "查看或导入", menu: true)
                    } else {
                        examLine(entry, symbol: "square.and.arrow.down", detail: "导入谱面") {
                            chooseFile(for: entry)
                        }
                        .disabled(importing)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var importedRows: some View {
        if store.imported.isEmpty {
            ContentUnavailableView("还没有导入的曲谱", systemImage: "music.note.list")
        } else {
            ForEach(folders, id: \.self) { folder in
                importedSection(folder, pieces: store.imported.filter { $0.folder == folder })
            }
            let loose = store.imported.filter { $0.folder == nil }
            if !loose.isEmpty { importedSection("未分类", pieces: loose) }
        }
    }

    private func importedSection(_ folder: String, pieces: [Piece]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(folder, systemImage: "folder")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Studio.muted)
                .accessibilityAddTraits(.isHeader)
            pieceRows(pieces)
        }
    }

    private func pieceRows(_ pieces: [Piece]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(pieces) { piece in
                row(piece.title, id: piece.id, symbol: "chevron.right", detail: piece.credit) { open(piece) }
                    .contextMenu {
                        if piece.isImported {
                            Button("编辑曲名和目录", systemImage: "pencil") { editingPiece = piece }
                            Button("删除本地曲谱", systemImage: "trash", role: .destructive) {
                                do { try store.remove(piece) } catch { alert = error.localizedDescription }
                            }
                        }
                    }
            }
        }
    }

    private func row(_ title: String, id: String, symbol: String, detail: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            rowLabel(title, symbol: symbol, detail: detail)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("piece-\(id)")
    }

    private func rowLabel(_ title: String, symbol: String, detail: String?) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.subheadline.weight(.medium)).lineLimit(2).foregroundStyle(Studio.ink)
            Spacer(minLength: 4)
            if let detail { Text(detail).font(.caption).lineLimit(1).foregroundStyle(Studio.muted) }
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Studio.accent)
                .frame(width: 20)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 43)
        .overlay(alignment: .bottom) { Divider().overlay(Studio.line) }
        .contentShape(Rectangle())
    }

    private func examLine(_ entry: ExamEntry, symbol: String, detail: String?, menu: Bool = false, action: @escaping () -> Void = {}) -> some View {
        HStack(spacing: 8) {
            examHitTarget(entry, menu: menu, action: action) {
                Text(entry.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(Studio.ink)
            }
            .layoutPriority(1)
            .accessibilityIdentifier("piece-\(entry.id)")
            if !entry.lessonVideos.isEmpty {
                LessonVideoLink(videos: entry.lessonVideos)
                    .accessibilityIdentifier("lesson-\(entry.id)")
            }
            examHitTarget(entry, menu: menu, action: action) {
                HStack(spacing: 10) {
                    Spacer(minLength: 4)
                    if let detail {
                        Text(detail).font(.caption).lineLimit(1).foregroundStyle(Studio.muted)
                    }
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Studio.accent)
                        .frame(width: 20)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .contentShape(Rectangle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, minHeight: 43, alignment: .leading)
        .overlay(alignment: .bottom) { Divider().overlay(Studio.line) }
    }

    private func examHitTarget<Label: View>(_ entry: ExamEntry, menu: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> Label) -> some View {
        Group {
            if menu {
                Menu { examMenu(entry, piece: nil) } label: { label() }
            } else {
                Button(action: action, label: label)
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func examMenu(_ entry: ExamEntry, piece: Piece?) -> some View {
        if !entry.lessonVideos.isEmpty {
            Section("音乐树钢琴") {
                ForEach(entry.lessonVideos) { video in
                    Link(destination: video.url) { Label(video.label, systemImage: "play.rectangle") }
                }
            }
        }
        if let reference = entry.referenceScore {
            Link(destination: reference.url) { Label(reference.label, systemImage: "arrow.up.right.square") }
        }
        if let piece {
            Button(piece.isImported ? "替换本地谱面" : "导入教材版谱面", systemImage: "square.and.arrow.down") {
                chooseFile(for: entry)
            }
            .disabled(importing)
        } else {
            Button("导入本地 MusicXML", systemImage: "square.and.arrow.down") { chooseFile(for: entry) }
                .disabled(importing)
        }
    }

    private func chooseFile(for entry: ExamEntry?) {
        importEntry = entry
        showImporter = true
    }

    private func open(_ piece: Piece) {
        store.recentPiece = piece.id
        path.append(piece)
    }

    private func importScore(_ url: URL, for entry: ExamEntry?) {
        guard !importing else { return }
        importing = true
        Task {
            defer { importing = false }
            do {
                let piece = try await store.add(url, for: entry)
                if let entry {
                    category = .exam
                    grade = entry.grade
                } else {
                    category = .imported
                }
                open(piece)
            } catch {
                alert = error.localizedDescription
            }
        }
    }
}

struct LessonVideoLink: View {
    let videos: [LessonVideo]

    var body: some View {
        Group {
            if let video = videos.first, videos.count == 1 {
                Link(destination: video.url) { badge }
            } else {
                Menu {
                    ForEach(videos) { video in
                        Link(destination: video.url) { Label(video.label, systemImage: "play.rectangle") }
                    }
                } label: {
                    badge
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(videos.count == 1 ? "教学视频" : "教学视频，\(videos.count) 讲")
    }

    private var badge: some View {
        HStack(spacing: 3) {
            Image(systemName: "play.rectangle.fill")
            Text(videos.count > 1 ? "教学 \(videos.count)" : "教学")
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(Studio.accent)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Studio.mint, in: Capsule())
        .fixedSize()
    }
}

struct SegmentBar<Option: Hashable>: View {
    let options: [Option]
    let selected: Option
    let title: (Option) -> String
    var height: CGFloat = 40
    let select: (Option) -> Void

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options, id: \.self) { option in
                Button {
                    select(option)
                } label: {
                    Text(title(option))
                        .font(.subheadline.weight(selected == option ? .semibold : .medium))
                        .foregroundStyle(selected == option ? Studio.dark : Studio.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                        .frame(maxWidth: .infinity, minHeight: height)
                        .background {
                            if selected == option { RoundedRectangle(cornerRadius: 5).fill(Studio.white) }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(option == selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Studio.line, in: RoundedRectangle(cornerRadius: 7))
        .accessibilityElement(children: .contain)
    }
}
