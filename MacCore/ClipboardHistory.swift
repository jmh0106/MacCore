import AppKit
import CryptoKit
import ImageIO

struct ClipboardItem: Identifiable, Codable, Sendable {
    enum Payload: Codable, Sendable { case text(String), textFile(URL, Int), image(Data), imageFile(URL, Int), files([URL]), filesFile(URL, Int) }
    var id = UUID()
    var date = Date()
    var payload: Payload
    let contentKey: Data
    var pinned = false

    init?(payload: Payload) {
        self.payload = payload
        var hash = SHA256()
        switch payload {
        case .text(let text):
            hash.update(data: Data("text:".utf8))
            hash.update(data: Data(text.precomposedStringWithCanonicalMapping.utf8))
        case .files(let urls):
            hash.update(data: Data("files:".utf8))
            let paths = Set(urls.map { $0.standardizedFileURL.absoluteString }).sorted()
            hash.update(data: Data(paths.joined(separator: "\0").utf8))
        case .image(let data):
            // Compare decoded pixels so PNG/TIFF copies of the same image share one record.
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0 else { return nil }
            // Highly compressed large images can otherwise allocate multiple full-size bitmaps.
            if width <= 16_777_216 / height,
               let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
               let space = CGColorSpace(name: CGColorSpace.sRGB),
               let bitmap = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
               let pixels = bitmap.data {
                bitmap.setBlendMode(.copy)
                bitmap.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                hash.update(data: Data("image:rgba:\(image.width)x\(image.height):".utf8))
                withExtendedLifetime(bitmap) {
                    hash.update(bufferPointer: UnsafeRawBufferPointer(start: pixels, count: bitmap.bytesPerRow * image.height))
                }
            } else {
                hash.update(data: Data("image:encoded:".utf8))
                hash.update(data: data)
            }
        case .imageFile, .textFile, .filesFile:
            return nil
        }
        contentKey = Data(hash.finalize())
    }
    var title: String {
        switch payload {
        case .text, .textFile: return String((text ?? "").prefix(160)).replacingOccurrences(of: "\n", with: " ")
        case .image, .imageFile: return "복사한 이미지"
        case .files, .filesFile: return (files ?? []).map(\.lastPathComponent).joined(separator: ", ")
        }
    }
    var imageURL: URL? {
        if case .imageFile(let url, _) = payload { return url }
        return nil
    }
    var storedURL: URL? {
        switch payload {
        case .textFile(let url, _), .imageFile(let url, _), .filesFile(let url, _): url
        default: nil
        }
    }
    var text: String? {
        switch payload {
        case .text(let value): value
        case .textFile(let url, _): try? String(contentsOf: url, encoding: .utf8)
        default: nil
        }
    }
    var files: [URL]? {
        switch payload {
        case .files(let urls): urls
        case .filesFile(let url, _): (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([URL].self, from: $0) }
        default: nil
        }
    }
    var image: NSImage? {
        switch payload {
        case .image(let data): NSImage(data: data)
        case .imageFile(let url, _): NSImage(contentsOf: url)
        default: nil
        }
    }
    var searchableText: String {
        text ?? title
    }
    var symbol: String {
        switch payload { case .text, .textFile: "text.alignleft"; case .image, .imageFile: "photo"; case .files, .filesFile: "doc.on.doc" }
    }
    var size: Int {
        switch payload {
        case .text(let text): text.utf8.count
        case .textFile(_, let size), .filesFile(_, let size): size
        case .image(let data): data.count
        case .imageFile(_, let size): size
        case .files(let urls): urls.reduce(0) { $0 + $1.absoluteString.utf8.count }
        }
    }
    static let imageDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("MacCore-Clipboard", isDirectory: true)
}

struct ClipboardHistory {
    static let directory = URL.applicationSupportDirectory.appending(path: "MacCore/ClipboardHistory", directoryHint: .isDirectory)
    private let folder: URL?
    private(set) var canWrite = true
    private(set) var error: String?
    private(set) var items: [ClipboardItem] = []
    private(set) var revision = 0
    private var lastImage: (digest: SHA256.Digest, id: UUID)?

    init(directory: URL?) {
        folder = directory
        guard let directory else { return }
        let index = directory.appendingPathComponent("index.json")
        do {
            let saved = try JSONDecoder().decode([ClipboardItem].self, from: Data(contentsOf: index))
            items = saved.filter { item in
                guard let url = item.storedURL, isManaged(url) else { return false }
                return FileManager.default.fileExists(atPath: url.path)
            }
        } catch let problem as CocoaError where problem.code == .fileReadNoSuchFile || problem.code == .fileNoSuchFile {
            // The first copy creates the directory and index.
        } catch {
            canWrite = false
            self.error = "저장된 복사 기록을 읽지 못해 기록을 중지했습니다."
        }
    }

    private func isManaged(_ url: URL) -> Bool {
        let base = folder ?? ClipboardItem.imageDirectory
        return url.isFileURL && UUID(uuidString: url.lastPathComponent) != nil
            && url.deletingLastPathComponent().standardizedFileURL.path == base.standardizedFileURL.path
    }

