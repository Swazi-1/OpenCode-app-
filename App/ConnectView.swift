import SwiftUI

/// First screen: address, username, password. Also used to change the server later.
struct ConnectView: View {
    @Environment(ServerStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var editing: Server?

    @State private var address = ""
    @State private var username = "opencode"
    @State private var password = ""
    @State private var busy = false
    @State private var problem: String?
    @State private var exposed: Pending?
    @FocusState private var focus: Field?

    private enum Field { case address, username, password }
    private struct Pending { var server: Server; var password: String }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "chevron.right.square.fill")
                            .font(.system(size: 52))
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                        Text("Connect to server").font(.title2.bold())
                        Text("Type the address you use for OpenCode in your browser.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                }
                .listRowBackground(Color.clear)

                Section {
                    TextField("192.168.2.148:645", text: $address)
                        .keyboardType(.URL)
                        .focused($focus, equals: .address)
                        .submitLabel(.next)
                        .onSubmit { focus = .username }
                        .accessibilityIdentifier("address")
                } header: { Text("Address") }

                Section {
                    TextField("Username", text: $username)
                        .textContentType(.username)
                        .focused($focus, equals: .username)
                        .submitLabel(.next)
                        .onSubmit { focus = .password }
                        .accessibilityIdentifier("username")
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .focused($focus, equals: .password)
                        .submitLabel(.go)
                        .onSubmit(connect)
                        .accessibilityIdentifier("password")
                } header: { Text("Login") } footer: {
                    Text("Connect the first time on your home Wi-Fi. After that it also works away from home.")
                }

                Section {
                    Button(action: connect) {
                        HStack {
                            Spacer()
                            if busy { ProgressView().padding(.trailing, 6) }
                            Text(busy ? "Connecting…" : "Connect").bold()
                            Spacer()
                        }
                    }
                    .disabled(busy || address.isEmpty || password.isEmpty)
                    .accessibilityIdentifier("connect")
                } footer: {
                    if let problem {
                        Text(problem).foregroundStyle(.red).accessibilityIdentifier("problem")
                    }
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                if editing != nil {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                }
            }
            .alert("This connection isn't private", isPresented: Binding(get: { exposed != nil }, set: { if !$0 { exposed = nil } }), presenting: exposed) { pending in
                Button("Cancel", role: .cancel) {}
                Button("Connect anyway", role: .destructive) { Task { await finish(pending) } }
            } message: { _ in
                Text("The address starts with http and isn't on your home network, so others could read your password. Use an https address instead.")
            }
        }
        .onAppear {
            guard let editing else { return }
            address = editing.home.absoluteString
            username = editing.username
            password = Keychain.password ?? ""
        }
    }

    private func connect() {
        guard !busy, !address.isEmpty, !password.isEmpty else { return }
        focus = nil
        problem = nil
        let found = Address.candidates(address)
        guard let first = found.first else {
            problem = ConnectError.badAddress.errorDescription
            return
        }
        // Ask before a password goes out in the open.
        let safe = found.filter { !Address.isExposed($0) }
        if safe.isEmpty {
            exposed = Pending(server: Server(home: first, username: username), password: password)
            return
        }
        busy = true
        Task {
            defer { busy = false }
            do {
                let login = Login(username: username, password: password)
                let home = try await Connection.first(of: safe, login: login, timeout: 6).url
                await finish(Pending(server: Server(home: home, username: username), password: password))
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func finish(_ pending: Pending) async {
        let login = Login(username: pending.server.username, password: pending.password)
        // Same server as before: keep this phone's key.
        let old = editing?.home == pending.server.home ? Keychain.outside : nil
        let pass = await Connection.pair(pending.server.home, login: login, old: old, name: UIDevice.current.model)
        store.save(pending.server, password: pending.password, pass: pass)
        dismiss()
    }
}
