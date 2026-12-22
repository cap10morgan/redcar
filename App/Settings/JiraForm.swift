import RedcarModel
import SwiftUI

/// Signs in to Jira with an API token, which the host checks before keeping.
struct JiraForm: View {
    let host: HostModel
    @State private var site = ""
    @State private var email = ""
    @State private var token = ""
    @State private var isBusy = false
    @State private var problem: String?
    @State private var isSigningOut = false

    private static let tokens = URL(string: "https://id.atlassian.com/manage-profile/security/api-tokens")

    private var isSignedIn: Bool {
        if case .ready = host.condition(of: .jira) { true } else { false }
    }

    /// Signed in, even if Jira can't be reached just now.
    private var hasSignIn: Bool {
        if case .problem = host.condition(of: .jira) { true } else { isSignedIn }
    }

    var body: some View {
        Form {
            Section {
                ServiceStatusRow(host: host, service: .jira)
                if hasSignIn { Button("Sign Out…") { isSigningOut = true }.disabled(isBusy) }
            }
            if !isSignedIn {
                Section {
                    TextField("Site", text: $site, prompt: Text(verbatim: "your-team.atlassian.net"))
                    TextField("Email", text: $email, prompt: Text(verbatim: "you@example.com"))
                        .textContentType(.emailAddress)
                    SecureField("API token", text: $token, prompt: Text("Paste it here"))
                    if let problem {
                        ProblemLabel(problem)
                    }
                    HStack {
                        if let tokens = Self.tokens { Link("Create an API token", destination: tokens) }
                        Spacer()
                        if isBusy { ProgressView().controlSize(.small) }
                        Button(isBusy ? "Checking…" : "Sign In", action: signIn)
                            .keyboardShortcut(.defaultAction)
                            .tint(.carRedFill)
                            .disabled(isBusy || site.withoutPadding.isEmpty || email.withoutPadding.isEmpty || token.withoutPadding.isEmpty)
                    }
                } header: {
                    Text("Sign in")
                } footer: {
                    Text("Redcar tries the token before saving it in this Mac’s Keychain. It only reads Jira.")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .autocorrectionDisabled()
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Sign out of Jira?", isPresented: $isSigningOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { host.run(.signOutOfJira) }
        } message: {
            Text("The token is deleted from this Mac’s Keychain. Jira triggers stop until you sign in again.")
        }
    }

    private func signIn() {
        problem = nil
        isBusy = true
        Task {
            do {
                _ = try await host.perform(.signInToJira(site: site.withoutPadding, email: email.withoutPadding, token: token.withoutPadding))
                token = ""
            } catch {
                problem = error.localizedDescription
            }
            isBusy = false
        }
    }
}
