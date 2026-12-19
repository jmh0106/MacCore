import AppKit

@main enum ClipboardPersistenceChecks {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MacCore-clipboard-check-\(UUID().uuidString)")
        let suite = "MacCore.ClipboardChecks.\(UUID().uuidString)"
        let prefs = UserDefaults(suiteName: suite)!
        prefs.set(true, forKey: "clipboardEnabled")
        defer { try? FileManager.default.removeItem(at: directory); prefs.removePersistentDomain(forName: suite) }
        let board = NSPasteboard(name: NSPasteboard.Name("MacCore-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        var model: AppModel? = AppModel(startMonitoring: false, clipboardPreferences: prefs, clipboardDirectory: directory)
        @MainActor func copyText(_ text: String) {
            repeat {
                board.clearContents()
                board.setString(text, forType: .string)
            } while board.changeCount == NSPasteboard.general.changeCount
            model!.recordClipboard(from: board, source: "test.editor")
        }
        copyText("첫 번째")
        model!.clipboard[0].pinned = true
        let textURL = model!.clipboard[0].storedURL!
        assert(model!.clipboard[0].text == "첫 번째" && FileManager.default.fileExists(atPath: textURL.path))
        copyText("두 번째")
        copyText("첫 번째")
        assert(model!.clipboard.count == 2 && model!.clipboard[0].pinned && model!.clipboard[0].storedURL == textURL)
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            NSColor.systemBlue.setFill(); rect.fill(); return true
        }
        board.clearContents(); board.setData(image.tiffRepresentation!, forType: .tiff)
        model!.recordClipboard(from: board, source: "test.editor")
        let imageURL = model!.clipboard[0].storedURL!
        let original = URL(fileURLWithPath: "/tmp/example-clipboard-file")
        board.clearContents(); board.writeObjects([original as NSURL])
        model!.recordClipboard(from: board, source: "test.editor")
        let fileURL = model!.clipboard[0].storedURL!
        assert(model!.clipboard[0].files == [original])
        model = nil
        let restored = AppModel(startMonitoring: false, clipboardPreferences: prefs, clipboardDirectory: directory)
        assert(restored.clipboard.count == 4 && restored.clipboard.contains { $0.text == "첫 번째" && $0.pinned })
        assert(restored.clipboard.contains { $0.storedURL == imageURL && $0.image != nil })
        assert(restored.clipboard.contains { $0.storedURL == fileURL && $0.files == [original] })
        let search = ClipboardSearch()
        let textMatches = try await search.matches(restored.clipboard, query: "첫 번")
        assert(textMatches.count == 1 && textMatches.contains(restored.clipboard.first(where: { $0.pinned })!.id))
        let fileMatches = try await search.matches(restored.clipboard, query: "EXAMPLE-clipboard")
        assert(fileMatches.count == 1)
        let longText = ClipboardItem(payload: .text(String(repeating: "x", count: 180) + "검색 대상"))!
        let longMatches = try await search.matches([longText], query: "검색 대상")
        assert(longMatches == [longText.id], "Search must include text beyond the row preview")
        let cleared = try await search.matches([], query: "")
        assert(cleared.isEmpty)

        let index = directory.appendingPathComponent("index.json")
        let backup = directory.appendingPathComponent("original-index")
        let ids = restored.clipboard.map(\.id)
        let before = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        // Force the atomic replacement to fail without changing the real user's permissions.
        try FileManager.default.moveItem(at: index, to: backup)
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: false)
        try Data([1]).write(to: index.appendingPathComponent("block"))
        restored.clipboard.removeFirst()
        assert(restored.history.error != nil && restored.clipboard.map(\.id) == ids)
        restored.clipboard.removeAll()
        assert(restored.clipboard.map(\.id) == ids && FileManager.default.fileExists(atPath: textURL.path))
        let oldPin = restored.clipboard[0].pinned
        restored.clipboard[0].pinned.toggle()
        assert(restored.clipboard[0].pinned == oldPin)
        repeat {
            board.clearContents()
            board.setString("failed insert", forType: .string)
        } while board.changeCount == NSPasteboard.general.changeCount
        restored.recordClipboard(from: board, source: "test.editor")
        assert(restored.clipboard.map(\.id) == ids)
        try FileManager.default.removeItem(at: index)
        try FileManager.default.moveItem(at: backup, to: index)
        let after = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        assert(before == after, "Failed inserts must not leak a staged file")
        let reopened = AppModel(startMonitoring: false, clipboardPreferences: prefs, clipboardDirectory: directory)
        assert(reopened.clipboard.map(\.id) == ids)
        restored.clipboard.removeAll()
        assert(restored.history.error == nil)
        assert(!FileManager.default.fileExists(atPath: textURL.path) && !FileManager.default.fileExists(atPath: imageURL.path) && !FileManager.default.fileExists(atPath: fileURL.path))
        let empty = AppModel(startMonitoring: false, clipboardPreferences: prefs, clipboardDirectory: directory)
        assert(empty.clipboard.isEmpty)
        let damaged = Data("invalid".utf8)
        try damaged.write(to: index)
        let broken = AppModel(startMonitoring: false, clipboardPreferences: prefs, clipboardDirectory: directory)
        board.clearContents(); board.setString("새 기록", forType: .string)
        broken.recordClipboard(from: board, source: "test.editor")
        let retainedIndex = try Data(contentsOf: index)
        assert(broken.clipboard.isEmpty && retainedIndex == damaged,
               "Unreadable history must not be overwritten by a new copy")
        print("PASS: file-backed text, image and files; deduplication, pins, reload and deletion")
    }
}
