#if os(iOS)
import SwiftUI
import PhotosUI
import PDFKit
import ImageIO
import UniformTypeIdentifiers
import LanguageModelCore

/// The draft owns a bounded snapshot, never a live file, photo-library ID or clipboard reference.
struct ComposerItem: Identifiable, Sendable {
    let id = UUID()
    let label: String
    let part: ModelContentPart
    var size: Int {
        switch part {
        case .text(let text): text.utf8.count
        case .image(let image): image.data.count
        default: 0
        }
    }

    enum Failure: LocalizedError {
        case invalid, tooLarge, noText, tooMany
        var errorDescription: String? {
            switch self {
            case .invalid: "텍스트, 사진 또는 글자가 있는 PDF를 선택하세요."
            case .tooLarge: "첨부 용량을 초과했습니다. 더 작은 파일이나 짧은 글을 선택하세요."
            case .noText: "읽을 수 있는 글자가 없는 PDF입니다. 필요한 페이지를 사진으로 첨부하세요."
            case .tooMany: "한 번에 네 개까지 첨부할 수 있습니다."
            }
        }
    }

    static func text(_ body: String, name: String = "텍스트") throws -> Self {
        guard body.utf8.count <= 128 * 1024 else { throw Failure.tooLarge }
        guard !body.contains("\0"), !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalid }
        // Do not expose local filenames or paths as model instructions.
        return Self(label: name, part: .text("\n\n[첨부 자료]\n" + body))
    }

    static func file(_ url: URL) throws -> Self {
        guard url.isFileURL else { throw Failure.invalid }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .contentTypeKey])
        guard info.isRegularFile == true, (info.fileSize ?? .max) <= 24 * 1024 * 1024 else { throw Failure.tooLarge }
        let data = try Data(contentsOf: url)
        guard data.count <= 24 * 1024 * 1024 else { throw Failure.tooLarge }
        if info.contentType?.conforms(to: .image) == true { return try photo(data) }
        if info.contentType?.conforms(to: .pdf) == true || data.starts(with: "%PDF".utf8) {
            guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.allowsCopying, pdf.pageCount > 0 else { throw Failure.invalid }
            guard pdf.pageCount <= 100 else { throw Failure.tooLarge }
            var body = ""
            for index in 0..<pdf.pageCount {
                try Task.checkCancellation()
                guard let page = pdf.page(at: index)?.string, !page.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { throw Failure.noText }
                body += (index == 0 ? "" : "\n\n") + page
                guard body.utf8.count <= 128 * 1024 else { throw Failure.tooLarge }
            }
            return try text(body, name: url.lastPathComponent + " · 텍스트")
        }
        guard let body = String(data: data, encoding: .utf8) else { throw Failure.invalid }
        return try text(body, name: url.lastPathComponent)
    }

    static func photo(_ data: Data) throws -> Self {
        guard data.count <= 24 * 1024 * 1024 else { throw Failure.tooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600
              ] as CFDictionary) else { throw Failure.invalid }
        // Re-encode only pixels. No EXIF location, device or original metadata.
        let pixels = UIImage(cgImage: image)
        for quality in [0.84, 0.65, 0.45] {
            if let jpeg = pixels.jpegData(compressionQuality: quality), jpeg.count <= 1_500_000 {
                return Self(label: "사진", part: .image(.init(mimeType: "image/jpeg", data: jpeg)))
            }
        }
        throw Failure.tooLarge
    }
}

@MainActor @Observable final class ComposerAttachments {
    private(set) var items: [ComposerItem] = []
    private(set) var loading = false
    var notice: String?
    var disabled: Bool { loading || notice != nil }
    private var operation: UUID?

    func reset() { operation = nil; items = []; notice = nil; loading = false }
    func remove(_ id: UUID) { items.removeAll { $0.id == id }; notice = nil }
    func add(_ load: @escaping @Sendable () async throws -> ComposerItem) {
        guard !loading else { return }
        guard items.count < 4 else { notice = ComposerItem.Failure.tooMany.localizedDescription; return }
        let token = UUID()
        loading = true; operation = token; notice = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) { try await load() }.result
            guard token == operation else { return }
            defer { loading = false; operation = nil }
            do {
                let next = try result.get()
                guard items.reduce(next.size, { $0 + $1.size }) <= 1_800_000 else { throw ComposerItem.Failure.tooLarge }
                items.append(next)
            } catch {
                notice = (error as? ComposerItem.Failure)?.errorDescription ?? "첨부를 읽을 수 없습니다. 다시 선택하세요."
            }
        }
    }
}