    private func prepare(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    // Commit the index first. A failed write leaves both the displayed list and its files intact.
    @discardableResult
    mutating func replace(with proposed: [ClipboardItem]) -> Bool {
        guard canWrite else { return false }
        if let folder {
            do {
                try prepare(folder)
                try JSONEncoder().encode(proposed).write(to: folder.appendingPathComponent("index.json"), options: .atomic)
            } catch {
                self.error = "복사 기록을 저장하지 못해 변경을 취소했습니다."
                return false
            }
        }
        let removed = Set(items.compactMap(\.storedURL)).subtracting(proposed.compactMap(\.storedURL))
        items = proposed
        revision &+= 1
        error = nil
        for url in removed where isManaged(url) { removePayload(url) }
        return true
    }

    private mutating func removePayload(_ url: URL) {
        do { try FileManager.default.removeItem(at: url) }
        catch let problem as CocoaError where problem.code == .fileNoSuchFile { return }
        catch { self.error = "일부 복사 기록 파일을 디스크에서 지우지 못했습니다." }
    }

    mutating func record(_ payload: ClipboardItem.Payload) {
        guard canWrite else { return }
        // Reuse the existing file-backed item for identical bytes, even across text copies.
        // Different encodings still go through the pixel comparison above.
        var digest: SHA256.Digest?
        if case .image(let data) = payload { digest = SHA256.hash(data: data) }
        let cached = lastImage.flatMap { previous in
            previous.digest == digest ? items.first { $0.id == previous.id } : nil
        }
        guard let incoming = cached ?? ClipboardItem(payload: payload) else { return }
        let existing = items.first { $0.contentKey == incoming.contentKey && $0.pinned }
            ?? items.first { $0.contentKey == incoming.contentKey }
        var item = existing ?? incoming
        if existing == nil {
            do { item.payload = try store(payload) }
            catch { self.error = "복사 기록을 저장하지 못했습니다."; return }
        }
        item.date = Date()
        let cutoff = item.date.addingTimeInterval(-7 * 86400)
        var updated = items.filter { $0.contentKey != incoming.contentKey && ($0.pinned || $0.date >= cutoff) }
        updated.insert(item, at: 0)
        var bytes = updated.reduce(0) { $0 + $1.size }
        while updated.count > 100 || bytes > 32 * 1024 * 1024 {
            guard let index = updated.lastIndex(where: { !$0.pinned }) else { break }
            bytes -= updated.remove(at: index).size
        }
        let committed = replace(with: updated)
        if committed, let digest { lastImage = (digest, item.id) }
        // A newly staged file is not owned by the previous index, even if this copy failed.
        if existing == nil, let url = item.storedURL, !committed || !updated.contains(where: { $0.id == item.id }) {
            removePayload(url)
        }
    }

    private func store(_ payload: ClipboardItem.Payload) throws -> ClipboardItem.Payload {
        let directory = folder ?? ClipboardItem.imageDirectory
        let url = directory.appendingPathComponent(UUID().uuidString)
        let data: Data
        let stored: ClipboardItem.Payload
        switch payload {
        case .text(let text):
            guard folder != nil else { return payload }
            data = Data(text.utf8)
            stored = .textFile(url, data.count)
        case .image(let image):
            data = image
            stored = .imageFile(url, data.count)
        case .files(let urls):
            guard folder != nil else { return payload }
            data = try JSONEncoder().encode(urls)
            stored = .filesFile(url, data.count)
        default: return payload
        }
        try prepare(directory)
        try data.write(to: url, options: .atomic)
        return stored
    }
}

// Owned by the open clipboard panel. Full text is cached only during a search.
actor ClipboardSearch {
    struct Request: Equatable {
        let query: String
        let revision: Int
    }

    private var contents: [UUID: String] = [:]

    func matches(_ items: [ClipboardItem], query: String) throws -> Set<UUID> {
        try Task.checkCancellation()
        let ids = Set(items.map(\.id))
        guard !query.isEmpty else { contents.removeAll(); return ids }
        contents = contents.filter { ids.contains($0.key) }
        var matches = Set<UUID>()
        for item in items {
            try Task.checkCancellation()
            let text = contents[item.id] ?? item.searchableText
            contents[item.id] = text
            if text.localizedCaseInsensitiveContains(query) { matches.insert(item.id) }
        }
        return matches
    }

    func preview(_ item: ClipboardItem) -> String {
        if let text = contents[item.id] {
            return String(text.prefix(160)).replacingOccurrences(of: "\n", with: " ")
        }
        return item.title
    }

    func thumbnail(_ item: ClipboardItem) -> CGImage? {
        let source: CGImageSource?
        switch item.payload {
        case .imageFile(let url, _): source = CGImageSourceCreateWithURL(url as CFURL, nil)
        case .image(let data): source = CGImageSourceCreateWithData(data as CFData, nil)
        default: return nil
        }
        guard let source, !Task.isCancelled else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 128]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
