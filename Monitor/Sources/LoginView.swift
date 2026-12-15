import SwiftUI

struct LoginView: View {
    @EnvironmentObject var state: AppState
    @State private var email = UserDefaults.standard.string(forKey: "lastEmail") ?? ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    @State private var showServer = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.bubble.fill")
                            .font(.system(size: 52))
                            .foregroundStyle(Color.accentColor)
                        Text("Booth Monitor").font(.title.bold())
                        Text("Log in met je account van de photobooth-website. Je ziet dan al je booths en krijgt meldingen bij storingen.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .listRowBackground(Color.clear)

                Section {
                    TextField("E-mailadres", text: $email)
                        .textContentType(.username)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Wachtwoord", text: $password)
                        .textContentType(.password)
                        .onSubmit { Task { await submit() } }
                }

                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }

                Section {
                    Button {
                        Task { await submit() }
                    } label: {
                        HStack {
                            Spacer()
                            if busy { ProgressView() } else { Text("Inloggen").bold() }
                            Spacer()
                        }
                    }
                    .disabled(busy || email.isEmpty || password.isEmpty)
                }

                Section {
                    DisclosureGroup("Server", isExpanded: $showServer) {
                        TextField("Adres", text: $state.server)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.footnote)
                        Button("Standaard herstellen") { state.server = API.defaultServer }
                            .font(.footnote)
                    }
                }
            }
            .navigationTitle("Inloggen")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func submit() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            UserDefaults.standard.set(email, forKey: "lastEmail")
            try await state.login(email: email.trimmingCharacters(in: .whitespaces), password: password)
            password = ""
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }
}
