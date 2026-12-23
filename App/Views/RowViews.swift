import SwiftUI
import UIKit

struct RowView: View, Equatable {
    let row: Row
    /// The model's name for the line under an answer.
    let model: String?
    /// The last answer can be asked for again.
    var canAsk = false

    var body: some View {
        switch row {
        case let .user(_, text, files, waiting): UserBubble(text: text, files: files, waiting: waiting)
        case let .text(_, text, _): MarkdownView(text: text).equatable().foregroundStyle(Theme.text)
        case let .work(_, steps, busy): WorkView(steps: steps, busy: busy)
        case let .note(_, text, symbol):
            Label(text, systemImage: symbol).font(.footnote).foregroundStyle(Theme.soft).frame(maxWidth: .infinity, alignment: .center).multilineTextAlignment(.center)
        case let .failure(_, problem): FailureCard(problem: problem)
        case let .end(id, answer, _):
            HStack(spacing: 2) {
                CopyButton(text: answer)
                ShareLink(item: answer) {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 15)).foregroundStyle(Theme.soft).frame(width: 38, height: 34).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Share")
                ListenButton(id: id, text: answer)
                if canAsk { AgainButton() }
                if let model { Text(model).font(.caption).foregroundStyle(Theme.soft).padding(.leading, 6) }
                Spacer()
            }
            .padding(.leading, -10)
            .padding(.top, -8)
        }
    }
}

private struct ListenButton: View {
    let id: String
    let text: String

    var body: some View {
        let isReading = Speaker.shared.reading == id
        Button { Speaker.shared.toggle(id, text) } label: {
            Image(systemName: isReading ? "stop.circle" : "play").font(.system(size: 15)).foregroundStyle(isReading ? Theme.accent : Theme.soft)
                .contentTransition(.symbolEffect(.replace)).frame(width: 38, height: 34).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isReading ? "Stop reading" : "Read out loud")
    }
}

private struct AgainButton: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        Button { app.current.again() } label: {
            Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 15)).foregroundStyle(Theme.soft).frame(width: 38, height: 34).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Ask again")
    }
}

private struct FailureCard: View {
    let problem: Problem
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(problem.text, systemImage: problem.needsModel ? "hourglass" : "exclamationmark.triangle")
                .font(.subheadline)
                .foregroundStyle(problem.needsModel ? Theme.text : Theme.bad)
                .textSelection(.enabled)
            if problem.needsModel {
                Button { app.current.isPicking = true } label: {
                    Text("Choose another model").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.page).padding(.horizontal, 16).frame(height: 38).background(Theme.text, in: Capsule())
                }
                .buttonStyle(Press())
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(problem.needsModel ? Theme.box : Theme.bad.opacity(0.12), in: RoundedRectangle(cornerRadius: 18))
    }
}

private struct UserBubble: View {
    let text: String
    let files: [Attachment]
    let waiting: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if !files.isEmpty { AttachmentStrip(files: files) }
            if !text.isEmpty {
                Text(text)
                    .font(.body)
                    .foregroundStyle(Theme.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(Theme.bubble, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
        }
        .opacity(waiting ? 0.6 : 1)
        .padding(.leading, 48)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("You: \(text)")
    }
}

struct AttachmentStrip: View {
    let files: [Attachment]
    var body: some View {
        ForEach(Array(files.enumerated()), id: \.offset) { file in
            if file.element.isPicture {
                RemotePicture(file: file.element)
            } else {
                Label(file.element.name ?? "File", systemImage: "doc.text")
                    .font(.footnote)
                    .foregroundStyle(Theme.soft)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Theme.bubble, in: Capsule())
            }
        }
    }
}

/// A picture from a chat. Tap to see it large.
struct RemotePicture: View {
    let file: Attachment
    @Environment(AppModel.self) private var app
    @State private var image: UIImage?
    @State private var failed = false
    @State private var large = false
    private static let kept = NSCache<NSString, UIImage>()

    var body: some View {
        Group {
            if let image {
                Button { large = true } label: {
                    Image(uiImage: image).resizable().scaledToFill().frame(width: 180, height: 180 * min(max(image.size.height / max(image.size.width, 1), 0.5), 1.5)).clipShape(RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
            } else {
                RoundedRectangle(cornerRadius: 16).fill(Theme.bubble).frame(width: 180, height: 130)
                    .overlay { if failed { Image(systemName: "photo").foregroundStyle(Theme.soft) } else { ProgressView() } }
            }
        }
        .accessibilityLabel(file.name ?? "Picture")
        .task(id: file.id) {
            if let kept = Self.kept.object(forKey: file.id as NSString) {
                image = kept
                return
            }
            guard let data = try? await app.api?.picture(file.uri), let found = await Task.detached(operation: { UIImage(data: data)?.preparingForDisplay() }).value else {
                failed = !Task.isCancelled
                return
            }
            Self.kept.setObject(found, forKey: file.id as NSString)
            image = found
        }
        .fullScreenCover(isPresented: $large) { if let image { LargePicture(image: image) } }
    }
}

private struct LargePicture: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .scaleEffect(max(zoom * pinch, 1))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .gesture(MagnifyGesture().updating($pinch) { value, state, _ in state = value.magnification }.onEnded { zoom = min(max(zoom * $0.magnification, 1), 5) })
                .onTapGesture(count: 2) { withAnimation { zoom = zoom > 1 ? 1 : 2.5 } }
            HStack {
                ShareLink(item: Image(uiImage: image), preview: SharePreview("Picture", image: Image(uiImage: image))) { Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44) }
                Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }.accessibilityLabel("Close")
            }
            .foregroundStyle(.white)
            .padding(8)
        }
    }
}

