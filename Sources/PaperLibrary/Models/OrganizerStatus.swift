import Foundation

enum OrganizerStatusError: LocalizedError {
    case unsupportedValue(setting: String, value: String)

    var errorDescription: String? {
        switch self {
        case .unsupportedValue(let setting, let value):
            "\(value) is not a supported \(setting) value."
        }
    }
}

enum OrganizerProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case codex, claude

    var id: Self { self }
    var name: String { self == .codex ? "Codex" : "Claude" }
    var authStatusArguments: [String] { self == .codex ? ["login", "status"] : ["auth", "status"] }
    var loginArguments: [String] { self == .codex ? ["login"] : ["auth", "login"] }
    var installURL: URL {
        switch self {
        case .codex: URL(string: "https://developers.openai.com/codex/cli")!
        case .claude: URL(string: "https://code.claude.com/docs/en/quickstart")!
        }
    }
    var modelDefault: String { self == .codex ? OrganizerDefaults.model : "default" }
    var reasoningDefault: String { self == .codex ? OrganizerDefaults.reasoning : "" }
    var modelSetting: OrganizerSetting { self == .codex ? .model : .claudeModel }
    var reasoningSetting: OrganizerSetting { self == .codex ? .reasoning : .claudeReasoning }
}

struct AutomationDevice: Codable, Equatable {
    let id: String?
    let name: String
    let platform: String?
    let configuredAt: String?
}

private struct OrganizerSettingsDocument: Decodable {
    let automationDevice: AutomationDevice?
    let provider: OrganizerProvider?
    let claudeModel: String?
    let claudeReasoning: String?
    let model: String?
    let reasoning: String?
    let language: String?
}

private struct RuntimeStatusDocument: Decodable {
    let mode: String?
    let phase: String?
    let provider: OrganizerProvider?
    let model: String?
    let reasoning: String?
    let language: String?
    let configuredModel: String?
    let configuredReasoning: String?
    let configuredLanguage: String?
    let automationDevice: AutomationDevice?
    let machine: String?
    let currentFiles: [String]?
    let currentDisplayFiles: [String]?
    let queuedFiles: [String]?
    let lastCompletedAt: String?
    let lastError: String?
    let updatedAt: String?
}

private struct ProcessingPapersDocument: Decodable {
    let items: [ProcessingPaperStatus]
}

struct ProcessingPaperStatus: Codable, Equatable, Identifiable {
    let file: String
    let title: String?

    var id: String { file }

    var filename: String {
        (file as NSString).lastPathComponent
    }

    var displayTitle: String {
        let cleanedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return cleanedTitle.isEmpty ? filename : cleanedTitle
    }

    var hasResolvedTitle: Bool {
        !(title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }
}

enum OrganizerSetting: String {
    case model
    case reasoning
    case language
    case provider
    case claudeModel
    case claudeReasoning

    var allowedValues: [String] {
        switch self {
        case .model: [OrganizerDefaults.model]
        case .reasoning: [OrganizerDefaults.reasoning]
        case .language: ["english", "korean", "chinese"]
        case .provider: OrganizerProvider.allCases.map(\.rawValue)
        case .claudeModel: ["default"]
        case .claudeReasoning: [""]
        }
    }

    func accepts(_ value: String) -> Bool {
        switch self {
        case .model: CodexModel.isValidID(value)
        case .reasoning: CodexModel.isValidReasoning(value)
        case .language, .provider: allowedValues.contains(value)
        case .claudeModel: CodexModel.isValidID(value, provider: .claude)
        case .claudeReasoning: value.isEmpty || CodexModel.isValidReasoning(value)
        }
    }
}

struct OrganizerStatus: Equatable {
    var hasRuntimeStatus: Bool
    var phase: String
    var automationDeviceName: String
    var provider: OrganizerProvider
    var runningProvider: OrganizerProvider?
    var model: String
    var reasoning: String
    var language: String
    var activeFiles: [String]
    var queuedFiles: [String]
    var processingPapers: [ProcessingPaperStatus]
    var lastCompletedAt: String?
    var lastError: String
    var updatedAt: String?

    static let unavailable = OrganizerStatus(
        hasRuntimeStatus: false,
        phase: "offline",
        automationDeviceName: "Automation not configured",
        provider: .codex,
        runningProvider: nil,
        model: OrganizerDefaults.model,
        reasoning: OrganizerDefaults.reasoning,
        language: "korean",
        activeFiles: [],
        queuedFiles: [],
        processingPapers: [],
        lastCompletedAt: nil,
        lastError: "",
        updatedAt: nil
    )

    var phaseLabel: String {
        switch phase {
        case "starting": "Starting organizer"
        case "checking": "Checking for new PDFs"
        case "queued": "Waiting to process"
        case "processing": "Processing with \(activeProvider.name)"
        case "editing": "Updating library with \(activeProvider.name)"
        case "idle": "Ready for Finder"
        case "error": "Processing error"
        case "remote": "Organizer ready"
        case "offline": "Organizer unavailable"
        default: "Organizer unavailable"
        }
    }

    var activeProvider: OrganizerProvider { runningProvider ?? provider }

    var detailText: String {
        var lines = [phaseLabel]
        if !activeFiles.isEmpty {
            lines.append("Processing: \(activeFiles.joined(separator: ", "))")
        }
        if !queuedFiles.isEmpty {
            lines.append("Queued: \(queuedFiles.joined(separator: ", "))")
        }
        if !lastError.isEmpty {
            lines.append(lastError)
        }
        if let updatedAt {
            lines.append("Last status update: \(updatedAt)")
        }
        lines.append("The organizer starts only when PDFs are added from Finder.")
        return lines.joined(separator: "\n")
    }
}

enum OrganizerStatusFile {
    private static let settingsPath = "Catalog/organizer-settings.json"
    private static let runtimePath = "Catalog/runtime-status.json"
    private static let processingPath = "Catalog/processing-papers.json"
    private static let staleAfter: TimeInterval = 120

