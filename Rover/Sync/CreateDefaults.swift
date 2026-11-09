import Foundation

/// What the New Task sheet remembers between creates, and where quick adds go.
nonisolated enum CreateDefaults {
    /// The issue type last used in this target, else "Task", else the first one.
    static func kindID(in kinds: [CreateTarget.Kind], for target: CreateTarget, defaults: UserDefaults = .rover) -> String? {
        let last = defaults.string(forKey: "create.lastKind.\(target.id)")
        return kinds.first { $0.id == last }?.id ?? kinds.first { $0.name == "Task" }?.id ?? kinds.first?.id
    }

    /// Where Siri, the share sheet and Tinycast add tasks unless told otherwise (Settings › Quick Add).
    static func quickSource(defaults: UserDefaults = .rover) -> SourceKind {
        defaults.string(forKey: "quickAdd.source").flatMap(SourceKind.init(rawValue:)) ?? .jira
    }

    /// The Quick Add project or list for `source`: the one chosen in Settings, else Jira's IT
    /// project (the first default the user asked for), else the last one used, else the first.
    static func quickTarget(in targets: [CreateTarget], source: SourceKind, defaults: UserDefaults = .rover) -> CreateTarget? {
        if let chosen = defaults.string(forKey: "quickAdd.target.\(source.rawValue)"),
           let target = targets.first(where: { $0.id == chosen }) { return target }
        if source == .jira, let it = targets.first(where: { $0.name.hasSuffix("(IT)") }) { return it }
        let last = defaults.string(forKey: "create.lastTarget.\(source.rawValue)")
        return targets.first { $0.id == last } ?? targets.first
    }
}
