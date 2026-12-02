import AppUpdates
import SwiftUI

struct AutomationSetupView: View {
    @EnvironmentObject private var store: LibraryStore

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            ProductSetupHeader("Set Up Paper Library",
                               subtitle: "Choose a language and connect an AI CLI to organize PDFs from Finder.",
                               symbol: "bolt.fill", prominent: true)

            setupSection(number: "1", title: "Summary language") {
                Picker("Summary language", selection: $store.setupLanguage) {
                    Text("English").tag("english")
                    Text("Korean").tag("korean")
                    Text("中文").tag("chinese")
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .disabled(store.isSettingUpAutomation)
            }

            setupSection(number: "2", title: "AI provider") {
                VStack(spacing: 10) {
                    OrganizerProviderPicker(selection: $store.setupProvider)
                    OrganizerCLIStatusView(provider: store.setupProvider)
                }
                .disabled(store.isSettingUpAutomation)
            }

            if let error = store.automationSetupError {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Setup couldn’t finish", systemImage: "exclamationmark.triangle")
                        .font(.callout.weight(.semibold))
                    ScrollView {
                        Text(error)
                            .font(.callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 110)
                }
                .foregroundStyle(.red)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.red.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            }

            Label {
                Text("The organizer uses your signed-in \(store.setupProvider.name) account to read and summarize PDFs you add. Your catalog and settings stay on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
            }

            Divider()

            HStack {
                Button("Not Now") {
                    store.isShowingAutomationSetup = false
                }
                .keyboardShortcut(.cancelAction)
                .disabled(store.isSettingUpAutomation)

                Spacer()

                Button {
                    store.setUpAutomation()
                } label: {
                    HStack(spacing: 7) {
                        if store.isSettingUpAutomation {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(store.isSettingUpAutomation ? "Setting Up…" : "Finish Setup")
                    }
                    .frame(minWidth: 130)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(store.cliReadiness(store.setupProvider).readyPath == nil || store.isSettingUpAutomation)
            }
        }
        .padding(28)
        .frame(width: 540)
        .tint(LibraryStyle.accent)
        .interactiveDismissDisabled(store.isSettingUpAutomation)
        .task(id: store.setupProvider) {
            store.checkCLI(store.setupProvider)
        }
    }

    private func setupSection<Content: View>(
        number: String,
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(number)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(.tint, in: Circle())
                Text(title)
                    .font(.headline)
            }
            content()
                .padding(.leading, 30)
        }
    }

}

struct OrganizerProviderPicker: View {
    @Binding var selection: OrganizerProvider

    var body: some View {
        Picker("AI provider", selection: $selection) {
            ForEach(OrganizerProvider.allCases) { provider in
                Text(provider.name).tag(provider)
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
    }
}

struct OrganizerCLIStatusView: View {
    @EnvironmentObject private var store: LibraryStore
    let provider: OrganizerProvider

    @ViewBuilder
    var body: some View {
        switch store.cliReadiness(provider) {
        case .notChecked, .checking:
            statusRow(icon: "arrow.triangle.2.circlepath", color: .secondary) {
                Text("Checking \(provider.name) CLI and sign-in…")
                    .foregroundStyle(.secondary)
            } accessory: {
                ProgressView().controlSize(.small)
            }
        case .signingIn:
            statusRow(icon: "person.crop.circle", color: .accentColor) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Signing in to \(provider.name)…")
                        .fontWeight(.semibold)
                    Text("Complete the sign-in in your browser.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } accessory: {
                ProgressView().controlSize(.small)
            }
        case .ready:
            statusRow(icon: "checkmark.circle.fill", color: .green) {
                Text("\(provider.name) CLI is ready").fontWeight(.semibold)
            }
        case .missing:
            statusRow(icon: "xmark.circle.fill", color: .red) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(provider.name) CLI was not found")
                        .fontWeight(.semibold)
                    Link(provider == .claude ? "Install Claude Code" : "Install Codex", destination: provider.installURL)
                        .font(.caption)
                }
            } accessory: {
                retryButton
            }
        case .signedOut:
            statusRow(icon: "person.crop.circle.badge.exclamationmark", color: .orange) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(provider.name) CLI is not signed in")
                        .fontWeight(.semibold)
                    Text("Or run \(provider.rawValue) \(provider.loginArguments.joined(separator: " ")) in Terminal.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } accessory: {
                Button("Sign In") {
                    store.signIn(provider)
                }
                .controlSize(.small)
            }
        case .runtimeMissing:
            statusRow(icon: "exclamationmark.triangle.fill", color: .orange) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Node.js was not found")
                        .fontWeight(.semibold)
                    Text("Install Node.js 18 or newer, then check again.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } accessory: {
                retryButton
            }
        case .failed(let message):
            statusRow(icon: "exclamationmark.triangle.fill", color: .red) {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            } accessory: {
                retryButton
            }
        }
    }

    private var retryButton: some View {
        Button("Check Again") {
            store.checkCLI(provider)
        }
        .controlSize(.small)
    }

    private func statusRow<Content: View, Accessory: View>(
        icon: String,
        color: Color,
        @ViewBuilder content: () -> Content,
        @ViewBuilder accessory: () -> Accessory = { EmptyView() }
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .frame(width: 20)
            content()
            Spacer(minLength: 8)
            accessory()
        }
        .padding(12)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
    }
}
