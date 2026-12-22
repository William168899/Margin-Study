import AppKit
import Combine
import CoreGraphics
import Foundation

@MainActor
final class PreviewPractice: ObservableObject {
    enum SettingsSection: String, CaseIterable {
        case general = "General"
        case answers = "Answers"
        case privacy = "Privacy"
    }

    @Published var settingsSection: SettingsSection = .general
    enum Mode {
        case point
        case region
    }

    enum Stage {
        case locating
        case choosingPoint
        case selecting
        case reading
        case answering

        var label: String {
            switch self {
            case .locating: "Finding the active window…"
            case .choosingPoint: "Click the question. Press Escape to cancel."
            case .selecting: "Drag around the question and its choices. Press Escape to cancel."
            case .reading: "Reading the question…"
            case .answering: "Preparing an explanation…"
            }
        }
    }

    struct Result {
        let image: ImportedQuestionImage
        let answer: PracticeAnswer
        let menu: MenuAnswer

        init(image: ImportedQuestionImage, answer: PracticeAnswer) {
            self.image = image
            self.answer = answer
            // Format once, after the provider has validated the original choices.
            self.menu = MenuAnswer(capture: answer)
        }
    }

    @Published private(set) var stage: Stage?
    @Published private(set) var latest: Result?
    @Published private(set) var issue: String?
    @Published private(set) var planIssue: ChatGPTError?
    @Published private(set) var permissionRequired = false
    @Published private(set) var hotkeyIssue: String?
    @Published private(set) var showsPreview = false
    @Published private(set) var canCaptureFromMenu = false
    @Published private(set) var hasPermission = CGPreflightScreenCaptureAccess()
    @Published var provider: PracticeProviderKind {
        didSet {
            guard provider != oldValue else { return }
            cancel()
            issue = nil
            planIssue = nil
            defaults.set(provider.rawValue, forKey: "practiceProvider")
        }
    }
    @Published var model: String {
        didSet { defaults.set(model, forKey: "practiceModel") }
    }
    @Published var useAlternateShortcuts: Bool {
        didSet {
            defaults.set(useAlternateShortcuts, forKey: "practiceAlternateShortcuts")
            hotkeys?.setUseAlternate(useAlternateShortcuts)
        }
    }
    @Published var globalShortcutsEnabled: Bool {
        didSet {
            defaults.set(globalShortcutsEnabled, forKey: "practiceGlobalShortcuts")
            hotkeys?.setEnabled(globalShortcutsEnabled)
            if globalShortcutsEnabled { _ = QuestionImage.recognitionPreparation }
        }
    }
    @Published var opensAnswerPanel: Bool {
        didSet { defaults.set(opensAnswerPanel, forKey: "opensAnswerPanel") }
    }
    @Published var quickAnswers: Bool {
        didSet { defaults.set(quickAnswers, forKey: "quickAnswers") }
    }

    let plan = ChatGPTPlan()
    private let defaults = UserDefaults.standard
    private let selection = PreviewSelection()
    private var lastSource: NSRunningApplication?
    private var openFallback: ((Mode) -> Void)?
    private var revealAnswer: (() -> Void)?
    private var hotkeys: PreviewHotkeys?
    private var task: Task<Void, Never>?
    private var requestID: UUID?
    private var shouldSetUpChatGPT = CommandLine.arguments.contains("--setup-chatgpt")

    init() {
        let providerName = defaults.string(forKey: "practiceProvider") ?? ""
        provider = PracticeProviderKind(rawValue: providerName) ?? .apple
        let savedModel = defaults.string(forKey: "practiceModel")?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        model = savedModel.isEmpty || savedModel == "gpt-4.1-mini"
            ? PracticeProviderConfiguration.defaultModel
            : savedModel
        useAlternateShortcuts = defaults.bool(forKey: "practiceAlternateShortcuts")
        globalShortcutsEnabled = defaults.object(forKey: "practiceGlobalShortcuts") as? Bool ?? true
        opensAnswerPanel = defaults.bool(forKey: "opensAnswerPanel")
        quickAnswers = defaults.object(forKey: "quickAnswers") as? Bool ?? true
    }

    var configuration: PracticeProviderConfiguration {
        let selectedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return PracticeProviderConfiguration(kind: provider, model: selectedModel.isEmpty
                                             ? PracticeProviderConfiguration.defaultModel : selectedModel,
                                             plan: provider == .chatGPT ? plan : nil, quickAnswers: quickAnswers)
    }

    var pointShortcut: String { useAlternateShortcuts ? "⌃⌥⇧C" : "⌃⌥C" }
    var regionShortcut: String { useAlternateShortcuts ? "⌃⌥⇧R" : "⌃⌥R" }

    func startShortcuts(openFallback: @escaping (Mode) -> Void, revealAnswer: @escaping () -> Void) {
        guard hotkeys == nil else { return }
        self.openFallback = openFallback
        self.revealAnswer = revealAnswer
        let controller = PreviewHotkeys(
            enabled: globalShortcutsEnabled,
            point: { [weak self] in self?.routeShortcut(.point) },
            region: { [weak self] in self?.routeShortcut(.region) },
            onError: { [weak self] in self?.hotkeyIssue = $0 }
        )
        hotkeys = controller
        controller.setUseAlternate(useAlternateShortcuts)
        if globalShortcutsEnabled { _ = QuestionImage.recognitionPreparation }
    }

