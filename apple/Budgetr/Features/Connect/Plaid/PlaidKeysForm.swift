import SwiftUI

/// The user's own Plaid developer keys: client ID, secret, environment, and an
/// optional OAuth redirect URI. Saved only to this iPhone's Keychain.
struct PlaidKeysForm: View {
    let plaid: PlaidConnector
    let onSaved: (PlaidKeys) -> Void

    @State private var clientId = ""
    @State private var secret = ""
    @State private var environment: PlaidEnvironment = .sandbox
    @State private var redirect = ""
    @State private var showsAdvanced = false
    @State private var error: String?

    static let dashboardURL = URL(string: "https://dashboard.plaid.com/developers/keys")!

    private static let environments: [(label: String, value: PlaidEnvironment)] =
        PlaidEnvironment.allCases.map { (label: $0.label, value: $0) }

    private var canSave: Bool {
        !clientId.trimmingCharacters(in: .whitespaces).isEmpty && !secret.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PlaidKeysExplainer()
            PlaidKeyField(label: "Client ID", placeholder: "From Plaid's Keys page", text: $clientId, secure: false)
            PlaidKeyField(label: "Secret", placeholder: "The secret for the environment below", text: $secret, secure: true)
            environmentPicker
            advanced
            if let error {
                Text(error).font(F.body(12.5)).foregroundStyle(T.coral).fixedSize(horizontal: false, vertical: true)
            }
            PillButton(title: "Save keys", systemImage: "key", role: .primary, action: save)
                .disabled(!canSave)
                .opacity(canSave ? 1 : 0.45)
        }
        .onAppear(perform: load)
        .animation(M.settle, value: showsAdvanced)
    }

    private var environmentPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow("Environment")
            Segmented(options: Self.environments, selection: $environment)
            Text(environment == .sandbox
                 ? "Sandbox uses Plaid's test banks (user_good / pass_good). Nothing real is connected."
                 : "Production connects your real banks. Plaid must have approved your account for Production.")
                .font(F.body(12))
                .foregroundStyle(T.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var advanced: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                Haptics.tap()
                showsAdvanced.toggle()
            } label: {
                HStack(spacing: 6) {
                    Text("OAuth redirect URI (optional)").font(F.medium(13)).foregroundStyle(T.muted)
                    Image(systemName: showsAdvanced ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(T.faint)
                }
            }
            .buttonStyle(.plain)
            if showsAdvanced {
                PlaidKeyField(label: "Redirect URI", placeholder: "https://… (registered in Plaid's dashboard)", text: $redirect, secure: false)
                Text("Only if you host a Universal Link for budgetr. Leave empty and Plaid finishes bank sign-in inside the browser sheet.")
                    .font(F.body(12)).foregroundStyle(T.faint).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func load() {
        guard let keys = plaid.keys() else { return }
        clientId = keys.clientId
        secret = keys.secret
        environment = keys.environment
        redirect = keys.oauthRedirectURI ?? ""
        showsAdvanced = keys.oauthRedirectURI != nil
    }

    private func save() {
        let keys = PlaidKeys(clientId: clientId, secret: secret, environment: environment, oauthRedirectURI: redirect)
        if let r = keys.oauthRedirectURI, URL(string: r)?.scheme != "https" {
            error = "The redirect URI must start with https://."
            Haptics.error()
            return
        }
        do {
            try plaid.save(keys: keys)
            error = nil
            Haptics.success()
            onSaved(keys)
        } catch let e as BankSourceError {
            error = e.userMessage
            Haptics.error()
        } catch {
            self.error = "Couldn't save your Plaid keys."
            Haptics.error()
        }
    }
}

/// What these keys are and where they go.
private struct PlaidKeysExplainer: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("These are your own Plaid developer keys. budgetr keeps them only in this iPhone's Keychain and uses them to talk to Plaid directly — no budgetr server in between.")
                .font(F.body(13))
                .foregroundStyle(T.muted)
                .fixedSize(horizontal: false, vertical: true)
            Link(destination: PlaidKeysForm.dashboardURL) {
                HStack(spacing: 6) {
                    Text("Open dashboard.plaid.com").font(F.semibold(13.5))
                    Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(T.jade)
            }
        }
    }
}

/// One labelled single-line field; `secure` hides the text.
struct PlaidKeyField: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    let secure: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow(label)
            input
                .font(F.mono(13))
                .foregroundStyle(T.paper)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(T.panel))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(T.line, lineWidth: 0.75))
        }
    }

    @ViewBuilder private var input: some View {
        if secure {
            SecureField(placeholder, text: $text)
        } else {
            TextField(placeholder, text: $text)
        }
    }
}
