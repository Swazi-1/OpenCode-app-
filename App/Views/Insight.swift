import SwiftUI

/// All files that changed, by the last answer or in the whole chat.
struct ChangesPage: View {
    let chat: ChatModel
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var all = true
    @State private var changes: [FileChange]?
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    Picker("Which changes", selection: $all) {
                        Text("Whole chat").tag(true)
                        Text("Last answer").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .padding(.bottom, 6)
                    if let changes {
                        if changes.isEmpty {
                            ContentUnavailableView("No changes", systemImage: "doc", description: Text("No files were changed here."))
                        } else {
                            HStack {
                                Text(changes.count == 1 ? "1 file" : "\(changes.count) files").font(.subheadline).foregroundStyle(Theme.soft)
                                Spacer()
                                ChangeCount(changes: changes)
                            }
                            ForEach(changes) { FileRow(change: $0) }
                        }
                    } else if let problem {
                        Text(problem).font(.subheadline).foregroundStyle(Theme.soft).frame(maxWidth: .infinity).padding(40)
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(40)
                    }
                }
                .padding(16)
            }
            .background(Theme.page)
            .navigationTitle("Changes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task(id: all) { await load() }
        }
        .tint(Theme.accent)
    }

    private func load() async {
        changes = nil
        problem = nil
        do {
            guard let api = app.api, let id = chat.chat?.id else { throw APIError.offline }
            changes = try await api.changes(id, all: all)
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }
}

private struct FileRow: View {
    let change: FileChange
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.snappy(duration: 0.2)) { isOpen.toggle() } } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.soft).rotationEffect(.degrees(isOpen ? 90 : 0))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Project.name(of: change.file)).font(.subheadline.weight(.medium)).foregroundStyle(Theme.text).lineLimit(1)
                        Text(change.file).font(.caption).foregroundStyle(Theme.soft).lineLimit(1).truncationMode(.head)
                    }
                    Spacer(minLength: 6)
                    ChangeCount(changes: [change])
                }
                .padding(12)
                .background(Theme.box, in: RoundedRectangle(cornerRadius: 14))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isOpen { CodeBox(language: "diff", code: change.patch.isEmpty ? "(nothing to show)" : StepDetail.short(change.patch)) }
        }
    }
}

/// How full the chat is, what it used, and what is left of the plan.
struct UsagePage: View {
    let chat: ChatModel
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var context: ContextUse?
    @State private var limits: PlanLimits?
    @State private var isLoaded = false

    var body: some View {
        NavigationStack {
            List {
                if let context, context.limit > 0 {
                    Section("This chat") {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(context.part.formatted(.percent.precision(.fractionLength(0)))).font(.system(.largeTitle, design: .serif)).foregroundStyle(Theme.text)
                                Text("full").foregroundStyle(Theme.soft)
                                Spacer()
                                Text("\(context.used.short) of \(context.limit.short)").font(.footnote.monospacedDigit()).foregroundStyle(Theme.soft)
                            }
                            Meter(part: context.part)
                        }
                        .padding(.vertical, 4)
                        ForEach(context.shares.prefix(8)) { share in
                            LabeledContent(share.name) { Text(share.tokens.short).monospacedDigit() }.font(.subheadline)
                        }
                        Button("Summarize to make room", systemImage: "arrow.down.right.and.arrow.up.left") {
                            chat.summarize()
                            dismiss()
                        }
                        .disabled(chat.isRunning)
                    }
                    .listRowBackground(Theme.box)
                }
                if let info = chat.chat, let tokens = info.tokens, tokens > 0 {
                    Section("Used so far") {
                        LabeledContent("Tokens") { Text(tokens.short).monospacedDigit() }
                        if let cost = info.cost, cost > 0 { LabeledContent("Cost") { Text(cost.formatted(.currency(code: "USD").precision(.fractionLength(2...4)))).monospacedDigit() } }
                    }
                    .listRowBackground(Theme.box)
                }
                if let limits {
                    Section("OpenCode Go plan") {
                        ForEach(limits.meters) { meter in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(meter.name).foregroundStyle(Theme.text)
                                    Spacer()
                                    Text("\(Int(meter.percent.rounded()))% used").font(.footnote.monospacedDigit()).foregroundStyle(meter.isLimited ? Theme.bad : Theme.soft)
                                }
                                Meter(part: meter.percent / 100)
                                if let resets = meter.resets, resets > .now { Text("Resets \(resets.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(Theme.soft) }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .listRowBackground(Theme.box)
                }
                if !isLoaded { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
                if isLoaded, context == nil, limits == nil { Text("There is nothing to show for this chat yet.").foregroundStyle(Theme.soft).listRowBackground(Color.clear) }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.page)
            .navigationTitle("Context and usage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task {
                guard let api = app.api, let info = chat.chat else { return isLoaded = true }
                async let first = try? api.context(info.id)
                async let second = try? api.limits(info.directory)
                context = await first ?? nil
                limits = await second ?? nil
                isLoaded = true
            }
        }
        .tint(Theme.accent)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct Meter: View {
    let part: Double
    var body: some View {
        GeometryReader { space in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line)
                Capsule().fill(part > 0.85 ? Theme.bad : Theme.accent).frame(width: max(6, space.size.width * min(1, max(0, part))))
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}