    static func read(from root: URL, now: Date = Date()) -> OrganizerStatus {
        let settings: OrganizerSettingsDocument? = decodeJSON(
            at: root.appendingPathComponent(settingsPath)
        )
        let runtime: RuntimeStatusDocument? = decodeJSON(
            at: root.appendingPathComponent(runtimePath)
        )

        let processingDocument: ProcessingPapersDocument? = decodeJSON(
            at: root.appendingPathComponent(processingPath)
        )

        let configuredDevice = settings?.automationDevice ?? runtime?.automationDevice
        let runtimeIsFresh = runtime.flatMap { runtime in
            guard let value = runtime.updatedAt,
                  let updatedAt = try? Date(value, strategy: .iso8601)
            else { return false }
            return now.timeIntervalSince(updatedAt) <= staleAfter
        } ?? false
        let activePhases = ["starting", "checking", "queued", "processing", "editing"]
        let runtimeIsCurrent = runtime?.mode == "on-demand" && !activePhases.contains(runtime?.phase ?? "")
            ? runtime != nil
            : runtimeIsFresh
        let currentFiles = runtime?.currentFiles ?? []
        let progressByFile = (processingDocument?.items ?? []).reduce(
            into: [String: ProcessingPaperStatus]()
        ) { result, item in
            result[item.file] = item
        }
        let processingPapers = runtimeIsCurrent && runtime?.phase == "processing"
            ? currentFiles.map { progressByFile[$0] ?? ProcessingPaperStatus(file: $0, title: nil) }
            : []
        let activeFiles: [String]
        if !processingPapers.isEmpty {
            activeFiles = processingPapers.map(\.displayTitle)
        } else if runtime?.currentDisplayFiles?.isEmpty == false {
            activeFiles = runtime?.currentDisplayFiles ?? []
        } else {
            activeFiles = currentFiles
        }
        let connectionError: String
        if runtimeIsCurrent {
            connectionError = runtime?.lastError ?? ""
        } else if configuredDevice == nil {
            connectionError = "Paper Organizer has not been configured for this library."
        } else if runtime == nil {
            connectionError = "The local organizer has not reported its status yet."
        } else {
            connectionError = "No recent processing status was received. Run automation setup again if the organizer was interrupted."
        }

        let provider = settings?.provider ?? (settings == nil ? runtime?.provider : nil) ?? .codex
        let runtimeModel = (runtime?.provider ?? .codex) == provider ? runtime?.configuredModel ?? runtime?.model : nil
        let runtimeReasoning = (runtime?.provider ?? .codex) == provider ? runtime?.configuredReasoning ?? runtime?.reasoning : nil
        let model = provider == .claude ? settings?.claudeModel : settings?.model
        let reasoning = provider == .claude ? settings?.claudeReasoning : settings?.reasoning
        return OrganizerStatus(
            hasRuntimeStatus: runtime != nil && runtimeIsCurrent,
            phase: runtimeIsCurrent ? runtime?.phase ?? "offline" : "offline",
            automationDeviceName: configuredDevice?.name ?? runtime?.machine ?? "Automation not configured",
            provider: provider,
            runningProvider: runtimeIsCurrent && activePhases.contains(runtime?.phase ?? "") ? runtime?.provider ?? .codex : nil,
            model: model ?? (provider == .codex || settings == nil ? runtimeModel : nil) ?? provider.modelDefault,
            reasoning: reasoning ?? (provider == .codex || settings == nil ? runtimeReasoning : nil) ?? provider.reasoningDefault,
            language: settings?.language ?? runtime?.configuredLanguage ?? runtime?.language ?? "korean",
            activeFiles: runtimeIsCurrent ? activeFiles : [],
            queuedFiles: runtimeIsCurrent ? runtime?.queuedFiles ?? [] : [],
            processingPapers: processingPapers,
            lastCompletedAt: runtime?.lastCompletedAt,
            lastError: connectionError,
            updatedAt: runtime?.updatedAt
        )
    }

    static func update(_ setting: OrganizerSetting, value: String, in root: URL) throws {
        try update([setting: value], in: root)
    }

    // Save a model and its compatible reasoning together, so a worker never reads a mixed pair.
    static func update(_ values: [OrganizerSetting: String], in root: URL) throws {
        for (setting, value) in values where !setting.accepts(value) {
            throw OrganizerStatusError.unsupportedValue(setting: setting.rawValue, value: value)
        }

        let url = root.appendingPathComponent(settingsPath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [
                NSLocalizedDescriptionKey: "Paper Library automation has not been set up yet.",
            ])
        }
        let data = try Data(contentsOf: url)
        guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [
                NSLocalizedDescriptionKey: "The organizer settings file is not a JSON object.",
            ])
        }

        for (setting, value) in values { object[setting.rawValue] = value }
        object["updatedAt"] = ISO8601DateFormatter().string(from: Date())
        if values[.language] != nil {
            // Native-app changes apply only to subsequently processed papers.
            object["catalogTranslation"] = NSNull()
        }

        let updated = try JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        try updated.write(to: url, options: .atomic)
    }

    private static func decodeJSON<T: Decodable>(at url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
