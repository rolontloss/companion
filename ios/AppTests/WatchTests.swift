import Foundation
import Testing
import WireKit
@testable import FMC_Companion

extension Watch {
    /// A `Watch` with a cache of its own in memory that publishes nothing: a test never touches the app's cache,
    /// widgets or Siri.
    static func isolated(build: BuildInfo = BuildInfo(nightly: false)) -> Watch {
        Watch(cache: WatchCache(inMemory: true), publishes: false, build: build)
    }
}

@MainActor @Suite struct WatchTests {
    let watchID = UUID(uuidString: "6B1F4C2A-0000-4000-8000-000000000001")!
    let kit = BuildInfo.Kit(date: "2027-01-02", sdkCommit: "f207fa317ef8380dcc3e38e995473867b089fcd8", stub: 73, loaderVersion: 15)

    private func state(stub: UInt32, build: String? = nil) -> LoaderState {
        var caps = Capabilities.derived(stub: stub, model: modelWp3)
        caps.build = build
        return LoaderState(stub: Stub(version: stub, abiMinor: 4, model: modelWp3), loader: nil,
                           apps: [0: PackageHeader(kind: 0, name: "clock", version: 1, crc: 7, size: 100)], capabilities: caps)
    }

    @Test func kitMatchByBuildThenStub() {
        let nightly = BuildInfo(nightly: true, kit: kit)
        #expect(nightly.match(state(stub: 72)) == .watchOlder)
        #expect(nightly.match(state(stub: 74)) == .watchNewer)
        #expect(nightly.match(state(stub: 73, build: "f207fa317ef83800")) == .otherBuild, "a build id of another commit")
        #expect(nightly.match(state(stub: 73, build: "f207fa317ef8380d")) == .same)
        #expect(nightly.match(state(stub: 73)) == .same, "no build id: the stub number decides")
        #expect(BuildInfo(nightly: false, kit: kit).match(state(stub: 72)) == .unknown, "a release build compares nothing")
        #expect(nightly.match(nil) == .unknown, "stock firmware")
    }

    @Test func buildInfoReadsTheBuildPhasesFile() throws {
        let json = #"{"nightly":true,"built":"2027-01-02T11:58:42Z","companion_commit":null,"kit":{"date":"2027-01-02","sdk_nightly":"f207fa31","stub":72,"loader_version":15},"apps_commit":"8c35e6fa"}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let info = try decoder.decode(BuildInfo.self, from: Data(json.utf8))
        #expect(info.nightly && info.kit?.stub == 72 && info.kit?.sdkCommit == "f207fa31" && info.appsCommit == "8c35e6fa")
        #expect(info.companionCommit == nil && info.built != nil)
    }

    @Test func facesActiveIndexesTheWholeList() {
        let faces = FacesOnWatch(faces: [11, 12], all: [9, 11, 12], header: "00 02 03", room: [2, 2], date: nil)
        #expect(faces.active == 12, "byte 1 counts the photo face too")
        #expect(faces.isFull)
        #expect(FacesOnWatch(faces: [11], all: [11], header: "00 05", room: nil).active == nil)
        #expect(!FacesOnWatch(faces: [11], all: [11], header: "", room: nil).isFull, "a list that may be cut is never full")
    }

    @Test func aReadIsKeptAndComesBackAtLaunch() {
        let cache = WatchCache(inMemory: true)
        let first = Watch(cache: cache, publishes: false)
        first.didRead(state(stub: 73, build: "d7fd54601361c368"), from: watchID)
        first.didReadFaces(FacesOnWatch(faces: [11], all: [11], header: "00 00", room: [1, 8]), from: watchID)
        #expect(cache.headers(watchID: watchID.uuidString)[0]?.crc == 7, "the header LIST compares")

        let next = Watch(cache: cache, publishes: false)
        #expect(next.phase == .idle)
        #expect(next.listedWatchID == watchID)
        #expect(next.listedLoader?.apps[0]?.name == "clock", "listed before Bluetooth answers")
        #expect(next.capabilities?.build == "d7fd54601361c368")
        #expect(next.faces.active == 11)
        #expect(next.loader == nil, "an install still waits for a real read")
    }

    @Test func aFailedReadListsNothing() {
        let watch = Watch.isolated()
        watch.didRead(state(stub: 73), from: watchID)
        watch.phase = .failed("gone")
        #expect(watch.listedLoader == nil)
        #expect(watch.problems.first?.fix == .connect)
    }

    @Test func fullWatchAndOlderKitAreProblems() {
        let watch = Watch.isolated(build: BuildInfo(nightly: true, kit: kit))
        var full = state(stub: 72)
        full.apps = Dictionary(uniqueKeysWithValues: (0..<full.slots).map { ($0, PackageHeader(kind: 0, name: "a\($0)", version: 1)) })
        watch.didRead(full, from: watchID)
        let fixes = watch.problems.map(\.fix)
        #expect(fixes.contains(.updateFirmware), "the watch runs stub 72, this build's kit is 73")
        #expect(fixes.contains(.manageApps))
    }
}
