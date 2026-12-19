import AppKit
import SwiftUI

struct PracticeSettings: View {
    @ObservedObject var practice: PreviewPractice
    @ObservedObject var loginItem: LoginItem
    let clearSession: () -> Void
    let trySample: () -> Void
    @StateObject private var credentials = CredentialEditor()
    @ViewState private var confirmingClear = false

    var body: some View {
        Form {
            Section("Answer provider") {
                Picker("Provider", selection: $practice.provider) {
                    ForEach(PracticeProviderKind.allCases) { provider in
                        Text(provider.title).tag(provider)
                    }
                }
                switch practice.provider {
                case .chatGPT:
                    ChatGPTSettings(plan: practice.plan)
                case .apple:
                    LabeledContent("Model", value: "Apple Intelligence on-device")
                    Text("Questions stay on this Mac. Graph and diagram analysis needs a vision-capable Apple Intelligence model on macOS 27 or later.")
                    if let reason = StudyTutor.aiUnavailableReason {
                        Text(reason).foregroundStyle(.secondary)
                    }
                case .openAI:
                    TextField("Model", text: $practice.model)
                        .onAppear { credentials.checkSavedKey() }
                    if practice.model != PracticeProviderConfiguration.defaultModel {
                        Button("Use GPT-6.2 Astra") { practice.model = PracticeProviderConfiguration.defaultModel }
                    }
                    SecureField("OpenAI API key", text: $credentials.key)
                    HStack {
                        Button("Save API Key") { credentials.save() }
                            .disabled(credentials.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("Remove API Key") { credentials.remove() }
                            .disabled(!credentials.hasKey)
                        if credentials.hasKey {
                            Text("Stored in Keychain").foregroundStyle(.secondary)
                        }
                    }
                    Text("When you ask, this provider sends the question text and any included image to OpenAI. It uses a separately billed API key.")
                    if let status = credentials.status {
                        Text(status).foregroundStyle(.secondary)
                    }
                }
                if practice.provider != .apple {
                    Toggle("Faster answers", isOn: $practice.quickAnswers)
                    Text("Uses shorter explanations and lower reasoning effort on supported models. Turn this off for complex questions.")
                        .foregroundStyle(.secondary)
                }
            }

            Section("Startup") {
                Toggle("Open at Login", isOn: Binding(
                    get: { loginItem.isEnabled },
                    set: { enabled in Task { await loginItem.setEnabled(enabled) } }
                ))
                .disabled(loginItem.isUpdating || loginItem.needsApproval)
                if let message = loginItem.message {
                    Text(message).foregroundStyle(.secondary)
                    Button("Open Login Items…") { loginItem.openSettings() }
                }
            }

            Section("Screen Recording") {
                Text("When you ask, Margin Study reads the active app’s window if it allows capture.")
                if practice.hasPermission {
                    Label("Screen Recording allowed", systemImage: "checkmark.circle")
                } else {
                    Button("Allow Screen Recording…") { practice.requestPermission() }
                }
                Button("Open Screen Recording Settings") { practice.openPermissionSettings() }
            }

            Section("Practice shortcuts") {
                Toggle("Enable shortcuts in other apps", isOn: $practice.globalShortcutsEnabled)
                LabeledContent("Point and ask", value: practice.pointShortcut)
                LabeledContent("Select an area", value: practice.regionShortcut)
                Toggle("Include Shift in both shortcuts", isOn: $practice.useAlternateShortcuts)
                Toggle("Open answer panel automatically", isOn: $practice.opensAnswerPanel)
                Text("Click the answer in the menu bar to see the explanation. Click a warning icon to see what needs attention.")
                if let issue = practice.hotkeyIssue {
                    Text(issue).foregroundStyle(.secondary)
                }
            }

            Section("Questions and privacy") {
                Text("There’s no saved question history. The latest capture and the editor’s current question and reply stay in memory until replaced, cleared or you quit.")
                Text("ChatGPT plan and OpenAI API send questions and included images to OpenAI. Apple Intelligence and simple calculations run on this Mac.")
                    .foregroundStyle(.secondary)
                Button("Clear questions and answers…") { confirmingClear = true }
                    .confirmationDialog("Clear this session?", isPresented: $confirmingClear) {
                        Button("Clear Questions and Answers", role: .destructive, action: clearSession)
                    } message: {
                        Text("This clears the current editor and latest capture, including their answers, on this Mac. Clipboard contents and provider records are unchanged.")
                    }
            }

            Section("Try it") {
                Button("Open Sample Question", action: trySample)
                Text("The sample works without Screen Recording, Apple Intelligence, or an API key.")
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 510, idealWidth: 550, minHeight: 450, idealHeight: 640)
        .onAppear {
            loginItem.refresh()
            practice.refreshPermission()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem.refresh()
            practice.refreshPermission()
        }
    }
}

struct PlanRecovery: View {
    let error: ChatGPTError
    let openSettings: () -> Void

    var body: some View {
        HStack {
            if error == .usageLimit {
                Button("Manage usage") { NSWorkspace.shared.open(ChatGPTPlan.usageURL) }
                    .buttonStyle(.borderedProminent)
            }
            Button("Settings…", action: openSettings)
        }
    }
}

private struct ChatGPTSettings: View {
    @ObservedObject var plan: ChatGPTPlan

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if plan.choices.count > 1 {
                Picker("Account", selection: Binding(
                    get: { plan.selectedID },
                    set: { clientID in Task { await plan.selectAccount(clientID) } }
                )) {
                    ForEach(plan.choices) { choice in
                        Text(choice.label).tag(choice.id)
                    }
                }
                .disabled(plan.busy)
            } else if let account = plan.choices.first, plan.signedIn {
                LabeledContent("Account", value: account.label)
            }

            if plan.authorized {
                if !plan.models.isEmpty {
                    Picker("Model", selection: Binding(get: { plan.modelID }, set: plan.selectModel)) {
                        ForEach(plan.models) { model in
                            Text(model.displayName).tag(model.slug)
                        }
                    }
                    .disabled(plan.busy)
                }
                Label("Using ChatGPT plan", systemImage: "checkmark.circle")
            } else {
                Text("Sign in and approve plan usage to use your included allowance. No API key needed.")
            }

            if plan.waitingForBrowser {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Finish signing in with your browser.")
                    Spacer()
                    Button("Cancel") { plan.cancelSignIn() }
                }
            } else {
                HStack {
                    if !plan.authorized {
                        Button(plan.signedIn ? "Allow Plan Usage" : "Continue with ChatGPT") {
                            Task { await plan.connect() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(plan.busy)
                    } else {
                        Button("Refresh Models") { Task { await plan.load() } }
                            .disabled(plan.busy)
                    }
                    if !plan.choices.isEmpty {
                        Menu("Account") {
                            if plan.signedIn {
                                Button("Sign In Again") { Task { await plan.connect() } }
                                Button("Sign Out") { Task { await plan.disconnect() } }
                            }
                            Button("Add Account…") { Task { await plan.connect(newAccount: true) } }
                        }
                        .fixedSize()
                        .disabled(plan.busy)
                    }
                    if plan.busy { ProgressView().controlSize(.small) }
                    Spacer()
                    Link("Manage usage", destination: ChatGPTPlan.usageURL)
                }
            }
            if let message = plan.message {
                Text(message).foregroundStyle(.secondary)
            }
            Text("When you ask, Margin Study sends the question and any included image to ChatGPT. To stay within your allowance, keep credit use off in ChatGPT Settings → Usage.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { await plan.load() }
        .onDisappear { plan.cancelSignIn() }
        .alert("Your ChatGPT plan is connected", isPresented: $plan.showWelcome) {
            Button("Continue", role: .cancel) {}
            Button("Manage Usage") { NSWorkspace.shared.open(ChatGPTPlan.usageURL) }
        } message: {
            Text("Questions use your ChatGPT plan allowance. You can review limits and credit use in ChatGPT Settings → Usage.")
        }
    }
}

@MainActor
private final class CredentialEditor: ObservableObject {
    @Published var key = ""
    @Published private(set) var status: String?
    @Published private(set) var hasKey = false

    func checkSavedKey() { hasKey = PracticeProvider.hasAPIKey }

    func save() {
        do {
            try PracticeProvider.saveAPIKey(key)
            key = ""
            hasKey = true
            status = nil
        } catch {
            status = error.localizedDescription
        }
    }

    func remove() {
        do {
            try PracticeProvider.removeAPIKey()
            key = ""
            hasKey = false
            status = nil
        } catch {
            status = error.localizedDescription
        }
    }
}
