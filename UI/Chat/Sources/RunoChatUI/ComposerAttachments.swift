#if os(iOS) || os(macOS)
import SwiftUI
#if os(iOS)
import PhotosUI
#endif
import PDFKit
import ImageIO
import UniformTypeIdentifiers
import LanguageModelCore

/// The draft owns a bounded snapshot, never a live file, photo-library ID or clipboard reference.
struct ComposerItem: Identifiable, Sendable {
    static let maxCount = 4
    static let maxPhotoBytes = 2 * 1024 * 1024
    static let maxBytes = maxCount * maxPhotoBytes
    static let prefix = "\n\n[첨부 자료]\n"
    static func received(_ parts: [ModelContentPart]) -> [Self] {
        guard parts.count > 1, case .text = parts.first else { return [] }
        var result: [Self] = []
        for part in parts.dropFirst() {
            switch part {
            case .text(let body) where body.hasPrefix(prefix): result.append(.init(label: "첨부 자료", part: part))
            case .image: result.append(.init(label: "사진", part: part))
            default: return []
            }
        }
        return result
    }
    let id = UUID()
    let label: String
    let part: ModelContentPart
    var excerpt: String {
        guard case .text(let body) = part else { return label }
        return String(body.dropFirst(ComposerItem.prefix.count).prefix(100)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var size: Int { Self.size(of: part) }
    static func size(of part: ModelContentPart) -> Int {
        switch part {
        case .text(let text): text.utf8.count
        case .image(let image): image.data.count
        case .audio(let data), .file(let data): data.data.count
        }
    }

    enum Failure: LocalizedError {
        case invalid, tooLarge, noText, tooMany, originalTooLarge
        var errorDescription: String? {
            switch self {
            case .invalid: "텍스트, 사진 또는 글자가 있는 PDF를 선택하세요."
            case .originalTooLarge: "원본 한 개당 24MiB까지 열 수 있습니다."
            case .tooLarge: "첨부를 처리할 수 없습니다. 파일 크기나 글 길이를 줄여 주세요."
            case .noText: "읽을 수 있는 글자가 없는 PDF입니다. 필요한 페이지를 사진으로 첨부하세요."
            case .tooMany: "한 번에 네 개까지 첨부할 수 있습니다."
            }
        }
    }

    static func text(_ body: String, name: String = "텍스트") throws -> Self {
        guard body.utf8.count <= 128 * 1024 else { throw Failure.tooLarge }
        guard !body.contains("\0"), !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalid }
        // Do not expose local filenames or paths as model instructions.
        return Self(label: name, part: .text(ComposerItem.prefix + body))
    }

    static func file(_ url: URL) throws -> Self {
        guard url.isFileURL else { throw Failure.invalid }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .contentTypeKey])
        guard info.isRegularFile == true, (info.fileSize ?? .max) <= 24 * 1024 * 1024 else { throw Failure.originalTooLarge }
        let data = try Data(contentsOf: url)
        guard data.count <= 24 * 1024 * 1024 else { throw Failure.originalTooLarge }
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
        guard data.count <= 24 * 1024 * 1024 else { throw Failure.originalTooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048
              ] as CFDictionary) else { throw Failure.invalid }
        // Re-encode only pixels. No EXIF location, device or original metadata.
        for quality in [0.88, 0.76, 0.62, 0.48, 0.35] {
            let bytes = NSMutableData()
            guard let output = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil)
            else { throw Failure.invalid }
            CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(output) else { throw Failure.invalid }
            let jpeg = bytes as Data
            if jpeg.count <= maxPhotoBytes {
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
    var editingText = false
    var text = ""
    var count: Int { items.count + (editingText ? 1 : 0) }
    var remaining: Int { max(0, ComposerItem.maxCount - count) }
    var canAdd: Bool { remaining > 0 && !loading }
    private var availableBytes: Int {
        ComposerItem.maxBytes - byteCount - (editingText ? text.utf8.count + ComposerItem.prefix.utf8.count : 0)
    }
    private var byteCount: Int { items.reduce(0) { $0 + $1.size } }
    var invalidText: Bool {
        editingText && (text.utf8.count > 131072 || text.contains("\0") ||
            availableBytes < 0)
    }
    var disabled: Bool { loading || notice != nil || invalidText }
    var parts: [ModelContentPart] {
        var parts = items.map(\.part)
        if editingText, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(.text(ComposerItem.prefix + text))
        }
        return parts
    }
    func discardText() { editingText = false; text = ""; notice = nil }
    private var operation: UUID?

    func reset() { discardText(); operation = nil; items = []; notice = nil; loading = false }
    func remove(_ id: UUID) { items.removeAll { $0.id == id }; notice = nil }
    func add(count requested: Int = 1, _ load: @escaping @Sendable (Int) async throws -> ComposerItem) {
        guard !loading, requested > 0 else { return }
        guard requested <= remaining else { notice = ComposerItem.Failure.tooMany.localizedDescription; return }
        let token = UUID()
        let budget = availableBytes
        loading = true; operation = token; notice = nil
        Task {
            // Decode one item at a time, then commit the whole selection or none of it.
            let result = await Task.detached(priority: .userInitiated) {
                var batch: [ComposerItem] = []
                var left = budget
                for index in 0..<requested {
                    let item = try await load(index)
                    guard item.size <= left else { throw ComposerItem.Failure.tooLarge }
                    left -= item.size
                    batch.append(item)
                }
                return batch
            }.result
            guard token == operation else { return }
            defer { loading = false; operation = nil }
            do {
                let next = try result.get()
                guard next.count <= remaining else { throw ComposerItem.Failure.tooMany }
                guard next.reduce(0, { $0 + $1.size }) <= availableBytes else { throw ComposerItem.Failure.tooLarge }
                items.append(contentsOf: next)
            } catch {
                notice = (error as? ComposerItem.Failure)?.errorDescription ?? "첨부를 읽을 수 없습니다. 다시 선택하세요."
            }
        }
    }
}

