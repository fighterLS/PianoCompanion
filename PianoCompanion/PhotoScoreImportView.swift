import AVFoundation
import PhotosUI
import SwiftUI
import VisionKit

struct PhotoScoreImportView: View {
    @Environment(\.dismiss) private var dismiss
    let folders: [String]
    let save: (ScoreImportDraft, String, String) async throws -> Void

    @State private var selection: [PhotosPickerItem] = []
    @State private var pages: [Data] = []
    @State private var showCamera = false
    @State private var loading = false
    @State private var saving = false
    @State private var job: Task<Void, Never>?
    @State private var draft: ScoreImportDraft?
    @State private var previewReady = false
    @State private var reviewMeasures: [Int] = []
    @State private var title = ""
    @State private var folder = ""
    @State private var error: String?

    var body: some View {
        let offlineAvailable = OfflineScoreRecognizer.isAvailable
        NavigationStack {
            HStack(spacing: 0) {
                Group {
                    if let draft {
                        ScoreView(xml: String(decoding: draft.data, as: UTF8.self), title: draft.title,
                                  bottomClearance: 12, highlights: [], hand: .both, fingers: true, playing: false,
                                  onLoad: { score in
                                      reviewMeasures = score.reviewMeasures ?? []
                                      previewReady = true
                                  }, onError: {
                                      reviewMeasures = []
                                      previewReady = false
                                      error = PhotoScoreError.recognition.localizedDescription
                                  }, onNote: { _ in }, onMeasure: { _ in }, onBackgroundTap: {})
                            .overlay { if !previewReady && error == nil { ProgressView() } }
                    } else if offlineAvailable {
                        pageList
                    } else {
                        ContentUnavailableView {
                            Label("离线识谱不可用", systemImage: "music.note.list")
                        } description: {
                            Text(PhotoScoreError.offlineUnavailable.localizedDescription)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let draft {
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ScoreDetailsFields(title: $title, folder: $folder, folders: folders,
                                               suggestedTitle: draft.title, suggestedFolder: PhotoScoreRecognizer.defaultFolder)
                            if !reviewMeasures.isEmpty {
                                let numbers = reviewMeasures.map(String.init).joined(separator: "、")
                                Label("建议对照原图复核第 \(numbers) 小节的音符、节拍和左右手分配。", systemImage: "exclamationmark.triangle")
                                    .font(.footnote)
                                    .foregroundStyle(Studio.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("photoScoreReview")
                            }
                            if let error { errorLabel(error) }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(width: 268)
                    .background(Studio.paper)
                }
            }
            .background(Studio.white)
            .navigationTitle(draft == nil ? "从图片录入" : "确认曲谱")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if draft == nil {
                        Button("取消") { dismiss() }
                    } else {
                        Button("返回") {
                            draft = nil
                            previewReady = false
                            reviewMeasures = []
                            error = nil
                        }
                        .disabled(saving)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if draft != nil {
                        Button("保存") { saveDraft() }.disabled(!previewReady || saving)
                            .accessibilityIdentifier("saveRecognizedScore")
                    } else if offlineAvailable {
                        Button("识谱", action: recognize)
                            .disabled(pages.isEmpty || loading || job != nil)
                            .accessibilityIdentifier("recognizeScore")
                    }
                }
            }
        }
        .onChange(of: selection) { _, items in
            guard !items.isEmpty else { return }
            Task { await loadPhotos(items) }
        }
        .fullScreenCover(isPresented: $showCamera) {
            ScoreCamera { result in
                showCamera = false
                if let result {
                    switch result {
                    case .success(let images): Task { await appendScans(images) }
                    case .failure(let failure): error = failure.localizedDescription
                    }
                }
            }
            .ignoresSafeArea()
        }
        .onDisappear { job?.cancel() }
    }

    private var pageList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                PhotosPicker(selection: $selection, maxSelectionCount: max(1, PhotoScoreRecognizer.maxPages - pages.count),
                             selectionBehavior: .ordered, matching: .images) {
                    Label("相册", systemImage: "photo.on.rectangle")
                }
                .accessibilityIdentifier("pickScorePhotos")
                .disabled(loading || job != nil || pages.count >= PhotoScoreRecognizer.maxPages)
                Button(action: openCamera) { Label("拍照", systemImage: "camera") }
                    .accessibilityIdentifier("captureScorePhoto")
                    .disabled(loading || job != nil || pages.count >= PhotoScoreRecognizer.maxPages || !VNDocumentCameraViewController.isSupported)
                Spacer()
                if !pages.isEmpty { Text("\(pages.count) 页").font(.footnote).foregroundStyle(Studio.muted) }
            }
            .buttonStyle(.bordered)
            .padding(12)
            Divider()
            if let error {
                errorLabel(error)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }

            if loading || job != nil {
                ProgressView(job == nil ? "正在读取照片" : "正在识谱")
                    .frame(maxHeight: .infinity)
            } else if pages.isEmpty {
                ContentUnavailableView("没有谱页", systemImage: "music.note.list")
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(pages.indices, id: \.self) { index in
                            HStack(spacing: 8) {
                                if let image = UIImage(data: pages[index]) {
                                    Image(uiImage: image)
                                        .resizable().scaledToFit()
                                        .frame(width: 46, height: 46)
                                        .accessibilityHidden(true)
                                }
                                Text("第 \(index + 1) 页").font(.subheadline)
                                Spacer(minLength: 0)
                                pageButton("arrow.up", "上移", disabled: index == 0) { pages.swapAt(index, index - 1) }
                                pageButton("arrow.down", "下移", disabled: index == pages.count - 1) { pages.swapAt(index, index + 1) }
                                pageButton("xmark", "移除", disabled: false) { pages.remove(at: index) }
                            }
                        }
                    }
                    .padding(12)
                }
            }
        }
    }

    private func pageButton(_ icon: String, _ label: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(disabled ? Studio.muted.opacity(0.4) : Studio.accent)
        .disabled(disabled)
        .accessibilityLabel(label)
    }

    private func errorLabel(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(.footnote)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
    }

    @MainActor
    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        loading = true
        error = nil
        defer { selection = []; loading = false }
        do {
            var newPages: [Data] = []
            for item in items {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw PhotoScoreError.image }
                newPages.append(data)
            }
            try await appendPages(newPages)
        } catch {
            self.error = error.localizedDescription
        }
    }

    @MainActor
    private func appendScans(_ images: [Data]) async {
        loading = true
        error = nil
        defer { loading = false }
        do { try await appendPages(images) } catch { self.error = error.localizedDescription }
    }

    private func appendPages(_ images: [Data]) async throws {
        guard pages.count + images.count <= PhotoScoreRecognizer.maxPages else { throw PhotoScoreError.pages }
        let normalized = try await Task.detached(priority: .userInitiated) {
            try images.map(PhotoScoreRecognizer.normalizedPage)
        }.value
        pages.append(contentsOf: normalized)
    }

    private func openCamera() {
        Task {
            if await AVCaptureDevice.requestAccess(for: .video) {
                showCamera = true
            } else {
                error = PhotoScoreError.camera.localizedDescription
            }
        }
    }

    private func recognize() {
        let data = pages
        error = nil
        job = Task {
            defer { job = nil }
            do {
                let result = try await OfflineScoreRecognizer.recognize(pages: data)
                try Task.checkCancellation()
                title = result.title
                folder = PhotoScoreRecognizer.defaultFolder
                draft = result
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func saveDraft() {
        guard let draft else { return }
        saving = true
        Task {
            defer { saving = false }
            let directory = folder.trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                try await save(draft, title, directory.isEmpty ? PhotoScoreRecognizer.defaultFolder : directory)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct ScoreDetailsFields: View {
    @Binding var title: String
    @Binding var folder: String
    let folders: [String]
    let suggestedTitle: String
    let suggestedFolder: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("曲名").font(.subheadline.weight(.semibold))
            TextField("曲名", text: $title, prompt: Text(suggestedTitle))
                .accessibilityIdentifier("importedScoreTitle")
            Text("目录").font(.subheadline.weight(.semibold))
                .padding(.top, 4)
            HStack {
                TextField("目录", text: $folder, prompt: Text(suggestedFolder))
                    .accessibilityIdentifier("importedScoreFolder")
                if !folders.isEmpty {
                    Menu {
                        ForEach(folders, id: \.self) { name in
                            Button(name) { folder = name }
                        }
                    } label: {
                        Image(systemName: "folder").frame(width: 36, height: 36)
                    }
                    .accessibilityLabel("选择已有目录")
                }
            }
        }
        .textFieldStyle(.roundedBorder)
    }
}

struct EditScoreDetailsView: View {
    @Environment(\.dismiss) private var dismiss
    let piece: Piece
    let folders: [String]
    let save: (String, String) throws -> Void
    @State private var title = ""
    @State private var folder = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ScoreDetailsFields(title: $title, folder: $folder, folders: folders,
                                       suggestedTitle: piece.title, suggestedFolder: "未分类")
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                }
                .padding(18)
                .frame(maxWidth: 460)
                .frame(maxWidth: .infinity)
            }
            .background(Studio.paper)
            .navigationTitle("编辑曲谱")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        do { try save(title, folder); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                }
            }
        }
        .onAppear {
            title = piece.title
            folder = piece.folder ?? ""
        }
    }
}

private struct ScoreCamera: UIViewControllerRepresentable {
    let finished: (Result<[Data], Error>?) -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(finished) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let finished: (Result<[Data], Error>?) -> Void

        init(_ finished: @escaping (Result<[Data], Error>?) -> Void) { self.finished = finished }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            guard (1...PhotoScoreRecognizer.maxPages).contains(scan.pageCount) else {
                finished(.failure(PhotoScoreError.pages))
                return
            }
            let images = (0..<scan.pageCount).compactMap { scan.imageOfPage(at: $0).pngData() }
            finished(images.count == scan.pageCount ? .success(images) : .failure(PhotoScoreError.image))
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            finished(.failure(error))
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { finished(nil) }
    }
}
