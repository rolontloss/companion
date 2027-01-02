import Foundation
import Testing
@testable import FMC_Companion
@testable import WireKit

/// A firmware picked in Files, up to the checklist: nothing here touches a watch.
@MainActor @Suite(.serialized) struct FirmwareFileTests {
    private var model: FirmwareModel { .shared }

    /// WireKit's own synthetic images.
    private func image(_ name: String) throws -> Data {
        struct Vectors: Decodable { struct Image: Decodable { let name, hex: String }; let images: [Image] }
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../WireKit/Tests/WireKitTests/ota-vectors.json")
        let images = try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url)).images
        return try #require(images.first { $0.name == name }.flatMap { Data(hex: $0.hex) })
    }

    private func pick(_ d: Data, size: Int? = nil) async throws -> FirmwareModel.Release? {
        let url = FileManager.default.temporaryDirectory.appending(path: "mine.bin")
        defer { try? FileManager.default.removeItem(at: url) }
        try d.write(to: url)
        if let size { let f = try FileHandle(forWritingTo: url); try f.truncate(atOffset: UInt64(size)); try f.close() }
        model.fileError = nil
        return await model.pick(url, Watch.isolated())
    }

    @Test func aWholeImageForThisWatch() async throws {
        let fw = try #require(await pick(image("ok")))
        #expect(model.fileError == nil && model.picked?.info.board == otaBoard)
        #expect(fw.line == "file:mine.bin" && fw.version == "1.00_2611180000 · 0x10002")
        // the risk, and the faces an older firmware can't draw
        #expect(model.switchWarnings(fw, nil).count == 2)
        model.dropPicked()
        #expect(model.picked == nil)
    }

    @Test func refusals() async throws {
        #expect(try await pick(image("watch_3_pro")) == nil)
        #expect(model.fileError?.contains("Watch 3 Pro") == true)
        #expect(try await pick(image("ok").dropLast()) == nil)
        #expect(model.fileError?.contains("mine.bin") == true)
        #expect(try await pick(Data("not a firmware".utf8)) == nil)
        #expect(try await pick(image("ok"), size: otaMaxBytes + 1) == nil)
        #expect(model.fileError?.contains("too big") == true)
        #expect(model.picked == nil)
    }
}
