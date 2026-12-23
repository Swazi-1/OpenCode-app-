import SwiftUI

/// A /persist run on top of the message box: what it does, time left, pause and stop.
struct PersistBar: View {
    let chat: ChatModel
    @State private var isOpen = false
    @State private var stopping = false

    var body: some View {
        Group {
            if let run = chat.run, run.isLive || run.isPaused {
                VStack(spacing: 0) {
                    HStack(spacing: 4) {
                        Button { isOpen = true } label: {
                            HStack(spacing: 9) {
                                Spark(size: 15, working: run.status == "active" && chat.isRunning)
                                Text(run.doing).font(.subheadline).foregroundStyle(Theme.text).lineLimit(1)
                                Spacer(minLength: 6)
                                time(run)
                            }
                            .frame(height: 46)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Shows the checklist")
                        button(run.isPaused ? "play.fill" : "pause.fill", run.isPaused ? "Resume" : "Pause") { chat.persist(run.isPaused ? "resume" : "pause") }
                        button("stop.fill", "Stop") { stopping = true }
                    }
                    .padding(.leading, 16)
                    .padding(.trailing, 6)
                    if run.total > 0 { progress(run).frame(height: 2) }
                }
                .background(Theme.box)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .confirmationDialog("Stop this run?", isPresented: $stopping, titleVisibility: .visible) {
                    Button("Stop", role: .destructive) { chat.persist("stop") }
                } message: { Text("What is done so far stays.") }
                .sheet(isPresented: $isOpen) { Checklist(chat: chat) }
            }
        }
    }

    private func time(_ run: PersistRun) -> some View {
        TimelineView(.periodic(from: .now, by: 20)) { clock in
            Text((run.total > 0 ? "\(run.done)/\(run.total) · " : "") + run.left(at: clock.date)).font(.footnote.monospacedDigit()).foregroundStyle(Theme.soft).fixedSize()
        }
    }

    private func progress(_ run: PersistRun) -> some View {
        GeometryReader { space in
            ZStack(alignment: .leading) {
                Theme.line
                Theme.accent.frame(width: space.size.width * CGFloat(run.done) / CGFloat(max(run.total, 1)))
            }
        }
    }

    private func button(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(Theme.soft).frame(width: 40, height: 46).contentShape(Rectangle()) }
            .buttonStyle(Press())
            .accessibilityLabel(label + " persist")
    }
}

private struct Checklist: View {
    let chat: ChatModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let run = chat.run {
                    Section {
                        LabeledContent("Now", value: run.doing)
                        LabeledContent("Time left", value: run.left())
                        LabeledContent("Round", value: "\(run.round)")
                        Button("Give it one more hour", systemImage: "plus") { chat.persist("extend 1h") }
                    }
                    .listRowBackground(Theme.box)
                    Section(run.total > 0 ? "\(run.done) of \(run.total) done" : "Checklist") {
                        if run.items.isEmpty { Text("The checklist appears once the plan is made.").foregroundStyle(Theme.soft) }
                        ForEach(Array(run.items.enumerated()), id: \.offset) { row in
                            Label {
                                Text(row.element.text).foregroundStyle(row.element.mark == .done ? Theme.soft : Theme.text)
                            } icon: {
                                switch row.element.mark {
                                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                                case .stuck: Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.number)
                                case .open: Image(systemName: "circle").foregroundStyle(Theme.soft)
                                }
                            }
                            .font(.subheadline)
                        }
                    }
                    .listRowBackground(Theme.box)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.page)
            .navigationTitle("Persist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(Theme.accent)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// Asks for the run on every change in the chat, and every few seconds while one is going.
struct PersistWatch: ViewModifier {
    let chat: ChatModel
    @Environment(AppModel.self) private var app

    private struct Watch: Equatable { var chat: String?; var home: String?; var running, online: Bool }

    func body(content: Content) -> some View {
        content.task(id: Watch(chat: chat.chat?.id, home: app.home, running: chat.isRunning, online: app.link == .online)) {
            while !Task.isCancelled {
                if app.link == .online { await chat.loadRun() }
                try? await Task.sleep(for: .seconds(chat.run?.isLive == true ? 5 : 30))
            }
        }
    }
}
