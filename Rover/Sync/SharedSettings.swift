import Foundation

/// Where Rover's settings and local copy live. On iPhone that's the app group, so the
/// widget, the share extension and Siri see the same connections as the app. On the Mac
/// (no app group) it's the usual place, so nothing moves.
nonisolated enum AppGroup {
    /// `group.…rover`, from Info.plist; nil when this build has no app group.
    static let identifier: String? = {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "RoverAppGroup") as? String,
              !group.isEmpty, !group.hasPrefix("$(") else { return nil }
        return group
    }()

    nonisolated(unsafe) static let defaults: UserDefaults = identifier.flatMap(UserDefaults.init(suiteName:)) ?? .standard

    static var container: URL? {
        identifier.flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
    }
}

extension UserDefaults {
    /// Rover's settings (see `AppGroup`).
    nonisolated static var rover: UserDefaults { AppGroup.defaults }
}

/// Keeps the connection settings the same on the Mac and the iPhone through iCloud
/// key-value storage. The tokens themselves sync through iCloud Keychain (see `Keychain`).
///
/// iCloud's copy wins when both have one, so a new iPhone takes the Mac's setup; a setting
/// only one side has is sent to iCloud. A removed setting (Disconnect) is removed everywhere.
@MainActor
final class CloudSettings {
    /// Settings that describe a connection or a choice worth having on both devices. Not
    /// Reminders (lists differ per device) or window and text size.
    static let keys: Set<String> = [
        "jira.site", "jira.email", "jira.accountID", "jira.displayName", "jira.filter", "jira.hiddenTypes",
        "slack.workspace", "slack.user", "slack.userID", "slack.lists", "slack.autoAssign", "slack.knownItems",
        "create.lastSource", "quickAdd.source",
    ]
    /// Families of settings, such as the last project used per source.
    static let prefixes = ["create.lastTarget.", "create.lastKind.", "quickAdd.target."]

    static func isSynced(_ key: String) -> Bool {
        keys.contains(key) || prefixes.contains { key.hasPrefix($0) }
    }

    /// Called with the settings that changed on the other device.
    var onChange: ((Set<String>) -> Void)?

    private let defaults: UserDefaults
    private let cloud: NSUbiquitousKeyValueStore
    private var observers: [NSObjectProtocol] = []
    private var pulling = false

    init(defaults: UserDefaults = .rover, cloud: NSUbiquitousKeyValueStore = .default) {
        self.defaults = defaults
        self.cloud = cloud
    }

    func start() {
        observers.append(NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: cloud, queue: .main
        ) { [weak self] note in
            let keys = note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String] ?? []
            MainActor.assumeIsolated { self?.pull(Set(keys)) }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.push() }
        })
        cloud.synchronize()
        let fromCloud = Set(cloud.dictionaryRepresentation.keys.filter(Self.isSynced))
        if !fromCloud.isEmpty { pull(fromCloud) }
        push()
    }

    /// Takes the other device's values for `keys`.
    func pull(_ keys: Set<String>) {
        let keys = keys.filter(Self.isSynced)
        guard !keys.isEmpty else { return }
        pulling = true
        var changed: Set<String> = []
        for key in keys {
            let value = cloud.object(forKey: key)
            guard !Self.same(value, defaults.object(forKey: key)) else { continue }
            defaults.set(value, forKey: key)
            changed.insert(key)
        }
        pulling = false
        if !changed.isEmpty { onChange?(changed) }
    }

    /// Sends this device's changed settings to iCloud.
    func push() {
        guard !pulling else { return }
        let local = defaults.dictionaryRepresentation().filter { Self.isSynced($0.key) }
        let remote = cloud.dictionaryRepresentation.filter { Self.isSynced($0.key) }
        for (key, value) in local where !Self.same(value, remote[key]) { cloud.set(value, forKey: key) }
        for key in remote.keys where local[key] == nil { cloud.removeObject(forKey: key) }
    }

    nonisolated static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case (let a as NSObject, let b as NSObject): a.isEqual(b)
        default: false
        }
    }
}
