import Foundation
import SwiftUI
import UniformTypeIdentifiers
import WireKit

private let documentPageSize = 15
private let documentNameMax = 48
private let documentPreviewMax = 48
private let documentReadRecord = 120
private let documentReadMax = 2400
private let documentContentMax = 32 * 121 - 36
private let documentMax = 65_536
private let opKeep = 128

private let allowedExtensions: [String] = [".markdown", ".md", ".txt"]

private func isAllowedName(_ name: String) -> Bool {
    let lower = name.lowercased()
    return allowedExtensions.contains { lower.hasSuffix($0) }
}

private func extensionOf(_ name: String) -> String {
    let lower = name.lowercased()
    return allowedExtensions.first { lower.hasSuffix($0) } ?? ".md"
}

private func utf8Prefix(_ text: String, _ maxBytes: Int) -> String {
    var bytes = 0
    var end = text.unicodeScalars.startIndex
    for scalar in text.unicodeScalars {
        let len = scalar.utf8.count
        if bytes + len > maxBytes { break }
        bytes += len
        end = text.unicodeScalars.index(after: end)
    }
    return String(text.unicodeScalars[..<end])
}

private func clipNameKeepingExt(_ name: String) -> String {
    if name.utf8.count <= documentNameMax { return name }
    guard isAllowedName(name) else { return utf8Prefix(name, documentNameMax) }
    let ext = extensionOf(name)
    let stem = String(name.dropLast(ext.count))
    return utf8Prefix(stem, documentNameMax - ext.utf8.count) + ext
}

private func normalizedName(_ proposed: String) -> String {
    let cleaned = proposed
        .unicodeScalars
        .map { CharacterSet.controlCharacters.contains($0) || $0 == "/" || $0 == "\\" ? " " : String($0) }
        .joined()
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .trimmingCharacters(in: CharacterSet(charactersIn: "."))
    let base = cleaned.isEmpty ? "Note" : cleaned
    let withExt = isAllowedName(base) ? base : "\(base).md"
    let ext = extensionOf(withExt)
    let stem = String(withExt.dropLast(ext.count))
    let clipped = utf8Prefix(stem, documentNameMax - ext.utf8.count)
    return (clipped.isEmpty ? "Note" : clipped) + ext
}

private func previewOf(_ data: Data) -> String {
    guard let rawText = String(data: data, encoding: .utf8) else { return "" }
    let text = rawText.hasPrefix("\u{FEFF}") ? String(rawText.dropFirst()) : rawText
    let dateRegex = try? NSRegularExpression(pattern: "^[A-Z][a-z]+ [0-9]{1,2}, [0-9]{4}$")
    for rawLine in text.split(whereSeparator: \.isNewline) {
        let line = rawLine.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("<!--") { continue }
        if let dateRegex {
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            if dateRegex.firstMatch(in: line, range: range) != nil { continue }
        }
        return utf8Prefix(line, documentPreviewMax)
    }
    return ""
}

private func fnv1a32(_ data: Data) -> UInt32 {
    data.reduce(0x811C_9DC5 as UInt32) { ($0 ^ UInt32($1)) &* 0x0100_0193 }
}

private func randomHexID() -> String {
    let uuid = UUID().uuid
    return withUnsafeBytes(of: uuid) { Data($0) }.docHex
}