#endif

#if os(iOS)
struct ComposerAddButton: View {
    let draft: ComposerAttachments
    let selectSource: (() -> Void)?
    @State private var file = false
    @State private var photo = false
    @State private var selection: [PhotosPickerItem] = []

    var body: some View {
        Menu {
            Button("파일", systemImage: "folder") { file = true }.disabled(!draft.canAdd)
            Button("사진", systemImage: "photo") { photo = true }.disabled(!draft.canAdd)
            if let selectSource { Button("Folio 원문", systemImage: "text.quote", action: selectSource) }
            if !draft.editingText {
                Button("텍스트", systemImage: "text.alignleft") { draft.editingText = true }.disabled(!draft.canAdd)
            }
            Button("붙여넣기", systemImage: "doc.on.clipboard") { paste() }.disabled(!draft.canAdd)
        } label: {
            Image(systemName: "plus").font(.title3).frame(width: 44, height: 44).contentShape(Circle())
        }
        .accessibilityLabel("첨부").accessibilityIdentifier("runo.add")
        .fileImporter(isPresented: $file, allowedContentTypes: [.text, .plainText, .pdf, .image, .json, .commaSeparatedText], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): draft.add(count: urls.count) { try ComposerItem.file(urls[$0]) }
            case .failure(let error): if (error as NSError).code != NSUserCancelledError { draft.notice = "파일을 열 수 없습니다." }
            }
        }
        .photosPicker(isPresented: $photo, selection: $selection, maxSelectionCount: max(1, draft.remaining),
                      selectionBehavior: .ordered, matching: .images, preferredItemEncoding: .current)
        .onChange(of: selection) { _, picked in
            guard !picked.isEmpty else { return }
            selection = []
            draft.add(count: picked.count) { index in
                guard let data = try await picked[index].loadTransferable(type: Data.self) else { throw ComposerItem.Failure.invalid }
                return try ComposerItem.photo(data)
            }
        }

    }

    private func paste() {
        let board = UIPasteboard.general
        if board.hasImages {
            // Preserve the original encoding until ImageIO downsamples the image.
            let encoded = [UTType.heic, .jpeg, .png].lazy.compactMap { board.data(forPasteboardType: $0.identifier) }.first
            guard let data = encoded ?? board.image?.jpegData(compressionQuality: 0.9) else {
                draft.notice = "붙여넣을 사진을 읽을 수 없습니다."
                return
            }
            draft.add { _ in try ComposerItem.photo(data) }
        } else if let string = board.string {
            draft.add { _ in try ComposerItem.text(string, name: "붙여넣은 글") }
        } else { draft.notice = "붙여넣을 글이나 사진이 없습니다." }
    }
}

struct ComposerTray: View {
    @Bindable var draft: ComposerAttachments
    @FocusState private var editing: Bool
    var body: some View {
        if draft.editingText {
            HStack(spacing: 8) {
                Image(systemName: "text.quote").foregroundStyle(.secondary)
                TextField("첨부할 글", text: $draft.text, axis: .vertical)
                    .font(.subheadline).lineLimit(1...3).focused($editing)
                    .accessibilityIdentifier("runo.textAttachment")
                    .onAppear { editing = true }
                Button { draft.discardText() } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                }.accessibilityLabel("첨부 삭제").accessibilityIdentifier("runo.removeAttachment")
            }
            .padding(.leading, 12).background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
            if draft.invalidText { Text("첨부 용량을 줄이거나 내용을 확인하세요.").font(.footnote).foregroundStyle(.secondary) }
        }
        if let notice = draft.notice {
            HStack {
                Text(notice).font(.footnote)
                Button("확인") { draft.notice = nil }
            }.padding(.horizontal, 10)
        }
        if draft.loading { ProgressView().controlSize(.small).padding(8) }
        if !draft.items.isEmpty {
            ComposerItems(items: draft.items, remove: draft.remove)
        }
    }
}

struct ComposerItems: View {
    let items: [ComposerItem]
    let remove: ((UUID) -> Void)?
    @State private var detail: ComposerItem?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(items) { item in
                    HStack(spacing: 0) {
                        Button {
                            detail = item
                        } label: {
                            if case .image(let image) = item.part, let thumbnail = UIImage(data: image.data) {
                                Image(uiImage: thumbnail).resizable().scaledToFill().frame(width: 42, height: 42)
                                    .clipShape(RoundedRectangle(cornerRadius: 10)).accessibilityLabel(item.label)
                            } else {
                                VStack(alignment: .leading, spacing: 2) {
                                    Label(item.label, systemImage: "doc.text").font(.footnote.weight(.medium))
                                    Text(verbatim: item.excerpt).font(.caption).foregroundStyle(.secondary)
                                }.lineLimit(1).frame(maxWidth: 176, minHeight: 44, alignment: .leading).padding(.leading, 12)
                            }
                        }.accessibilityIdentifier("runo.attachment")
                        if let remove {
                            Button { remove(item.id) } label: {
                                Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                            }.accessibilityLabel("첨부 삭제").accessibilityIdentifier("runo.removeAttachment")
                        } else { Spacer().frame(width: 10) }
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
                        ScrollView { Text(verbatim: String(body.dropFirst(ComposerItem.prefix.count))).textSelection(.enabled).padding() }
                    }
                }
                .navigationTitle(item.label).navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("닫기") { detail = nil } }
            }
        }
    }
}
#endif
