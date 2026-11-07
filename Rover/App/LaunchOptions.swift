import Foundation

/// Launch arguments for trying Rover without real accounts and for reaching
/// screens directly when taking screenshots (scripts/dev.sh passes them through).
///
///   -sampleData            made-up tasks in all three sources; nothing is saved
///   -sampleStates          also seeds unsaved, failed and conflicting changes
///   -view today            start in a view (all, today, upcoming, completed)
///   -select "dentist"      select the first task whose title contains this
///   -assigneeSearch sa     with -sheet edit, type this into the assignee search
///   -demoToggle "offboard" open and close that task on a timer
///   -sheet edit|create|due open the edit sheet (on the selection), New Task, or the due date menu
///   -noSources             sample mode with nothing connected (onboarding)
///   -wide                  open in the horizontal layout
///   -settings              open Settings at launch
///   -settingsTab reminders open Settings on this tab (jira, slack, reminders, general)
///   -apiPort 51736         serve the Tinycast endpoint on this port (also in sample mode)
enum LaunchOptions {
    private static let arguments = ProcessInfo.processInfo.arguments

    static var isTesting: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil }
    static var sampleData: Bool { arguments.contains("-sampleData") || isTesting }
    static var sampleStates: Bool { arguments.contains("-sampleStates") }
    static var noSources: Bool { arguments.contains("-noSources") }
    static var wide: Bool { arguments.contains("-wide") }
    static var settings: Bool { arguments.contains("-settings") }
    static var settingsTab: String? { value("-settingsTab") }
    static var view: TaskView? { value("-view").flatMap(TaskView.init(rawValue:)) }
    static var select: String? { value("-select") }
    static var sheet: String? { value("-sheet") }
    /// Opens and closes this task every second and a half (recording the expand animation).
    static var demoToggle: String? { value("-demoToggle") }
    /// Pre-fills the edit sheet's assignee search (screenshots).
    static var assigneeSearch: String? { value("-assigneeSearch") }

    /// The Tinycast endpoint's port, so a sample-data build can be tried beside the real Rover.
    static var apiPort: UInt16? { value("-apiPort").flatMap(UInt16.init) }

    private static func value(_ flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
}