private func le32Bytes(_ value: UInt32) -> Data {
    Data((0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
}

private func readLE32(_ data: Data, at offset: Int) -> UInt32 {
    (0..<4).reduce(0 as UInt32) { $0 | UInt32(data[data.startIndex + offset + $1]) << ($1 * 8) }
}

private extension Data {
    var docHex: String { map { String(format: "%02x", $0) }.joined() }

    init(docHex: String) {
        self.init()
        var index = docHex.startIndex
        while index < docHex.endIndex {
            let next = docHex.index(index, offsetBy: 2)
            if let byte = UInt8(docHex[index..<next], radix: 16) { append(byte) }
            index = next
        }
    }
}

actor Documents {
    static let shared = Documents()

    private struct Folder: Codable {
        let path: String
        let name: String
        let bookmark: Data

        func access<T>(_ action: (URL) throws -> T) throws -> T {
            var stale = false
            let url = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
            guard !stale, url.startAccessingSecurityScopedResource() else {
                throw RPCStatus.unavailable
            }
            defer { url.stopAccessingSecurityScopedResource() }
            return try action(url)
        }
    }

    private struct Mapping: Codable {
        let id: String
        var filename: String
        var name: String
        var deleted: Bool
    }

    private struct Op: Codable {
        let op: String
        var done: Bool
        let id: String
        let rev: UInt32
        let name: String
        let kind: String
    }

    private struct PackageState: Codable {
        var folder: Folder?
        var mappings: [Mapping] = []
        var ops: [Op] = []
        var migratedLegacy = false
    }

    private struct Snapshot {
        let token: UInt32
        let entries: [Data]
    }

    private let fm = FileManager.default
    private var states: [String: PackageState] = [:]
    private var snapshots: [String: Snapshot] = [:]

    private func rootDirectory() throws -> URL {
        var dir = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Documents", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try dir.setResourceValues(values)
        return dir
    }

    private func stateFile(_ package: String) throws -> URL {
        let safe = package.map { c -> Character in
            c.isASCII && (c.isLetter || c.isNumber || c == "." || c == "_" || c == "-") ? c : "_"
        }
        return try rootDirectory().appendingPathComponent(String(safe) + ".json")
    }

    private func loadState(_ package: String) -> PackageState {
        if let cached = states[package] { return cached }
        var state: PackageState
        if let url = try? stateFile(package), let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(PackageState.self, from: data) {
            state = decoded
        } else {
            state = PackageState()
        }
        if state.folder == nil, !state.migratedLegacy, let url = LegacyFolder.source(package, fm) {
            state.migratedLegacy = true
            if let data = try? Data(contentsOf: url), let folder = try? JSONDecoder().decode(Folder.self, from: data) {
                state.folder = folder
                do {
                    try saveState(package, state)
                    try? fm.removeItem(at: url)
                } catch { state.migratedLegacy = false }
            }
        }
        states[package] = state
        return state
    }

    private enum LegacyFolder {
        static func source(_ package: String, _ fm: FileManager) -> URL? {
            guard package == "dictate", let support = try? fm.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false
            ) else { return nil }
            return support.appendingPathComponent("Dictate", isDirectory: true).appendingPathComponent("folder.json")
        }
    }

    private func saveState(_ package: String, _ state: PackageState) throws {
        var trimmed = state
        let retainedIDs = Set(trimmed.ops.suffix(opKeep).map(\.id))
        let live = trimmed.mappings.filter { !$0.deleted }
        let tombstones = trimmed.mappings.filter { $0.deleted }
        var keptTombstones: [Mapping] = []
        var seen: Set<String> = []
        for m in tombstones.filter({ retainedIDs.contains($0.id) }) + tombstones.filter({ !retainedIDs.contains($0.id) }).suffix(opKeep) {
            if seen.insert(m.id).inserted { keptTombstones.append(m) }
        }
        trimmed.mappings = live + keptTombstones
        trimmed.ops = Array(trimmed.ops.suffix(opKeep))
        let url = try stateFile(package)
        try JSONEncoder().encode(trimmed).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        states[package] = trimmed
    }

    func folderName(_ package: String) -> String? {
        loadState(package).folder?.name
    }

    func select(_ package: String, url: URL) throws -> String {
        guard url.startAccessingSecurityScopedResource() else {
            throw CocoaError(.fileReadNoPermission)
        }
        defer { url.stopAccessingSecurityScopedResource() }
        let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        let path = url.standardizedFileURL.path
        let name = url.lastPathComponent
        var state = loadState(package)
        if state.folder?.path != path {
            state.mappings = []
            state.ops = []
            snapshots[package] = nil
        }
        state.folder = Folder(path: path, name: name, bookmark: bookmark)
        try saveState(package, state)
        return name
    }

    func reset(_ package: String) {
        if let url = LegacyFolder.source(package, fm) { try? fm.removeItem(at: url) }
        states[package] = nil
        snapshots[package] = nil
        if let url = try? stateFile(package) {
            try? fm.removeItem(at: url)
        }
    }

    func handle(_ package: String, method: UInt8, args: Data) throws -> [Data] {
        var state = loadState(package)
        guard let folder = state.folder else { throw RPCStatus.unavailable }

        switch method {
        case RPCMethod.docList:
            return try list(package, state: &state, folder: folder, args: args)
        case RPCMethod.docRead:
            return try read(state: state, folder: folder, args: args)
        case RPCMethod.docCreate:
            return try create(package, state: &state, folder: folder, args: args)
        case RPCMethod.docWrite, RPCMethod.docAppend:
            return try mutate(package, state: &state, folder: folder, append: method == RPCMethod.docAppend, args: args)
        case RPCMethod.docDelete:
            return try delete(package, state: &state, folder: folder, args: args)
        default:
            throw RPCStatus.badRequest
        }
    }

    private func list(_ package: String, state: inout PackageState, folder: Folder, args: Data) throws -> [Data] {
        guard args.count == 8 else { throw RPCStatus.badRequest }
        let offset = Int(readLE32(args, at: 0))
        let requestedToken = readLE32(args, at: 4)
        let snap: Snapshot
        if requestedToken == 0 {
            snap = try scan(package, state: &state, folder: folder)
            snapshots[package] = snap
        } else if let existing = snapshots[package], existing.token == requestedToken {
            snap = existing
        } else {
            throw RPCStatus.conflict
        }
        guard offset >= 0, offset <= snap.entries.count else { throw RPCStatus.badRequest }
        let page = Array(snap.entries.dropFirst(offset).prefix(documentPageSize))
        let head = le32Bytes(UInt32(snap.entries.count)) + le32Bytes(snap.token)
        return [head] + page
    }

    private func scan(_ package: String, state: inout PackageState, folder: Folder) throws -> Snapshot {
        let files: [URL]
        do {
            files = try folder.access { dir in
                try coordinatedRead(dir) { root in
                    try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey])
                        .filter { url in
                            isAllowedName(url.lastPathComponent) &&
                                (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                        }
                        .sorted { lhs, rhs in
                            let l = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                            let r = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                            return l == r ? lhs.lastPathComponent < rhs.lastPathComponent : l > r
                        }
                }
            }
        } catch let status as RPCStatus {
            throw status
        } catch {
            throw RPCStatus.unavailable
        }

        let presentNames = Set(files.map(\.lastPathComponent))
        state.mappings.removeAll { !$0.deleted && !presentNames.contains($0.filename) }

        var entries: [Data] = []
        for url in files {
            let filename = url.lastPathComponent
            let clipped = clipNameKeepingExt(filename)
            let id: String
            if let idx = state.mappings.firstIndex(where: { $0.filename == filename && !$0.deleted }) {
                state.mappings[idx].name = clipped
                id = state.mappings[idx].id
            } else {
                id = randomHexID()
                state.mappings.append(Mapping(id: id, filename: filename, name: clipped, deleted: false))
            }
            guard let bytes = try? readFile(folder: folder, filename: filename),
                  bytes.count <= documentMax,
                  String(data: bytes, encoding: .utf8) != nil else { continue }
            let preview = previewOf(bytes)
            entries.append(entryRecord(id: id, rev: fnv1a32(bytes), name: clipped, preview: preview))
        }
        try? saveState(package, state)
        var token = UInt32.random(in: 1...UInt32.max)
        if token == 0 { token = 1 }
        return Snapshot(token: token, entries: entries)
    }

    private func read(state: PackageState, folder: Folder, args: Data) throws -> [Data] {
        guard args.count == 20 else { throw RPCStatus.badRequest }
        let id = args.prefix(16).docHex
        let requestedOffset = Int(readLE32(args, at: 16))
        guard let mapping = state.mappings.first(where: { $0.id == id && !$0.deleted }) else {
            throw RPCStatus.notFound
        }
        guard let bytes = try readFile(folder: folder, filename: mapping.filename) else {
            throw RPCStatus.notFound
        }
        guard bytes.count <= documentMax, String(data: bytes, encoding: .utf8) != nil else {
            throw RPCStatus.unavailable
        }
        guard requestedOffset >= 0, requestedOffset <= bytes.count else {
            throw RPCStatus.badRequest
        }
        var start = requestedOffset
        while start > 0 && start < bytes.count && (bytes[start] & 0xC0) == 0x80 {
            start -= 1
        }
        var end = min(start + documentReadMax, bytes.count)
        while end < bytes.count && (bytes[end] & 0xC0) == 0x80 {
            end -= 1
        }
        let head = Data([end < bytes.count ? 1 : 0]) + le32Bytes(UInt32(start)) + le32Bytes(fnv1a32(bytes))
        let chunks = stride(from: start, to: end, by: documentReadRecord).map {
            Data(bytes[$0..<min($0 + documentReadRecord, end)])
        }
        return [head] + chunks
    }

    private func create(_ package: String, state: inout PackageState, folder: Folder, args: Data) throws -> [Data] {
        guard args.count >= 17 else { throw RPCStatus.badRequest }
        let op = args.prefix(16).docHex
        let nameLen = Int(args[args.startIndex + 16])
        guard (1...96).contains(nameLen), args.count == 17 + nameLen,
              let proposed = String(data: args.dropFirst(17), encoding: .utf8) else {
            throw RPCStatus.badRequest
        }
        if let done = completedOp(package, state: &state, folder: folder, op: op) { return done }

        let finalName = try uniqueName(folder: folder, wanted: normalizedName(proposed))
        let id = randomHexID()
        state.ops.removeAll { $0.op == op }
        state.ops.append(Op(op: op, done: false, id: id, rev: 0, name: finalName, kind: "create"))
        try saveState(package, state)

        do {
            try folder.access { dir in
                try coordinatedWrite(dir.appendingPathComponent(finalName), options: .forReplacing) { url in
                    try Data().write(to: url, options: .withoutOverwriting)
                }
            }
        } catch let status as RPCStatus {
            throw status
        } catch {
            throw RPCStatus.unavailable
        }

        let created = (try? readFile(folder: folder, filename: finalName)) ?? Data()
        let rev = fnv1a32(created)
        state.mappings.append(Mapping(id: id, filename: finalName, name: finalName, deleted: false))
        state.ops.removeAll { $0.op == op }
        state.ops.append(Op(op: op, done: true, id: id, rev: rev, name: finalName, kind: "create"))
        try saveState(package, state)
        return [changeRecord(id: id, rev: rev, name: finalName)]
    }

    private func mutate(_ package: String, state: inout PackageState, folder: Folder, append: Bool, args: Data) throws -> [Data] {
        guard args.count >= 36, args.count <= 36 + documentContentMax else { throw RPCStatus.badRequest }
        let op = args.prefix(16).docHex
        let id = args.subdata(in: 16..<32).docHex
        let expectedRev = readLE32(args, at: 32)
        let content = args.dropFirst(36)
        if let done = completedOp(package, state: &state, folder: folder, op: op) { return done }

        guard let mapping = state.mappings.first(where: { $0.id == id && !$0.deleted }) else {
            throw RPCStatus.notFound
        }
        guard let current = try readFile(folder: folder, filename: mapping.filename) else {
            throw RPCStatus.notFound
        }
        guard fnv1a32(current) == expectedRev else {
            throw RPCStatus.conflict
        }
        guard String(data: current, encoding: .utf8) != nil,
              String(data: content, encoding: .utf8) != nil else {
            throw RPCStatus.badRequest
        }
        let next = append ? (current + content) : Data(content)
        guard next.count <= documentMax else {
            throw RPCStatus.tooLarge
        }
        let rev = fnv1a32(next)
        state.ops.removeAll { $0.op == op }
        state.ops.append(Op(op: op, done: false, id: id, rev: rev, name: mapping.name, kind: append ? "append" : "write"))
        try saveState(package, state)

        do {
            try folder.access { dir in
                try coordinatedWrite(dir.appendingPathComponent(mapping.filename), options: .forReplacing) { url in
                    try next.write(to: url, options: .atomic)
                }
            }
        } catch let status as RPCStatus {
            throw status
        } catch {
            throw RPCStatus.unavailable
        }

        guard let verified = try readFile(folder: folder, filename: mapping.filename), verified == next else {
            throw RPCStatus.unavailable
        }
        if let idx = state.ops.firstIndex(where: { $0.op == op }) {
            state.ops[idx].done = true
        }
        try saveState(package, state)
        return [changeRecord(id: id, rev: rev, name: mapping.name)]
    }

    private func delete(_ package: String, state: inout PackageState, folder: Folder, args: Data) throws -> [Data] {
        guard args.count == 36 else { throw RPCStatus.badRequest }
        let op = args.prefix(16).docHex
        let id = args.subdata(in: 16..<32).docHex
        let expectedRev = readLE32(args, at: 32)
        if let done = completedOp(package, state: &state, folder: folder, op: op) { return done }

        guard let idx = state.mappings.firstIndex(where: { $0.id == id && !$0.deleted }) else {
            throw RPCStatus.notFound
        }
        let filename = state.mappings[idx].filename
        guard let current = try readFile(folder: folder, filename: filename) else {
            throw RPCStatus.notFound
        }
        guard fnv1a32(current) == expectedRev else {
            throw RPCStatus.conflict
        }

        state.ops.removeAll { $0.op == op }
        state.ops.append(Op(op: op, done: false, id: id, rev: 0, name: "", kind: "delete"))
        state.mappings[idx].deleted = true
        try saveState(package, state)

        do {
            try folder.access { dir in
                try coordinatedWrite(dir.appendingPathComponent(filename), options: .forDeleting) { url in
                    try fm.removeItem(at: url)
                }
            }
        } catch {
            state.mappings[idx].deleted = false
            state.ops.removeAll { $0.op == op }
            try? saveState(package, state)
            throw RPCStatus.unavailable
        }

        if let opIdx = state.ops.firstIndex(where: { $0.op == op }) {
            state.ops[opIdx].done = true
        }
        try saveState(package, state)
        return [changeRecord(id: id, rev: 0, name: "")]
    }

    private func completedOp(_ package: String, state: inout PackageState, folder: Folder, op: String) -> [Data]? {
        guard let idx = state.ops.firstIndex(where: { $0.op == op }) else { return nil }
        var entry = state.ops[idx]
        if !entry.done {
            switch entry.kind {
            case "write", "append":
                guard let m = state.mappings.first(where: { $0.id == entry.id && !$0.deleted }),
                      let current = try? readFile(folder: folder, filename: m.filename),
                      fnv1a32(current) == entry.rev else { return nil }
                entry.done = true
                state.ops[idx] = entry
                try? saveState(package, state)
            case "delete":
                guard let m = state.mappings.first(where: { $0.id == entry.id }),
                      (try? readFile(folder: folder, filename: m.filename)) == nil else { return nil }
                entry.done = true
                state.ops[idx] = entry
                try? saveState(package, state)
            default:
                return nil
            }
        }
        return entry.kind == "delete"
            ? [changeRecord(id: entry.id, rev: 0, name: "")]
            : [changeRecord(id: entry.id, rev: entry.rev, name: entry.name)]
    }

    private func readFile(folder: Folder, filename: String) throws -> Data? {
        do {
            return try folder.access { dir in
                do {
                    return try coordinatedRead(dir.appendingPathComponent(filename)) { try Data(contentsOf: $0) }
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                    return nil
                }
            }
        } catch let status as RPCStatus {
            throw status
        } catch {
            throw RPCStatus.unavailable
        }
    }

    private func uniqueName(folder: Folder, wanted: String) throws -> String {
        do {
            return try folder.access { dir in
                try coordinatedRead(dir) { root in
                    let existing = Set((try? fm.contentsOfDirectory(atPath: root.path)) ?? [])
                    if !existing.contains(wanted) { return wanted }
                    let ext = extensionOf(wanted)
                    let stem = String(wanted.dropLast(ext.count))
                    var suffixNum = 2
                    while true {
                        let suffix = "-\(suffixNum)"
                        let candidate = utf8Prefix(stem, documentNameMax - ext.utf8.count - suffix.utf8.count) + suffix + ext
                        if !existing.contains(candidate) { return candidate }
                        suffixNum += 1
                    }
                }
            }
        } catch let status as RPCStatus {
            throw status
        } catch {
            throw RPCStatus.unavailable
        }
    }

    private func entryRecord(id: String, rev: UInt32, name: String, preview: String) -> Data {
        let nameBytes = Data(utf8Prefix(name, documentNameMax).utf8)
        let previewBytes = Data(utf8Prefix(preview, documentPreviewMax).utf8)
        return Data(docHex: id) + le32Bytes(rev)
            + Data([UInt8(nameBytes.count)]) + nameBytes
            + Data([UInt8(previewBytes.count)]) + previewBytes
    }

    private func changeRecord(id: String, rev: UInt32, name: String) -> Data {
        let nameBytes = Data(utf8Prefix(name, documentNameMax).utf8)
        return Data([0]) + Data(docHex: id) + le32Bytes(rev) + Data([UInt8(nameBytes.count)]) + nameBytes
    }
}

