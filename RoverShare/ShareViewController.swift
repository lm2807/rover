import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// "Rover" in the share sheet: turns shared text or a link into a task (see ShareForm).
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        Task { @MainActor in
            let shared = await Shared.read(extensionContext?.inputItems as? [NSExtensionItem] ?? [])
            let form = ShareForm(shared: shared) { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil)
            } cancel: { [weak self] in
                self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
            }
            let host = UIHostingController(rootView: form.tint(Theme.signal))
            addChild(host)
            host.view.frame = view.bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(host.view)
            host.didMove(toParent: self)
        }
    }
}

/// What another app shared: some text, a link, or both.
struct Shared: Sendable {
    var text: String?
    var link: URL?

    /// A title from the text's first line, or the page's title.
    var suggestedTitle: String {
        let line = text?.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        if !line.isEmpty, URL(string: line)?.scheme == nil { return String(line.prefix(250)) }
        return ""
    }

    /// The rest of the text, kept as the task's notes.
    var notes: String? {
        guard let text else { return nil }
        let lines = text.split(whereSeparator: \.isNewline).dropFirst().joined(separator: "\n")
        return lines.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    }

    @MainActor
    static func read(_ items: [NSExtensionItem]) async -> Shared {
        var shared = Shared()
        for item in items {
            if shared.text == nil {
                shared.text = (item.attributedContentText?.string ?? item.attributedTitle?.string)?.nonEmpty
            }
            for provider in item.attachments ?? [] {
                if shared.link == nil, provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL {
                    shared.link = url
                } else if shared.text == nil, provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                          let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                    shared.text = text.nonEmpty
                }
            }
        }
        // Shared text that's only a link is the link.
        if shared.link == nil, let text = shared.text?.trimmingCharacters(in: .whitespacesAndNewlines),
           let url = URL(string: text), url.scheme?.hasPrefix("http") == true {
            shared.link = url
            shared.text = nil
        }
        if let link = shared.link, shared.text == link.absoluteString { shared.text = nil }
        return shared
    }
}
