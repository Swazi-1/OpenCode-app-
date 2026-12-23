import SwiftUI

/// "2 helpers working", on top of the message box.
struct HelperBar: View {
    let chat: ChatModel

    var body: some View {
        let working = chat.workingHelpers
        if !working.isEmpty {
            Button { chat.helperPage = HelperPlace(id: working.count == 1 ? working[0].id : "") } label: {
                HStack(spacing: 9) {
                    Spark(size: 15, working: true)
                    Text(working.count == 1 ? "Helper: " + working[0].name : "\(working.count) helpers working").font(.subheadline).foregroundStyle(Theme.text).lineLimit(1)
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.soft)
                }
                .padding(.horizontal, 16)
                .frame(height: 46)
                .background(Theme.box, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(Press())
        }
    }
}

struct HelpersPage: View {
    let chat: ChatModel
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var path: [String]

    init(chat: ChatModel, start: String) {
        self.chat = chat
        _path = State(initialValue: start.isEmpty ? [] : [start])
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if chat.helpers.isEmpty { Text("This chat has no helpers.").foregroundStyle(Theme.soft).listRowBackground(Color.clear) }
                ForEach(chat.helpers) { helper in
                    NavigationLink(value: helper.id) {
                        HStack(spacing: 12) {
                            if app.running.contains(helper.id) { Spark(size: 16, working: true) } else { Image(systemName: "checkmark").font(.footnote).foregroundStyle(Theme.soft).frame(width: 16) }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(helper.name).foregroundStyle(Theme.text).lineLimit(2)
                                if let agent = helper.agent { Text(agent.capitalizedFirst).font(.caption).foregroundStyle(Theme.soft) }
                            }
                        }
                    }
                }
                .listRowBackground(Theme.box)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.page)
            .navigationTitle("Helpers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .navigationDestination(for: String.self) { HelperView(id: $0, done: { dismiss() }) }
        }
        .tint(Theme.accent)
        .onAppear { chat.loadHelpers() }
    }
}

/// One helper's work, live. It can be watched and stopped.
private struct HelperView: View {
    let id: String
    let done: () -> Void
    @Environment(AppModel.self) private var app
    @State private var helper: ChatModel?
    @State private var problem: String?

    var body: some View {
        Group {
            if let helper {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(helper.rows) { RowView(row: $0, model: nil, canAsk: false).equatable() }
                        if helper.isBusy { Spark(size: 22, working: true) }
                    }
                    .padding(18)
                    .frame(maxWidth: 820)
                    .frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
                .overlay { if helper.isLoading { ProgressView() } else if let problem = helper.problem { Text(problem).foregroundStyle(Theme.soft).padding() } }
                .safeAreaInset(edge: .bottom) { Questions(chat: helper).padding(.horizontal, 12).padding(.bottom, 8) }
                .navigationTitle(helper.chat?.name ?? "Helper")
                .toolbar {
                    ToolbarItemGroup(placement: .confirmationAction) {
                        if helper.isRunning { Button("Stop", systemImage: "stop.fill") { helper.stop() }.tint(Theme.bad) }
                        Button("Done", action: done)
                    }
                }
            } else if let problem {
                ContentUnavailableView("Can't open this helper", systemImage: "wifi.exclamationmark", description: Text(problem))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.page)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                guard let api = app.api else { throw APIError.offline }
                guard let chat = try await api.chat(id) else { throw APIError.server(status: 404, message: "It is gone.") }
                let model = ChatModel(app: app, chat: chat)
                helper = model
                app.watch(model)
            } catch is CancellationError {
            } catch {
                problem = error.localizedDescription
            }
        }
        .onDisappear { app.watch(nil) }
    }
}