private func coordinatedRead<T>(_ url: URL, _ read: (URL) throws -> T) throws -> T {
    var error: NSError?
    var result: Result<T, Error>?
    NSFileCoordinator().coordinate(readingItemAt: url, error: &error) { item in
        result = Result { try read(item) }
    }
    if let error { throw error }
    guard let result else { throw CocoaError(.fileReadUnknown) }
    return try result.get()
}

private func coordinatedWrite<T>(_ url: URL, options: NSFileCoordinator.WritingOptions,
                                 _ write: (URL) throws -> T) throws -> T {
    var error: NSError?
    var result: Result<T, Error>?
    NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &error) { item in
        result = Result { try write(item) }
    }
    if let error { throw error }
    guard let result else { throw CocoaError(.fileWriteUnknown) }
    return try result.get()
}

struct DocumentFolderSection: View {
    let package: String
    @State private var picker = false
    @State private var folderName: String?
    @State private var failed = false

    var body: some View {
        LabeledContent("Documents folder", value: folderName ?? String(localized: "No folder selected"))
            .font(.body)
            .task { folderName = await Documents.shared.folderName(package) }
        if failed {
            Text("Couldn't save the selected folder.")
                .font(.footnote)
                .foregroundStyle(Color.fmcWarning)
        }
        Button("Choose folder") { picker = true }
            .buttonStyle(.primary)
            .fileImporter(isPresented: $picker, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result {
                    Task {
                        do {
                            folderName = try await Documents.shared.select(package, url: url)
                            failed = false
                        } catch {
                            failed = true
                        }
                    }
                }
            }
        Text("Choosing a folder allows this watch app to read, create, edit, and delete supported text files (.md, .markdown, .txt) already in that folder.")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}
