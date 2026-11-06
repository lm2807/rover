import SwiftUI

/// A Jira issue's comments in its details, with a box to add one. Service desk
/// requests get Jira's two kinds: a reply the customer sees, or an internal note.
struct CommentsView: View {
    @Environment(TaskStore.self) private var store
    @Environment(UIState.self) private var ui
    let task: DisplayTask
    var compact: Bool

    @State private var loading = false
    @State private var posting = false
    @State private var postError: String?
    @State private var showsAll = false

    var body: some View {
        let thread = store.comments[task.id]
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(thread.map { "Comments (\($0.comments.count))" } ?? "Comments")
                    .scaledFont(.caption, weight: .semibold)
                    .foregroundStyle(.secondary)
                if loading { ProgressView().controlSize(.mini) }
            }
            if let error = store.commentErrors[task.id], thread == nil {
                Label("Couldn't load comments. \(error)", systemImage: "exclamationmark.triangle")
                    .scaledFont(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let thread {
                let shown = showsAll || thread.comments.count <= 3 ? thread.comments : Array(thread.comments.suffix(3))
                if thread.comments.count > shown.count {
                    Button("Show \(thread.comments.count - shown.count) earlier") { showsAll = true }
                        .buttonStyle(.plain).underline()
                        .scaledFont(.caption).foregroundStyle(.secondary)
                }
                if thread.comments.isEmpty {
                    Text("No comments yet.").scaledFont(.caption).foregroundStyle(.secondary)
                }
                ForEach(shown) { CommentRow(comment: $0, compact: compact) }
                composer(thread)
            }
        }
        .task(id: task.id) {
            loading = true
            await store.loadComments(task.id)
            loading = false
        }
    }

    @ViewBuilder
    private func composer(_ thread: CommentThread) -> some View {
        @Bindable var ui = ui
        let draft = Binding(get: { ui.commentDrafts[task.id] ?? "" }, set: { ui.commentDrafts[task.id] = $0 })
        let empty = draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // A fixed height while typing: a row that changes height gets rebuilt, which would lose the cursor.
        TextField(thread.hasCustomers ? "Reply or add an internal note…" : "Add a comment…", text: draft, axis: .vertical)
            .lineLimit(3, reservesSpace: true)
            .textFieldStyle(.roundedBorder)
            .scaledFont(compact ? .callout : .body)
        FlowLayout(spacing: 6, lineSpacing: 6) {
            if thread.hasCustomers {
                Button("Add Internal Note", systemImage: "lock") { post(internal: true) }
                    .help("Only your team sees internal notes.")
                Button("Reply to Customer", systemImage: "arrowshape.turn.up.left") { post(internal: false) }
                    .help("The customer sees this reply, and Jira may email it to them.")
            } else {
                Button("Comment", systemImage: "text.bubble") { post(internal: false) }
            }
            if posting { ProgressView().controlSize(.small) }
        }
        .buttonStyle(.scaled)
        .scaledFont(compact ? .callout : .body)
        .disabled(posting || empty)
        if thread.hasCustomers {
            Text("Replies go to the customer. Internal notes stay with your team.")
                .scaledFont(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let postError {
            Label(postError, systemImage: "xmark.octagon")
                .scaledFont(.caption).foregroundStyle(Theme.overdue)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func post(internal isInternal: Bool) {
        let text = (ui.commentDrafts[task.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !posting else { return }
        posting = true
        postError = nil
        Task {
            defer { posting = false }
            do {
                try await store.addComment(text, internal: isInternal, to: task.id)
                ui.commentDrafts[task.id] = nil
                showsAll = false
            } catch {
                postError = "\(task.id.source.name) didn't save it, so your text is still here. \(error.localizedDescription)"
            }
        }
    }
}

private struct CommentRow: View {
    let comment: TaskComment
    var compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(comment.author).scaledFont(.caption, weight: .semibold)
                if let created = comment.created {
                    Text(created.formatted(.relative(presentation: .named)))
                        .scaledFont(.caption).foregroundStyle(.secondary)
                }
                if comment.isInternal {
                    Label("Internal", systemImage: "lock.fill")
                        .scaledFont(.caption2, weight: .semibold)
                        .foregroundStyle(.secondary)
                }
            }
            Text(comment.markdown.isEmpty ? AttributedString("(no text)") : NotesView.attributed(comment.markdown))
                .scaledFont(compact ? .callout : .body)
                .tint(.primary)
                .lineLimit(compact ? 8 : nil)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(comment.isInternal ? 0.1 : 0.05), in: .rect(cornerRadius: 6))
        .overlay {
            if comment.isInternal {
                RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .accessibilityElement(children: .combine)
    }
}
