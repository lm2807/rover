import Foundation

/// What the New Task sheet remembers between creates, shared with `TaskInbox`.
nonisolated enum CreateDefaults {
    /// The issue type last used in this target, else "Task", else the first one.
    static func kindID(in kinds: [CreateTarget.Kind], for target: CreateTarget, defaults: UserDefaults = .standard) -> String? {
        let last = defaults.string(forKey: "create.lastKind.\(target.id)")
        return kinds.first { $0.id == last }?.id ?? kinds.first { $0.name == "Task" }?.id ?? kinds.first?.id
    }
}
