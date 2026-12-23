import SwiftUI

struct Sidebar: View {
    let close: () -> Void
    let settings: () -> Void
    @Environment(AppModel.self) private var app
    @State private var search = ""
    @State private var renaming: Chat?
    @State private var title = ""
    @State private var deleting: Chat?
    @FocusState private var searching: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("OpenCode")
                .font(.system(.title, design: .serif).weight(.medium))
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 22)
                .frame(height: 56)
            Rectangle().fill(Theme.line.opacity(0.5)).frame(height: 0.5)
            list
            Rectangle().fill(Theme.line.opacity(0.5)).frame(height: 0.5)
            foot
        }
        .background(Theme.side)
        .onChange(of: search) { app.search(search) }
        .alert("Rename chat", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { chat in
            TextField("Name", text: $title)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { app.rename(chat, title) }
        }
        .confirmationDialog("Delete this chat for good?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { chat in
            Button("Delete", role: .destructive) { app.delete(chat) }
        } message: { Text("“\($0.name)” also disappears from the website.") }
    }

    /// Settings, search and new chat, within reach of the thumb.
    private var foot: some View {
        HStack(spacing: 10) {
            RoundButton(symbol: "gearshape", label: "Settings", action: settings).accessibilityIdentifier("settings")
            HStack(spacing: 6) {
                TextField("Search", text: $search)
                    .focused($searching)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .foregroundStyle(Theme.text)
                    .accessibilityIdentifier("search")
                if !search.isEmpty || searching {
                    Button {
                        search = ""
                        searching = false
                    } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.soft).frame(width: 30, height: 44) }
                        .accessibilityLabel("Clear search")
                }
            }
            .padding(.leading, 18)
            .padding(.trailing, 8)
            .frame(height: 44)
            .background(Theme.field.opacity(0.55), in: Capsule())
            .overlay { Capsule().stroke(Theme.line.opacity(0.7), lineWidth: 0.5) }
            Button {
                app.newChat()
                close()
            } label: {
                Image(systemName: "square.and.pencil").font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.page).frame(width: 46, height: 46).background(Theme.text, in: Circle())
            }
            .buttonStyle(Press())
            .accessibilityLabel("New chat")
            .accessibilityIdentifier("new-chat")
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if app.found == nil, !app.pinned.isEmpty {
                    heading("Pinned")
                    ForEach(app.pinned) { row($0) }
                }
                ForEach(Self.groups(app.found ?? app.chats.filter { !app.isPinned($0) }), id: \.name) { group in
                    heading(group.name)
                    ForEach(group.chats) { row($0) }
                }
                if app.found == nil, app.hasMore {
                    ProgressView().frame(maxWidth: .infinity).padding(20).task(id: app.chats.count) { await app.loadMore() }
                }
                if let found = app.found, found.isEmpty { Text("No chats found").font(.subheadline).foregroundStyle(Theme.soft).padding(18) }
            }
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.immediately)
        .refreshable { app.start() }
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.medium)).foregroundStyle(Theme.soft).padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 6)
    }

    private func row(_ chat: Chat) -> some View {
        let isOpen = app.current.chat?.id == chat.id
        return Button {
            app.open(chat)
            close()
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(chat.name).font(.body).foregroundStyle(Theme.text).lineLimit(1)
                    if !chat.directory.isEmpty, chat.directory != app.home {
                        Text(Project.name(of: chat.directory)).font(.caption).foregroundStyle(Theme.soft).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if app.running.contains(chat.id) {
                    Spark(size: 15, working: true)
                } else if chat.isUnread, !isOpen {
                    Circle().fill(Theme.accent).frame(width: 8, height: 8).accessibilityLabel("New answer")
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 46)
            .background(isOpen ? Theme.bubble : .clear, in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .padding(.horizontal, 10)
        .accessibilityIdentifier("chat")
        .contextMenu {
            Button(app.isPinned(chat) ? "Unpin" : "Pin", systemImage: app.isPinned(chat) ? "pin.slash" : "pin") { app.pin(chat) }
            Button("Rename", systemImage: "pencil") {
                title = chat.title ?? ""
                renaming = chat
            }
            Button("Archive", systemImage: "archivebox") { app.archive(chat) }
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = chat }
        }
    }

    /// Today, yesterday, and so on.
    static func groups(_ chats: [Chat], now: Date = .now, calendar: Calendar = .current) -> [(name: String, chats: [Chat])] {
        let today = calendar.startOfDay(for: now)
        var groups: [(name: String, chats: [Chat])] = []
        for chat in chats {
            let day = calendar.startOfDay(for: Date(timeIntervalSince1970: chat.updated / 1000))
            let age = calendar.dateComponents([.day], from: day, to: today).day ?? 0
            let name = age <= 0 ? "Today" : age == 1 ? "Yesterday" : age < 7 ? "Last 7 days" : age < 30 ? "Last 30 days" : "Older"
            if let place = groups.firstIndex(where: { $0.name == name }) { groups[place].chats.append(chat) } else { groups.append((name, [chat])) }
        }
        return groups
    }
}
