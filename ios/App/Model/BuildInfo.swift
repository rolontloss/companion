import Foundation
import WireKit

/// What this copy of the app was built from. A nightly build carries `BuildInfo.json`, written by the build phase from
/// the night's firmware kit (`FMC_KIT_JSON`) and the commits of the apps and companion checkouts; a release build has
/// none.
struct BuildInfo: Decodable, Equatable {
    /// The firmware kit a nightly build was made for: cmf-watch-sdk's `KIT.json` of the same night.
    struct Kit: Decodable, Equatable {
        var date: String
        /// The SDK commit the kit's firmware was built from.
        var sdkCommit: String
        var stub: UInt32
        var loaderVersion: UInt32?

        enum CodingKeys: String, CodingKey {
            case date, stub
            case sdkCommit = "sdk_nightly"
            case loaderVersion = "loader_version"
        }
    }

    var nightly: Bool
    var kit: Kit?
    /// The fmctools/apps commit (rolontloss fork) whose settings pages are in `SettingsPages/`.
    var appsCommit: String?
    var companionCommit: String?
    /// When the build ran.
    var built: Date?

    enum CodingKeys: String, CodingKey {
        case nightly, kit, built
        case appsCommit = "apps_commit"
        case companionCommit = "companion_commit"
    }

    /// This app's: the bundled file, else a release (or a nightly built without a kit).
    static let current: BuildInfo = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let url = Bundle.main.url(forResource: "BuildInfo", withExtension: "json"),
           let data = try? Data(contentsOf: url), let info = try? decoder.decode(BuildInfo.self, from: data) {
            return info
        }
        return BuildInfo(nightly: isNightlyBuild)
    }()

    init(nightly: Bool, kit: Kit? = nil, appsCommit: String? = nil, companionCommit: String? = nil, built: Date? = nil) {
        (self.nightly, self.kit, self.appsCommit, self.companionCommit, self.built) = (nightly, kit, appsCommit, companionCommit, built)
    }

    /// The watch's firmware against the kit this build was made for.
    enum KitMatch: Equatable {
        /// The watch runs this build's kit.
        case same
        /// The watch's firmware is older than the kit: updating the watch fixes it.
        case watchOlder
        /// The watch's firmware is newer than the kit: a newer nightly of the app follows it.
        case watchNewer
        /// The same stub number from another SDK commit.
        case otherBuild
        /// Nothing to compare: a release build, stock firmware, figOS.
        case unknown
    }

    /// Compares the watch with the kit: by the firmware build id the watch reports (stub 73 and later), else by the
    /// stub number.
    func match(_ watch: LoaderState?) -> KitMatch {
        guard nightly, let kit, let watch, !watch.figos else { return .unknown }
        if watch.stub.version < kit.stub { return .watchOlder }
        if watch.stub.version > kit.stub { return .watchNewer }
        if let build = watch.capabilities.build, !kit.sdkCommit.lowercased().hasPrefix(build.lowercased()) { return .otherBuild }
        return .same
    }

    /// The short form of a commit, as GitHub shows it.
    static func short(_ commit: String?) -> String? { commit.map { String($0.prefix(7)) } }
}
