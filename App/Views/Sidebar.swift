import SwiftUI

struct Sidebar: View {
    let close: () -> Void
    let settings: () -> Void
    @Environment(AppModel.self) private var app
    @State private var search = ""
    @State private var renaming: Chat?
    @State private var title = ""
    @State private var deleting: Chat?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Spark(size: 22)
                Text("OpenCode").font(.system(.title2, design: .serif).weight(.medium)).foregroundStyle(Theme.text)
                Spacer()
                RoundButton(symbol: "gearshape", label: "Settings", action: settings).accessibilityIdentifier("settings")
            }
            .padding(.leading, 18)
            .padding(.trailing, 8)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.soft)
                TextField("Search chats", text: $search)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .accessibilityIdentifier("search")
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.soft) }.accessibilityLabel("Clear search")
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Theme.bubble.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            Button {
                app.newChat()
                close()
            } label: {
                Label("New chat", systemImage: "plus.circle.fill")
                    .font(.body.weight(.medium))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("new-chat")

            list
        }
        .padding(.top, 4)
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

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(Self.groups(app.found ?? app.chats), id: \.name) { group in
                    Text(group.name)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.soft)
                        .padding(.horizontal, 18)
                        .padding(.top, 14)
                        .padding(.bottom, 4)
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

    private func row(_ chat: Chat) -> some View {
        let isOpen = app.current.chat?.id == chat.id
        return Button {
            app.open(chat)
            close()
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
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
            .padding(.vertical, 9)
            .background(isOpen ? Theme.bubble : .clear, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .accessibilityIdentifier("chat")
        .contextMenu {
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
