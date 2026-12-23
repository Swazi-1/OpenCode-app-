import SwiftUI

struct ChatPage: View {
    @Bindable var chat: ChatModel
    let menu: () -> Void
    @Environment(AppModel.self) private var app
    @State private var atEnd = true
    @State private var renaming = false
    @State private var deleting = false
    @State private var title = ""
    @State private var folders = false
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            bar
            LinkBanner()
            if chat.isEmpty { welcome } else { messages }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 10) {
                Questions(chat: chat)
                Composer(chat: chat, typing: $typing)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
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
        .sheet(isPresented: $folders) { FolderPicker(folder: $chat.folder).environment(app).onDisappear { Task { await app.loadExtras() } } }
    }

    private var bar: some View {
        HStack(spacing: 0) {
            RoundButton(symbol: "line.3.horizontal", label: "Chats", action: menu).accessibilityIdentifier("chats")
            Spacer(minLength: 4)
            if let info = chat.chat {
                Menu {
                    Button("Rename", systemImage: "pencil") {
                        title = info.title ?? ""
                        renaming = true
                    }
                    Button("Summarize to make room", systemImage: "arrow.down.right.and.arrow.up.left") { chat.summarize() }.disabled(chat.isRunning)
                    Button("Archive", systemImage: "archivebox") { app.archive(info) }
                    Button("Delete", systemImage: "trash", role: .destructive) { deleting = true }
                } label: {
                    HStack(spacing: 5) {
                        Text(info.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(Theme.soft)
                    }
                    .foregroundStyle(Theme.text)
                    .frame(height: 44)
                }
                .accessibilityIdentifier("title")
            }
            Spacer(minLength: 4)
            RoundButton(symbol: "square.and.pencil", label: "New chat") {
                app.newChat()
            }
            .opacity(chat.isEmpty ? 0 : 1)
            .disabled(chat.isEmpty)
        }
        .padding(.horizontal, 6)
    }

    private var welcome: some View {
        VStack(spacing: 18) {
            Spark(size: 40)
            Text(Self.greeting()).font(.system(.largeTitle, design: .serif)).foregroundStyle(Theme.text).multilineTextAlignment(.center)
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

    static func greeting(_ date: Date = .now, calendar: Calendar = .current) -> String {
        switch calendar.component(.hour, from: date) {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
    }

    private var messages: some View {
        ScrollViewReader { place in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if chat.hasEarlier { EarlierButton(chat: chat, place: place) }
                    ForEach(chat.rows) { row in
                        RowView(row: row, model: name(of: row)).equatable()
                    }
                    if chat.isLoading { ProgressView().frame(maxWidth: .infinity).padding(40) }
                    if let problem = chat.problem {
                        ContentUnavailableView { Label("Can't read this chat", systemImage: "wifi.exclamationmark") } description: { Text(problem) } actions: { Button("Try again") { chat.reload() } }
                    }
                    if chat.isBusy {
                        Spark(size: 22, working: true).padding(.vertical, 4).accessibilityHidden(false).accessibilityLabel("Working").accessibilityIdentifier("working")
                    }
                    Color.clear.frame(height: 20).id("end").onAppear { atEnd = true }.onDisappear { atEnd = false }
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: chat.rows) { if atEnd { place.scrollTo("end", anchor: .bottom) } }
            .onChange(of: chat.sent) { withAnimation { place.scrollTo("end", anchor: .bottom) } }
            .onChange(of: typing) { if typing, atEnd { place.scrollTo("end", anchor: .bottom) } }
            .overlay(alignment: .bottom) {
                if !atEnd {
                    Button { withAnimation { place.scrollTo("end", anchor: .bottom) } } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .frame(width: 38, height: 38)
                            .background(Theme.box, in: Circle())
                            .overlay { Circle().stroke(Theme.line, lineWidth: 1) }
                            .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
                    }
                    .padding(.bottom, 10)
                    .accessibilityLabel("To the newest message")
                }
            }
        }
    }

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
            let first = chat.rows.first?.id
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