/// The steps between two texts: one quiet line that opens.
struct WorkView: View {
    let steps: [Row.Step]
    let busy: Bool
    @State private var open = false
    @State private var detail: ToolCall?
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.snappy(duration: 0.2)) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    Text(busy ? now : summary).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).rotationEffect(.degrees(open ? 90 : 0))
                    Spacer(minLength: 0)
                }
                .font(.subheadline)
                .foregroundStyle(Theme.soft)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(open ? "Hides the steps" : "Shows the steps")
            if open {
                VStack(alignment: .leading, spacing: 0) { ForEach(steps) { line($0) } }
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 1) }
                    .padding(.leading, 4)
            }
            let pictures = steps.flatMap(\.pictures)
            if !pictures.isEmpty { AttachmentStrip(files: pictures).padding(.top, 8) }
        }
        .sheet(item: $detail) { StepDetail(call: $0) }
    }

    @ViewBuilder
    private func line(_ step: Row.Step) -> some View {
        switch step {
        case let .thinking(_, text, done):
            if text.isEmpty {
                Label(done ? "Thought" : "Thinking…", systemImage: "brain").font(.footnote).foregroundStyle(Theme.soft).padding(.vertical, 6)
            } else {
                Text(Block.inline(text)).font(.footnote).foregroundStyle(Theme.soft).textSelection(.enabled).padding(.vertical, 6)
            }
        case let .tool(call):
            Button { if let helper = call.helper { app.current.helperPage = HelperPlace(id: helper) } else { detail = call } } label: {
                HStack(spacing: 9) {
                    Group {
                        switch call.status {
                        case .writing, .running: if busy { ProgressView().controlSize(.mini) } else { Image(systemName: "minus") }
                        case .failed: Image(systemName: "xmark").foregroundStyle(Theme.bad)
                        case .done: Image(systemName: call.symbol)
                        }
                    }
                    .frame(width: 18)
                    Text(call.title).lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.text.opacity(0.85))
                    Spacer(minLength: 6)
                    ChangeCount(changes: call.changes)
                }
                .font(.footnote)
                .foregroundStyle(Theme.soft)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var now: String {
        switch steps.last {
        case let .tool(call)?: call.title
        default: "Thinking…"
        }
    }

    private var summary: String { Self.summary(steps) }

    /// "Ran 3 commands, edited 2 files"
    static func summary(_ steps: [Row.Step]) -> String {
        var commands = 0, looks = 0, others = 0, helpers = 0, failed = 0
        var files: Set<String> = []
        for step in steps {
            guard case let .tool(call) = step else { continue }
            if call.status == .failed { failed += 1 }
            switch call.name {
            case "shell", "bash": commands += 1
            case "edit", "write", "patch", "apply_patch": files.insert(call.input["path"].text ?? call.input["filePath"].text ?? call.id)
            case "read", "grep", "glob", "webfetch", "websearch": looks += 1
            case "subagent", "task": helpers += 1
            default: others += 1
            }
        }
        func count(_ number: Int, _ one: String, _ many: String) -> String? { number == 0 ? nil : number == 1 ? one : "\(number) \(many)" }
        let parts = [
            count(commands, "ran a command", "commands"), count(files.count, "edited a file", "files edited"),
            count(looks, "looked something up", "lookups"), count(helpers, "used a helper", "helpers"), count(others, "used a tool", "tools used"),
            count(failed, "1 failed", "failed"),
        ].compactMap { $0 }
        return parts.isEmpty ? "Thought about it" : parts.joined(separator: ", ").capitalizedFirst
    }
}

struct ChangeCount: View {
    let changes: [FileChange]
    var body: some View {
        if !changes.isEmpty {
            HStack(spacing: 5) {
                Text("+\(changes.reduce(0) { $0 + $1.added })").foregroundStyle(Theme.good)
                Text("−\(changes.reduce(0) { $0 + $1.removed })").foregroundStyle(Theme.bad)
            }
            .font(.caption.monospacedDigit())
        }
    }
}

/// Everything about one step: what was asked, what came back, what changed.
struct StepDetail: View {
    let call: ToolCall
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let error = call.error { Text(error).font(.subheadline).foregroundStyle(Theme.bad).textSelection(.enabled) }
                    if call.changes.isEmpty, let request = call.request { section("Asked", request, language: ["shell", "bash"].contains(call.name) ? "bash" : "") }
                    ForEach(call.changes) { change in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack { Text(change.file).font(.footnote).foregroundStyle(Theme.soft).textSelection(.enabled); Spacer(); ChangeCount(changes: [change]) }
                            CodeBox(language: "diff", code: Self.short(change.patch))
                        }
                    }
                    if !call.output.isEmpty { section("Answer", call.output, language: "") }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.page)
            .navigationTitle(call.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func section(_ title: String, _ text: String, language: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(Theme.soft)
            CodeBox(language: language, code: Self.short(text))
        }
    }

    /// Very long outputs would make the page slow.
    static func short(_ text: String) -> String { text.count > 30_000 ? String(text.prefix(30_000)) + "\n… (cut here)" : text }
}