struct ComposerAddButton: View {
    let draft: ComposerAttachments
    let selectSource: (() -> Void)?
    @State private var file = false
    @State private var photo = false
    @State private var selection: PhotosPickerItem?
    @State private var text = false
    @State private var bodyText = ""

    var body: some View {
        Menu {
            Button("파일", systemImage: "folder") { file = true }
            Button("사진", systemImage: "photo") { photo = true }
            if let selectSource { Button("Folio 원문", systemImage: "text.quote", action: selectSource) }
            Button("텍스트", systemImage: "text.alignleft") { text = true }
            Button("붙여넣기", systemImage: "doc.on.clipboard") { paste() }
        } label: {
            Image(systemName: "plus").font(.title3).frame(width: 44, height: 44).contentShape(Circle())
        }
        .accessibilityLabel("첨부").accessibilityIdentifier("runo.add")
        .fileImporter(isPresented: $file, allowedContentTypes: [.text, .plainText, .pdf, .image, .json, .commaSeparatedText]) { result in
            switch result {
            case .success(let url): draft.add { try ComposerItem.file(url) }
            case .failure(let error): if (error as NSError).code != NSUserCancelledError { draft.notice = "파일을 열 수 없습니다." }
            }
        }
        .photosPicker(isPresented: $photo, selection: $selection, matching: .images, preferredItemEncoding: .current)
        .onChange(of: selection) { _, picked in
            guard let picked else { return }
            selection = nil
            draft.add {
                guard let data = try await picked.loadTransferable(type: Data.self) else { throw ComposerItem.Failure.invalid }
                return try ComposerItem.photo(data)
            }
        }
        .sheet(isPresented: $text) {
            NavigationStack {
                TextEditor(text: $bodyText).padding().accessibilityIdentifier("runo.textAttachment")
                    .navigationTitle("텍스트 첨부").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("취소") { text = false } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("추가") {
                                let snapshot = bodyText
                                draft.add { try ComposerItem.text(snapshot) }
                                bodyText = ""; text = false
                            }.disabled(bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || bodyText.utf8.count > 131072)
                        }
                    }
            }.presentationDetents([.medium, .large])
        }
    }

    private func paste() {
        let board = UIPasteboard.general
        if board.hasImages, let data = board.image?.pngData() {
            draft.add { try ComposerItem.photo(data) }
        } else if let string = board.string {
            draft.add { try ComposerItem.text(string, name: "붙여넣은 글") }
        } else { draft.notice = "붙여넣을 글이나 사진이 없습니다." }
    }
}

struct ComposerTray: View {
    let draft: ComposerAttachments
    @State private var detail: ComposerItem?
    var body: some View {
        if let notice = draft.notice {
            HStack {
                Text(notice).font(.footnote)
                Button("확인") { draft.notice = nil }
            }.padding(.horizontal, 10)
        }
        if draft.loading { ProgressView().controlSize(.small).padding(8) }
        if !draft.items.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(draft.items) { item in
                        HStack(spacing: 0) {
                            Button {
                                detail = item
                            } label: {
                                if case .image(let image) = item.part, let thumbnail = UIImage(data: image.data) {
                                    Image(uiImage: thumbnail).resizable().scaledToFill().frame(width: 42, height: 42)
                                        .clipShape(RoundedRectangle(cornerRadius: 10)).accessibilityLabel(item.label)
                                } else {
                                    Label(item.label, systemImage: "doc.text").font(.footnote).lineLimit(1)
                                        .frame(maxWidth: 150, minHeight: 44).padding(.leading, 10)
                                }
                            }.accessibilityIdentifier("runo.attachment")
                            Button { draft.remove(item.id) } label: {
                                Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                            }.accessibilityLabel("첨부 삭제").accessibilityIdentifier("runo.removeAttachment")
                        }.background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }.scrollIndicators(.hidden)
            .sheet(item: $detail) { item in
                NavigationStack {
                    Group {
                        if case .image(let image) = item.part, let pixels = UIImage(data: image.data) {
                            Image(uiImage: pixels).resizable().scaledToFit()
                        } else if case .text(let body) = item.part {
                            ScrollView { Text(verbatim: body).textSelection(.enabled).padding() }
                        }
                    }
                    .navigationTitle(item.label).navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("닫기") { detail = nil } }
                }
            }
        }
    }
}
#endif
