import SwiftUI

struct ChatPage: View {
    @Bindable var chat: ChatModel
    let menu: () -> Void
    @Environment(AppModel.self) private var app
    @State private var atEnd = true
    /// Stay with the newest text, until the person scrolls away from it.
    @State private var follow = true
    /// How much of the chat fits on the screen.
    @State private var space: CGFloat = 0
    @State private var renaming = false
    @State private var deleting = false
    @State private var title = ""
    @State private var folders = false
    @State private var changes = false
    @State private var usage = false
    @FocusState private var typing: Bool
    @AppStorage("name") private var name = ""
    @AppStorage("mascot-on") private var hasMascot = true

    var body: some View {
        VStack(spacing: 0) {
            bar
            LinkBanner()
            if chat.isEmpty {
                welcome
            } else {
                edge
                messages
                edge
            }
            VStack(spacing: 10) {
                Questions(chat: chat)
                HelperBar(chat: chat)
                PersistBar(chat: chat)
                Composer(chat: chat, typing: $typing, isTyping: typing)
            }
            // He stands on whatever is on top, so he never covers its buttons.
            .overlay(alignment: .topTrailing) {
                if hasMascot { Mascot().padding(.trailing, 20).offset(y: -CGFloat(MascotReel.high)) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: 820)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.page.ignoresSafeArea())
        .alert("Rename chat", isPresented: $renaming) {
            TextField("Name", text: $title)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { if let chat = chat.chat { app.rename(chat, title) } }
        }
        .confirmationDialog("Delete this chat for good?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let chat = chat.chat { app.delete(chat) } }
        } message: { Text("It also disappears from the website.") }
        .sheet(item: $chat.helperPage) { HelpersPage(chat: chat, start: $0.id).environment(app) }
        .sheet(isPresented: $changes) { ChangesPage(chat: chat).environment(app) }
        .sheet(isPresented: $usage) { UsagePage(chat: chat).environment(app) }
        .modifier(PersistWatch(chat: chat))
        .onDisappear { Speaker.shared.stop() }
        .sheet(isPresented: $folders) { FolderPicker(folder: $chat.folder).environment(app).onDisappear { Task { await app.loadExtras() } } }
    }

    private var edge: some View { Rectangle().fill(Theme.line.opacity(0.5)).frame(height: 0.5) }

    private var bar: some View {
        ZStack {
            if let info = chat.chat {
                Text(info.name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1).padding(.horizontal, 118).accessibilityIdentifier("title")
            }
            HStack(spacing: 0) {
                RoundButton(label: "Chats", action: menu) { MenuIcon() }.accessibilityIdentifier("chats")
                Spacer()
                if let info = chat.chat { actions(info) }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 56)
    }

    private func actions(_ info: Chat) -> some View {
        HStack(spacing: 0) {
            Button { app.newChat() } label: {
                Image(systemName: "square.and.pencil").font(.system(size: 17)).frame(width: 48, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("New chat")
            Menu {
                Button("Rename", systemImage: "pencil") {
                    title = info.title ?? ""
                    renaming = true
                }
                Button(app.isPinned(info) ? "Unpin" : "Pin", systemImage: app.isPinned(info) ? "pin.slash" : "pin") { app.pin(info) }
                Divider()
                Button("Choose a model", systemImage: "cpu") { chat.isPicking = true }
                Button("Changes", systemImage: "plus.forwardslash.minus") { changes = true }
                Button("Context and usage", systemImage: "chart.pie") { usage = true }
                if !chat.helpers.isEmpty { Button("Helpers", systemImage: "person.2") { chat.helperPage = HelperPlace(id: "") } }
                Button("Summarize to make room", systemImage: "arrow.down.right.and.arrow.up.left") { chat.summarize() }.disabled(chat.isRunning)
                Divider()
                Button("Archive", systemImage: "archivebox") { app.archive(info) }
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = true }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 17)).frame(width: 48, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Chat menu")
            .accessibilityIdentifier("chat-menu")
        }
        .foregroundStyle(Theme.text)
        .background(Theme.field.opacity(0.55), in: Capsule())
        .overlay { Capsule().stroke(Theme.line.opacity(0.7), lineWidth: 0.5) }
    }

    private var welcome: some View {
        VStack(spacing: 18) {
            Spark(size: 40)
            Text(Self.greeting(name: name)).font(.system(.title, design: .serif)).foregroundStyle(Theme.text.opacity(0.85)).multilineTextAlignment(.center)
            Button { folders = true } label: {
                Label(chat.folder.map(Project.name(of:)) ?? "Home folder", systemImage: "folder")
                    .font(.subheadline)
                    .foregroundStyle(Theme.soft)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .overlay { Capsule().stroke(Theme.line, lineWidth: 1) }
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Folder: " + (chat.folder.map(Project.name(of:)) ?? "Home folder"))
            .accessibilityIdentifier("folder")
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { typing = false }
    }

    static func greeting(_ date: Date = .now, name: String = "", calendar: Calendar = .current) -> String {
        let part = switch calendar.component(.hour, from: date) {
        case 5..<12: "morning"
        case 12..<18: "afternoon"
        default: "evening"
        }
        let who = name.trimmingCharacters(in: .whitespaces)
        return who.isEmpty ? "Good " + part : part.capitalizedFirst + ", " + who
    }

    /// What can move the page. Compared as one, so one change scrolls once.
    private struct Moment: Equatable { var rows: [Row]; var busy: Bool; var sent: Int; var space: CGFloat }

    /// Keeps the end of the answer above his head.
    private var mascotRoom: CGFloat { hasMascot ? 30 : 0 }

    private var messages: some View {
        let parts = chat.rows.turn(isRunning: chat.isRunning)
        return ScrollViewReader { place in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if chat.hasEarlier { EarlierButton(chat: chat, place: place) }
                    ForEach(parts.before) { line($0) }
                    // The newest question with its answer is at least as high as the page. So the question
                    // stands on top, the answer grows below it, and there is always enough to scroll.
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(parts.turn) { line($0) }
                        if chat.isBusy {
                            Spark(size: 22, working: true).padding(.vertical, 4).accessibilityHidden(false).accessibilityLabel("Working").accessibilityIdentifier("working")
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: max(0, space - 46 - mascotRoom), alignment: .topLeading)
                    Color.clear.frame(height: 14 + mascotRoom).id("end")
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .scrollDismissesKeyboard(.interactively)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { space = $0 }
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.containerSize.height > $0.contentSize.height - 60 } action: { _, now in atEnd = now }
            .onScrollPhaseChange { old, new in
                if new == .interacting { follow = false }
                if new == .idle, old != .animating { follow = atEnd }
            }
            .onChange(of: Moment(rows: chat.rows, busy: chat.isBusy, sent: chat.sent, space: space)) { old, new in
                if old.sent != new.sent {
                    follow = true
                    withAnimation(.snappy(duration: 0.3)) { place.scrollTo("end", anchor: .bottom) }
                } else if follow {
                    place.scrollTo("end", anchor: .bottom)
                }
            }
            .overlay {
                if chat.isLoading {
                    ProgressView()
                } else if let problem = chat.problem {
                    ContentUnavailableView { Label("Can't read this chat", systemImage: "wifi.exclamationmark") } description: { Text(problem) } actions: { Button("Try again") { chat.reload() } }
                }
            }
            .overlay(alignment: .bottom) {
                if !atEnd, !follow {
                    Button {
                        follow = true
                        withAnimation(.snappy) { place.scrollTo("end", anchor: .bottom) }
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .frame(width: 40, height: 40)
                            .background(Theme.box, in: Circle())
                            .overlay { Circle().stroke(Theme.line, lineWidth: 1) }
                            .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
                    }
                    .buttonStyle(Press())
                    .padding(.bottom, 12)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    .accessibilityLabel("To the newest message")
                }
            }
            .animation(.easeOut(duration: 0.15), value: atEnd || follow)
        }
    }

    private func line(_ row: Row) -> some View { RowView(row: row, model: name(of: row), canAsk: !chat.isBusy && row.id == chat.rows.last?.id).equatable() }

    private func name(of row: Row) -> String? {
        guard case let .end(_, _, model) = row, let model else { return nil }
        return app.model(model)?.name ?? model.id
    }
}

private struct EarlierButton: View {
    let chat: ChatModel
    let place: ScrollViewProxy
    @State private var busy = false

    var body: some View {
        Button {
            busy = true
            // Steps can join with earlier ones, so hold on to something that stays the same.
            let first = chat.rows.first { if case .work = $0 { false } else { true } }?.id
            Task {
                await chat.loadEarlier()
                // Stay where the person was reading.
                if let first { place.scrollTo(first, anchor: .top) }
                busy = false
            }
        } label: {
            Group { if busy { ProgressView() } else { Text("Show earlier messages") } }
                .font(.subheadline)
                .foregroundStyle(Theme.soft)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }
}

/// Says so when there is no connection. Quiet for the first moment, since connecting is quick.
private struct LinkBanner: View {
    @Environment(AppModel.self) private var app
    @State private var late = false
    @State private var editing = false

    var body: some View {
        Group {
            switch app.link {
            case .online: EmptyView()
            case .connecting: if late { line("Connecting…", symbol: "wifi") }
            case let .offline(why): line(why, symbol: "wifi.exclamationmark")
            case let .refused(why):
                Button { editing = true } label: { line(why + " Tap to sign in again.", symbol: "lock") }.buttonStyle(.plain)
            }
        }
        .task(id: app.link) {
            late = false
            try? await Task.sleep(for: .seconds(2))
            late = !Task.isCancelled
        }
        .sheet(isPresented: $editing, onDismiss: { app.start() }) { ConnectView(editing: app.server) }
    }

    private func line(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.footnote)
            .foregroundStyle(Theme.soft)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("link")
    }
}
