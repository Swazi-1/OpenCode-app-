import SwiftUI

/// First screen: address, username, password. Also used to change the server later.
struct ConnectView: View {
    @Environment(ServerStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var editing: Server?

    @State private var address = ""
    @State private var away = ""
    @State private var username = "opencode"
    @State private var password = ""
    @State private var busy = false
    @State private var problem: String?
    @State private var exposed: Pending?
    @FocusState private var focus: Field?

    private enum Field { case address, away, username, password }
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
                } header: { Text("Login") }

                Section {
                    TextField("Optional", text: $away)
                        .keyboardType(.URL)
                        .focused($focus, equals: .away)
                        .accessibilityIdentifier("away")
                } header: { Text("Address away from home") } footer: {
                    Text("Only needed if it's different. The app uses it by itself when the first address doesn't answer.")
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
                Button("Connect anyway", role: .destructive) { finish(pending) }
            } message: { _ in
                Text("The address starts with http and isn't on your home network, so others could read your password. Use Tailscale or an https address instead.")
            }
        }
        .onAppear {
            guard let editing else { return }
            address = editing.home.absoluteString
            away = editing.away?.absoluteString ?? ""
            username = editing.username
            password = Keychain.password ?? ""
        }
    }

    private func connect() {
        guard !busy, !address.isEmpty, !password.isEmpty else { return }
        focus = nil
        problem = nil
        let homes = Address.candidates(address)
        let aways = away.isEmpty ? [] : Address.candidates(away)
        guard !homes.isEmpty, away.isEmpty || !aways.isEmpty else {
            problem = ConnectError.badAddress.errorDescription
            return
        }
        // Ask before a password goes out in the open, so leave those addresses out of the search.
        let typedPlain = homes.count == 1 && Address.isExposed(homes[0])
        busy = true
        Task {
            defer { busy = false }
            let login = Login(username: username, password: password)
            var server = Server(home: homes[0], away: aways.first, username: username)
            if typedPlain {
                exposed = Pending(server: server, password: password)
                return
            }
            do {
                let safeHomes = homes.filter { !Address.isExposed($0) }
                let safeAways = aways.filter { !Address.isExposed($0) }
                guard !safeHomes.isEmpty, aways.isEmpty || !safeAways.isEmpty else {
                    exposed = Pending(server: server, password: password)
                    return
                }
                do {
                    server.home = try await Connection.first(of: safeHomes, login: login, timeout: 6).url
                    // Can't be tried from home in every case, so a failure here doesn't stop you.
                    if let found = try? await Connection.first(of: safeAways, login: login, timeout: 6).url { server.away = found }
                    else { server.away = safeAways.first }
                } catch let error as ConnectError {
                    // Away from home right now: the second address is enough.
                    guard !safeAways.isEmpty, case .unreachable = error else { throw error }
                    server.home = safeHomes[0]
                    server.away = try await Connection.first(of: safeAways, login: login, timeout: 10).url
                }
                finish(Pending(server: server, password: password))
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func finish(_ pending: Pending) {
        store.save(pending.server, password: pending.password)
        dismiss()
    }
}