    func openSetupOnFirstLaunch() -> Bool {
        if shouldSetUpChatGPT {
            shouldSetUpChatGPT = false
            provider = .chatGPT
            settingsSection = .answers
            defaults.set(true, forKey: "practiceSetupSeen")
            return true
        }
        guard !defaults.bool(forKey: "practiceSetupSeen") else { return false }
        defaults.set(true, forKey: "practiceSetupSeen")
        return true
    }

    func refreshPermission() {
        let current = CGPreflightScreenCaptureAccess()
        if current != hasPermission { hasPermission = current }
        if current && permissionRequired {
            permissionRequired = false
            issue = nil
        }
    }

    func requestPermission() {
        if CGRequestScreenCaptureAccess() {
            refreshPermission()
        } else {
            openPermissionSettings()
        }
    }

    func openPermissionSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func rememberForegroundApp() {
        if let application = NSWorkspace.shared.frontmostApplication,
           application.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            lastSource = application
        }
        canCaptureFromMenu = supportedMenuSource != nil
    }

    private var supportedMenuSource: NSRunningApplication? {
        guard let lastSource, PreviewCapture.supportsApplication(lastSource), StudyLink.allowed else { return nil }
        return lastSource
    }

    private func routeShortcut(_ mode: Mode) {
        guard StudyLink.allowed, let source = NSWorkspace.shared.frontmostApplication,
              PreviewCapture.supportsApplication(source) else { return }
        let pointer = NSEvent.mouseLocation
        lastSource = source
        canCaptureFromMenu = true
        start(mode, in: source, pointer: pointer)
    }

    private func start(_ mode: Mode, in source: NSRunningApplication, pointer: CGPoint? = nil) {
        cancel()
        let id = UUID()
        requestID = id
        showsPreview = true
        latest = nil
        issue = nil
        planIssue = nil
        permissionRequired = false
        stage = .locating
        let configuration = self.configuration

        task = Task {
            var revealResult = false
            defer {
                if requestID == id {
                    requestID = nil
                    stage = nil
                    task = nil
                    if opensAnswerPanel, revealResult,
                       NSWorkspace.shared.frontmostApplication?.processIdentifier == source.processIdentifier {
                        revealAnswer?()
                    }
                }
            }
            do {
                let target: PreviewCaptureTarget
                if let pointer {
                    target = try PreviewCapture.target(in: source, pointer: pointer, requiringPointer: mode == .point)
                } else {
                    target = try await PreviewCapture.targetForSelection(in: source)
                }
                try Task.checkCancellation()

                let image: ImportedQuestionImage
                switch mode {
                case .point:
                    var pointedTarget = target
                    if pointer == nil {
                        stage = .choosingPoint
                        guard let point = await choosePoint(in: target) else { return }
                        try Task.checkCancellation()
                        pointedTarget = try target.pointed(at: point)
                    }
                    stage = .reading
                    image = try await PreviewCapture.point(pointedTarget)
                case .region:
                    stage = .selecting
                    guard let rect = await chooseRegion(in: target) else { return }
                    try Task.checkCancellation()
                    stage = .reading
                    image = try await PreviewCapture.region(rect, in: target)
                }

                try Task.checkCancellation()
                guard StudyLink.allowed else { return }
                stage = .answering
                let answer = try await PracticeProvider.solve(image, configuration: configuration)
                try Task.checkCancellation()
                guard requestID == id, StudyLink.allowed else { return }
                latest = Result(image: image, answer: answer)
                revealResult = true
            } catch is CancellationError {
                return
            } catch {
                guard requestID == id, !Task.isCancelled else { return }
                if let captureError = error as? PreviewCaptureError, case .permissionRequired = captureError {
                    permissionRequired = true
                    refreshPermission()
                }
                planIssue = error as? ChatGPTError
                issue = error.localizedDescription
                revealResult = true
            }
        }
    }

    func startFromMenu(_ mode: Mode, close: () -> Void) {
        rememberForegroundApp()
        close()
        guard let source = supportedMenuSource else {
            showEditorAnswer()
            openFallback?(mode)
            return
        }
        source.activate(options: [])
        start(mode, in: source)
    }

    func showEditorAnswer() {
        cancel()
        showsPreview = false
    }

    func cancel() {
        requestID = nil
        let pending = task
        task = nil
        pending?.cancel()
        if pending != nil { selection.cancel() }
        stage = nil
    }

    func clear() {
        cancel()
        latest = nil
        issue = nil
        planIssue = nil
        permissionRequired = false
    }

    private func chooseRegion(in target: PreviewCaptureTarget) async -> CGRect? {
        await withCheckedContinuation { continuation in
            selection.select(in: target.frame, near: target.pointer, processID: target.processID) {
                continuation.resume(returning: $0)
            }
        }
    }

    private func choosePoint(in target: PreviewCaptureTarget) async -> CGPoint? {
        await withCheckedContinuation { continuation in
            selection.pickPoint(in: target.frame, near: target.pointer, processID: target.processID) {
                continuation.resume(returning: $0)
            }
        }
    }
}
