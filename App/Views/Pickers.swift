import SwiftUI

struct ModelPicker: View {
    let chat: ChatModel
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var picked: AIModel? { app.model(chat.model) }

    private var groups: [(name: String, models: [AIModel])] {
        let text = search.trimmingCharacters(in: .whitespaces)
        let fitting = app.models.filter { text.isEmpty || $0.name.localizedCaseInsensitiveContains(text) || $0.provider.localizedCaseInsensitiveContains(text) || $0.ref.id.localizedCaseInsensitiveContains(text) }
        return Dictionary(grouping: fitting, by: \.provider)
            .map { (name: $0.key, models: $0.value.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            List {
                if let picked, !picked.efforts.isEmpty, search.isEmpty {
                    Section("Thinking for \(picked.name)") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                effort("Standard", nil)
                                ForEach(picked.efforts, id: \.self) { effort($0.capitalizedFirst, $0) }
                            }
                            .padding(.horizontal, 16)
                        }
                        .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 12, trailing: 0))
                    }
                    .listRowBackground(Theme.box)
                }
                let recent = app.recent.compactMap { app.model($0) }
                if search.isEmpty, !recent.isEmpty {
                    Section("Recent") { ForEach(recent) { row($0, provider: true) } }.listRowBackground(Theme.box)
                }
                ForEach(groups, id: \.name) { group in
                    Section(group.name) { ForEach(group.models) { row($0, provider: false) } }.listRowBackground(Theme.box)
                }
                if app.models.isEmpty { Text("The models appear once your server answers.").foregroundStyle(Theme.soft).listRowBackground(Color.clear) }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.page)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search models")
            .navigationTitle("Model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(Theme.accent)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func effort(_ name: String, _ value: String?) -> some View {
        let on = chat.model?.effort == value
        return Button {
            guard var ref = chat.model else { return }
            ref.effort = value
            chat.pick(ref)
        } label: {
            Text(name)
                .font(.subheadline.weight(on ? .semibold : .regular))
                .foregroundStyle(on ? .white : Theme.text)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(on ? Theme.accent : Theme.bubble, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func row(_ model: AIModel, provider: Bool) -> some View {
        Button {
            // The effort stays when the new model has it too.
            let effort = chat.model?.effort.flatMap { model.efforts.contains($0) ? $0 : nil }
            let known = app.recent.first { $0.same(as: model.ref) }
            chat.pick(ModelRef(provider: model.ref.provider, id: model.ref.id, effort: known?.effort ?? effort))
            if model.efforts.isEmpty { dismiss() }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.name).foregroundStyle(Theme.text)
                    if provider || model.free { Text([provider ? model.provider : nil, model.free ? "Free" : nil].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.soft) }
                }
                Spacer()
                if model.ref.same(as: chat.model) { Image(systemName: "checkmark").foregroundStyle(Theme.accent).fontWeight(.semibold) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(model.ref.same(as: chat.model) ? .isSelected : [])
    }
}

/// Where a new chat works: home, a recent project, or any folder.
struct FolderPicker: View {
    @Binding var folder: String?
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    choice("Home folder", nil, symbol: "house")
                    if let home = app.home { NavigationLink { FolderList(directory: home, pick: pick) } label: { Label { Text("Browse folders").foregroundStyle(Theme.text) } icon: { Image(systemName: "folder.badge.gearshape").foregroundStyle(Theme.soft) } } }
                }
                .listRowBackground(Theme.box)
                let projects = app.projects.filter { $0.directory != app.home }
                if !projects.isEmpty {
                    Section("Recent") { ForEach(projects.prefix(15)) { choice($0.name, $0.directory, symbol: "folder") } }.listRowBackground(Theme.box)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.page)
            .navigationTitle("Folder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .tint(Theme.accent)
    }

    private func pick(_ directory: String?) {
        folder = directory
        dismiss()
    }

    private func choice(_ name: String, _ directory: String?, symbol: String) -> some View {
        Button { pick(directory) } label: {
            HStack {
                Label { Text(name).foregroundStyle(Theme.text) } icon: { Image(systemName: symbol).foregroundStyle(Theme.soft) }
                Spacer()
                if folder == directory { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct FolderList: View {
    let directory: String
    let pick: (String?) -> Void
    @Environment(AppModel.self) private var app
    @State private var folders: [String]?
    @State private var problem: String?
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        List {
            Button { name = ""; naming = true } label: { Label("New folder", systemImage: "folder.badge.plus").foregroundStyle(Theme.accent) }
                .listRowBackground(Theme.box)
            ForEach(folders ?? [], id: \.self) { name in
                NavigationLink { FolderList(directory: directory + "/" + name, pick: pick) } label: { Label { Text(name).foregroundStyle(Theme.text) } icon: { Image(systemName: "folder").foregroundStyle(Theme.soft) } }
            }
            .listRowBackground(Theme.box)
            if folders?.isEmpty == true { Text("No folders in here").foregroundStyle(Theme.soft).listRowBackground(Color.clear) }
            if let problem { Text(problem).foregroundStyle(Theme.bad).listRowBackground(Color.clear) }
        }
        .overlay { if folders == nil, problem == nil { ProgressView() } }
        .scrollContentBackground(.hidden)
        .background(Theme.page)
        .navigationTitle(Project.name(of: directory))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Use this folder") { pick(directory) } } }
        .task { await load() }
        .alert("New folder", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Make") { make() }
        } message: { Text("In \(Project.name(of: directory))") }
    }

    private func load() async {
        do {
            guard let api = app.api else { throw APIError.offline }
            folders = try await api.folders(in: directory)
            problem = nil
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Makes the folder and starts the chat in it.
    private func make() {
        let name = self.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        guard !name.contains("/"), name != ".", name != ".." else { return problem = "A folder name can't have a slash in it." }
        guard folders?.contains(name) != true else { return problem = "There is already a folder with that name." }
        Task {
            do {
                guard let api = app.api else { throw APIError.offline }
                try await api.makeFolder(name, in: directory)
                pick(directory + "/" + name)
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(ServerStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("look") private var look = Look.system
    @AppStorage("letters") private var letters = Letters.plain
    @AppStorage("name") private var name = ""
    @AppStorage("mascot-on") private var hasMascot = true
    @State private var editing = false
    @State private var leaving = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row("Your name", "person") { TextField("For the greeting", text: $name).multilineTextAlignment(.trailing).foregroundStyle(Theme.soft).submitLabel(.done).accessibilityIdentifier("name") }
                }
                .listRowBackground(Theme.box)
                Section("Appearance") {
                    row("Look", "circle.lefthalf.filled") { choice($look) { $0.name } }
                    row("Letters", "textformat") { choice($letters) { $0.name } }
                    NavigationLink { MascotPage() } label: {
                        row("Mascot", "face.smiling") { Text(hasMascot ? "On" : "Off").foregroundStyle(Theme.soft) }
                    }
                    .accessibilityIdentifier("mascot-page")
                }
                .listRowBackground(Theme.box)
                Section("Server") {
                    row("Address", "server.rack") { Text(app.server.home.host() ?? "").foregroundStyle(Theme.soft) }
                    row("Connection", app.secure ? "lock" : "wifi") { Text(state).foregroundStyle(Theme.soft) }
                    Button { editing = true } label: {
                        row("Change server", "arrow.left.arrow.right") { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.soft) }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listRowBackground(Theme.box)
                Section {
                    Button { leaving = true } label: { Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right").foregroundStyle(Theme.bad) }
                } footer: {
                    Text("Your chats stay on your server. Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")")
                }
                .listRowBackground(Theme.box)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.page)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() }.tint(Theme.text).accessibilityIdentifier("close") } }
            .sheet(isPresented: $editing, onDismiss: { app.start() }) { ConnectView(editing: app.server) }
            .confirmationDialog("Sign out and forget this server?", isPresented: $leaving, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) {
                    app.pause()
                    store.forget()
                }
            }
        }
        .tint(Theme.accent)
    }

    private func row<Value: View>(_ title: String, _ symbol: String, @ViewBuilder value: () -> Value) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(Theme.text).frame(width: 26)
            Text(title).foregroundStyle(Theme.text).fixedSize()
            Spacer(minLength: 8)
            value()
        }
        .frame(minHeight: 30)
    }

    private func choice<Value: Hashable & CaseIterable>(_ value: Binding<Value>, name: @escaping (Value) -> String) -> some View where Value.AllCases: RandomAccessCollection {
        Picker("", selection: value) { ForEach(Value.allCases, id: \.self) { Text(name($0)).tag($0) } }.pickerStyle(.menu).labelsHidden().tint(Theme.soft)
    }

    private var state: String {
        switch app.link {
        case .online: app.secure ? "Encrypted" : "At home"
        case .connecting: "Connecting…"
        case .offline: "No connection"
        case .refused: "Password refused"
        }
    }
}
