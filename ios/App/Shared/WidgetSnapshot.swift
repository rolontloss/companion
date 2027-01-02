import Foundation
import Security

/// What the widgets show while the app is closed: the app writes it after each read of the watch, into the keychain
/// group the app and the widget extension share, and asks WidgetKit to draw again.
struct WidgetSnapshot: Codable, Equatable {
    var connected: Bool
    /// The watch's name, as Nothing X shows it.
    var watchName: String?
    var lastRead: Date?
    /// The face on the watch's screen, as last read.
    var faceName: String?
    var appsUsed: Int?
    var appSlots: Int?
    /// The first problem's title and how many there are.
    var problem: String?
    var problemCount: Int
    /// The stub release on the watch; nil for stock firmware.
    var stub: UInt32?

    /// A snapshot for the widget gallery and for a phone that never read a watch.
    static let placeholder = WidgetSnapshot(connected: true, watchName: "Watch 3 Pro", lastRead: .now, faceName: "Aurora",
                                            appsUsed: 12, appSlots: 128, problem: nil, problemCount: 0, stub: 73)

    /// The keychain group both targets share (`FMCSharedKeychain` in their Info.plist, set from
    /// `$(AppIdentifierPrefix)$(APP_BUNDLE_ID).shared`). A keychain group needs nothing registered on the developer
    /// portal, where an App Group does.
    static var accessGroup: String? { Bundle.main.object(forInfoDictionaryKey: "FMCSharedKeychain") as? String }

    private static func query(_ group: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "widget-snapshot",
         kSecAttrAccount as String: "watch", kSecAttrAccessGroup as String: group]
    }

    /// The last one the app wrote; nil before the first read.
    static func load() -> WidgetSnapshot? {
        guard let group = accessGroup else { return nil }
        var q = query(group)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    /// Keeps it for the widgets, readable after the phone's first unlock; false when it couldn't.
    @discardableResult func write() -> Bool {
        guard let group = Self.accessGroup, let data = try? JSONEncoder().encode(self) else { return false }
        let q = Self.query(group)
        let update: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        var status = SecItemUpdate(q as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(q.merging(update) { $1 } as CFDictionary, nil)
        }
        return status == errSecSuccess
    }
}
