import AppKit
import Darwin
import Foundation

private enum AutomationSetupResult {
    case success
    case failure(String)
}

private struct LibraryInstructionOutput: Decodable, Sendable {
    let summary: String
    let updatedCount: Int
    let failures: [String]?
}

private enum LibraryInstructionResult: Sendable {
    case success(LibraryInstructionOutput)
    case failure(String)
}

enum OrganizerCLIReadiness: Equatable, Sendable {
    case notChecked
    case checking
    case signingIn
    case ready(path: String)
    case missing
    case signedOut(path: String)
    case runtimeMissing
    case failed(String)

    var readyPath: String? {
        if case .ready(let path) = self { return path }
        return nil
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    @Published private(set) var papers: [Paper] = []
    @Published private(set) var libraryURL: URL?
    @Published private(set) var isLoading = false
    @Published private(set) var isSettingUpAutomation = false
    @Published private(set) var automationSetupError: String?
    @Published private(set) var isRunningLibraryCommand = false
    @Published private(set) var summarizingFiles: Set<String> = []
    @Published private(set) var figureRevision = 0

    @Published private(set) var organizerStatus = OrganizerStatus.unavailable
    @Published private var readinessByProvider: [OrganizerProvider: OrganizerCLIReadiness] = [:]
    @Published private(set) var modelCatalog: CodexModelCatalog?
    @Published private(set) var isRefreshingModels = false
    @Published private(set) var modelCatalogError: String?
    @Published private(set) var cliUpdate: CodexCLIUpdate?
    @Published private(set) var isUpdatingCLI = false
    @Published private(set) var cliUpdateMessage: String?
    @Published private(set) var libraryCommandMessage: String?
    @Published private(set) var libraryCommandError: String?
    @Published var isShowingAutomationSetup = false
    @Published var setupLanguage = "korean"
    @Published var setupProvider = OrganizerProvider.codex
    @Published var errorMessage: String?
    @Published var noticeMessage: String?
    @Published private(set) var storageAccessError: Error?
    @Published private(set) var needsLibraryAccessConsent =
        UserDefaults.standard.data(forKey: LibraryLayout.locationBookmarkKey) == nil && !LibraryLayout.hasExistingCatalog()
    @Published private(set) var isChangingLibraryFolder = false
    @Published private(set) var libraryFolderError: String?
    @Published private(set) var libraryFolder: URL?

    private var didPrepareLibrary = false
    private var checkingDocumentsOnReturn = false
    private var catalogRefreshTask: Task<Void, Never>?
    private var modelRefreshTask: Task<Void, Never>?
    private var automationMigrationTask: Task<Void, Never>?

    var hasLibrary: Bool { libraryURL != nil }
    var needsDocumentsPermission: Bool {
        if case .documentsAccessDenied = storageAccessError as? StorageError { return true }
        return false
    }
    var isAutomationConfigured: Bool {
        organizerStatus.automationDeviceName != OrganizerStatus.unavailable.automationDeviceName
    }

    var isOrganizerWorking: Bool {
        isRunningLibraryCommand || ["starting", "checking", "queued", "processing", "editing"].contains(organizerStatus.phase)
    }

    var categories: [(name: String, count: Int)] {
        Dictionary(grouping: papers, by: \Paper.category)
            .map { ($0.key, $0.value.count) }
            .sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }

    func subcategories(in category: String) -> [(name: String, count: Int)] {
        Dictionary(grouping: papers.filter {
            $0.category == category && !$0.subcategory.isEmpty
        }, by: \Paper.subcategory)
            .map { ($0.key, $0.value.count) }
            .sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }

    func prepareManagedLibraryIfNeeded() {
        // Explain Documents access before the first filesystem request. Existing
        // libraries and windowless Finder actions keep their normal startup path.
        guard !didPrepareLibrary, !needsLibraryAccessConsent else { return }
        didPrepareLibrary = true
        storageAccessError = nil
        do {
            isLoading = true
            defer { isLoading = false }
            if let folder = try LibraryLayout.savedFolder() {
                try loadLibrary(at: LibraryLayout.openFolder(folder.standardizedFileURL.resolvingSymlinksInPath()), folder: folder)
            } else {
                let root = try LibraryLayout.prepareManagedLibrary()
                try loadLibrary(at: root, folder: LibraryLayout.papersURL(in: root).resolvingSymlinksInPath().deletingLastPathComponent())
            }
        } catch {
            libraryURL = nil
            papers = []
            organizerStatus = .unavailable
            storageAccessError = LibraryLayout.isPermissionError(error) ? StorageError.documentsAccessDenied : error
        }
    }

    private func loadLibrary(at root: URL, folder: URL) throws {
        let catalog = try readCatalog(at: root)
        catalogRefreshTask?.cancel()
        modelRefreshTask?.cancel()
        modelRefreshTask = nil
        isRefreshingModels = false
        libraryFolder = folder
        papers = catalog
        organizerStatus = OrganizerStatusFile.read(from: root)
        modelCatalog = CodexModelCatalog.read(from: root, provider: organizerStatus.provider)
        cliUpdate = nil
        cliUpdateMessage = nil
        modelCatalogError = nil
        libraryCommandMessage = nil
        libraryCommandError = nil
        setupLanguage = organizerStatus.language
        libraryURL = root
    }

    private var canChangeLibraryFolder: Bool {
        !isChangingLibraryFolder && !isOrganizerWorking && !isLoading
            && !isUpdatingCLI && !isSettingUpAutomation && automationMigrationTask == nil
    }

    func chooseLibraryFolder() {
        guard canChangeLibraryFolder else {
            libraryFolderError = "Wait for the current library operation to finish."
            return
        }
        libraryFolderError = nil
        let panel = NSOpenPanel()
        panel.title = "Choose Paper Library Folder"
        panel.prompt = "Use This Folder"
        panel.directoryURL = libraryFolder
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        let select: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let folder = panel.url else { return }
            self?.changeLibraryFolder(to: folder)
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: select) }
        else { select(panel.runModal()) }
    }

    private func changeLibraryFolder(to chosen: URL) {
        guard canChangeLibraryFolder else {
            libraryFolderError = "Wait for the current library operation to finish, then choose the folder again."
            return
        }
        isChangingLibraryFolder = true
        libraryFolderError = nil
        let folder = chosen.standardizedFileURL.resolvingSymlinksInPath()
        // If the previous volume is disconnected, the user can still connect
        // another library. A readable legacy catalog is copied on first setup.
        let source = libraryURL ?? (UserDefaults.standard.data(forKey: LibraryLayout.locationBookmarkKey) == nil
            && LibraryLayout.hasExistingCatalog() ? try? LibraryLayout.managedRoot() : nil)
        let worker = Task.detached(priority: .userInitiated) {
            let bookmark = try folder.bookmarkData(options: .minimalBookmark)
            let root = try LibraryLayout.selectFolder(folder, copying: source)
            return (root, bookmark)
        }
        Task {
            defer { isChangingLibraryFolder = false }
            do {
                let (root, bookmark) = try await worker.value
                try loadLibrary(at: root, folder: folder)
                UserDefaults.standard.set(bookmark, forKey: LibraryLayout.locationBookmarkKey)
                needsLibraryAccessConsent = false
                didPrepareLibrary = true
                storageAccessError = nil
                if isAutomationConfigured { refreshModels() }
                else { presentAutomationSetupIfNeeded() }
            } catch {
                libraryFolderError = LibraryLayout.isPermissionError(error)
                    ? "Paper Library can’t write to this location. Choose another folder or allow access in System Settings → Privacy & Security → Files and Folders."
                    : error.localizedDescription
            }
        }
    }

    func allowLibraryAccess() {
        checkingDocumentsOnReturn = false
        needsLibraryAccessConsent = false
        didPrepareLibrary = false
        prepareManagedLibraryIfNeeded()
        guard hasLibrary else { return }
        migrateLegacyAutomationIfNeeded()
        if isAutomationConfigured { refreshModels() }
        presentAutomationSetupIfNeeded()
    }

    func openDocumentsSettings() {
        let destination = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!
        let didOpen = NSWorkspace.shared.open(destination)
        checkingDocumentsOnReturn = didOpen && needsDocumentsPermission
    }

    func retryDocumentsAfterSettings() {
        guard checkingDocumentsOnReturn, needsDocumentsPermission else { return }
        allowLibraryAccess()
    }

    func reload() {
        guard let libraryURL else { return }
        do {
            try loadCatalog(from: libraryURL)
            refreshOrganizerStatus()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func refreshOrganizerStatus() {
        guard let libraryURL else {
            organizerStatus = .unavailable
            return
        }
        let previousCompletion = organizerStatus.lastCompletedAt
        let refreshedStatus = OrganizerStatusFile.read(from: libraryURL)
        if organizerStatus.provider != refreshedStatus.provider {
            modelCatalog = CodexModelCatalog.read(from: libraryURL, provider: refreshedStatus.provider)
            modelCatalogError = nil
            cliUpdate = nil
            cliUpdateMessage = nil
        }
        organizerStatus = refreshedStatus
        if let completion = refreshedStatus.lastCompletedAt,
           completion != previousCompletion {
            figureRevision += 1
            refreshCatalogAfterOrganizerCompletion(in: libraryURL)
        }
    }

    func selectProvider(_ provider: OrganizerProvider) {
        guard let libraryURL, provider != organizerStatus.provider, !isOrganizerWorking,
              !isRefreshingModels, !isUpdatingCLI, !isSettingUpAutomation else { return }
        do {
            try OrganizerStatusFile.update(.provider, value: provider.rawValue, in: libraryURL)
            refreshOrganizerStatus()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func updateOrganizerSetting(_ setting: OrganizerSetting, to value: String) {
        guard let libraryURL else { return }
        let provider = organizerStatus.provider
        do {
            if setting == .model {
                if provider == .claude && value == provider.modelDefault {
                    try OrganizerStatusFile.update([.claudeModel: value, .claudeReasoning: ""], in: libraryURL)
                    refreshOrganizerStatus()
                    return
                }
                guard let model = modelCatalog?.model(withID: value) else {
                    modelCatalogError = "Refresh the model list before choosing this model."
                    return
                }
                try OrganizerStatusFile.update([
                    provider.modelSetting: model.id,
                    provider.reasoningSetting: model.compatibleReasoning(preferred: organizerStatus.reasoning),
                ], in: libraryURL)
            } else {
                if setting == .reasoning, !availableReasoningEfforts.contains(value) { return }
                try OrganizerStatusFile.update(setting == .reasoning ? provider.reasoningSetting : setting, value: value, in: libraryURL)
            }
            if setting == .language { setupLanguage = value }
            refreshOrganizerStatus()
            noticeMessage = setting == .language
                ? "Language saved for newly processed papers. Existing summaries were left unchanged."
                : "Automation \(setting.rawValue) saved. The local organizer will use it for the next paper."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    var availableReasoningEfforts: [String] {
        let model = modelCatalog?.model(withID: organizerStatus.model)
        if organizerStatus.provider == .claude {
            let efforts = model?.reasoningEfforts ?? []
            return efforts.isEmpty ? [] : [""] + efforts
        }
        return model?.reasoningEfforts ?? [organizerStatus.reasoning]
    }

    func modelDisplayName(_ id: String) -> String {
        if organizerStatus.provider == .claude && id == "default" { return "Claude default" }
        let name = modelCatalog?.model(withID: id)?.displayName ?? CodexModel.name(for: id)
        // Codex display names sometimes hyphenate the family suffix.
        return name.replacingOccurrences(of: #"^(GPT-[0-9.]+)-"#, with: "$1 ", options: .regularExpression)
    }

    func refreshModels() {
        guard let libraryURL, !isRefreshingModels, !isUpdatingCLI else { return }
        let provider = organizerStatus.provider
        isRefreshingModels = true
        modelCatalogError = nil
        modelRefreshTask = Task { @MainActor [weak self] in
            let (result, update) = await Task.detached { () -> (CodexCLIResult<CodexModelCatalog>, CodexCLIUpdate?) in
                guard let node = Self.findNodeExecutable() else {
                    return (.failure("Node.js is unavailable. Check automation setup."), nil)
                }
                async let catalog = CodexModelService.fetch(in: libraryURL, node: node, provider: provider)
                async let update = CodexModelService.checkUpdate(in: libraryURL, node: node, provider: provider)
                return await (catalog, update)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.modelRefreshTask = nil
            self.isRefreshingModels = false
            guard self.libraryURL == libraryURL, self.organizerStatus.provider == provider else { return }
            self.cliUpdate = update
            switch result {
            case .success(let catalog):
                self.modelCatalog = catalog
                do { try catalog.save(in: libraryURL, provider: provider) }
                catch { self.modelCatalogError = "Models refreshed, but the list could not be saved for offline use." }
            case .failure(let message):
                // Keep the last successful catalog and never overwrite the selected model.
                self.modelCatalogError = message
            }
        }
    }

    func updateCLI() {
        guard let libraryURL, cliUpdate != nil, !isRefreshingModels, !isUpdatingCLI else { return }
        let provider = organizerStatus.provider
        refreshOrganizerStatus()
        guard !isOrganizerWorking, organizerStatus.provider == provider else {
            modelCatalogError = "Wait for Paper Organizer to finish before updating the CLI."
            return
        }
        isUpdatingCLI = true
        cliUpdateMessage = nil
        modelCatalogError = nil
        Task { @MainActor [weak self] in
            let result = await Task.detached { () -> CodexCLIResult<CodexCLIInstallation> in
                guard let node = Self.findNodeExecutable() else {
                    return .failure("Node.js is unavailable. Check automation setup.")
                }
                return CodexModelService.update(in: libraryURL, node: node, provider: provider)
            }.value
            guard let self else { return }
            self.isUpdatingCLI = false
            guard self.libraryURL == libraryURL, self.organizerStatus.provider == provider else { return }
            switch result {
            case .success(let installation):
                self.cliUpdate = nil
                self.cliUpdateMessage = "\(provider.name) CLI updated to \(installation.version)."
                self.refreshModels()
            case .failure(let message):
                self.modelCatalogError = message
            }
        }
    }

    func clearLibraryCommandFeedback() {
        guard !isRunningLibraryCommand else { return }
        libraryCommandMessage = nil
        libraryCommandError = nil
    }

    func sendLibraryInstruction(_ instruction: String) {
        let cleaned = instruction.trimmed
        guard !cleaned.isEmpty, !isRunningLibraryCommand, !isUpdatingCLI else { return }
        guard isAutomationConfigured, let libraryURL else {
            libraryCommandError = "Set up Paper Organizer before sending a command."
            return
        }

        isRunningLibraryCommand = true
        libraryCommandMessage = nil
        libraryCommandError = nil
        Task { @MainActor [weak self] in
            let result = await Task.detached {
                Self.runLibraryCommand(Data(cleaned.utf8), command: "instruct", in: libraryURL)
            }.value
            guard let self else { return }
            self.isRunningLibraryCommand = false
            switch result {
            case .success(let output):
                do {
                    try self.loadCatalog(from: libraryURL)
                    self.refreshOrganizerStatus()
                    let suffix = output.updatedCount == 0
                        ? " No catalog changes were needed."
                        : " Updated \(output.updatedCount) paper\(output.updatedCount == 1 ? "" : "s")."
                    self.libraryCommandMessage = output.summary + suffix
                } catch {
                    self.libraryCommandError = error.localizedDescription
                }
            case .failure(let message):
                self.refreshOrganizerStatus()
                self.libraryCommandError = message
            }
        }
    }

    func summarize(_ papers: [Paper]) {
        guard !papers.isEmpty, !isOrganizerWorking, !isUpdatingCLI,
              !isChangingLibraryFolder, let libraryURL else { return }
        guard isAutomationConfigured else {
            presentAutomationSetup()
            return
        }
        let files = papers.map(\.file)
        guard let input = try? JSONEncoder().encode(files) else { return }
        summarizingFiles = Set(files)
        isRunningLibraryCommand = true
        Task {
            let result = await Task.detached {
                Self.runLibraryCommand(input, command: "summarize", in: libraryURL)
            }.value
            summarizingFiles.removeAll()
            isRunningLibraryCommand = false
            // The worker saves each successful paper before moving on to the next.
            reload()
            figureRevision += 1
            switch result {
            case .success(let output):
                let message = "Summarized \(output.updatedCount) of \(files.count) papers."
                if let failures = output.failures, !failures.isEmpty {
                    let details = failures.prefix(4).joined(separator: "\n")
                    let remaining = failures.count > 4 ? "\nAnd \(failures.count - 4) more." : ""
                    errorMessage = "\(message)\n\n\(details)\(remaining)"
                } else {
                    noticeMessage = message
                }
            case .failure(let message):
                errorMessage = message
            }
        }
    }

    func presentAutomationSetupIfNeeded() {
        guard hasLibrary, !isAutomationConfigured else { return }
        presentAutomationSetup()
    }

    func presentAutomationSetup() {
        guard !isSettingUpAutomation else { return }
        automationSetupError = nil
        setupProvider = organizerStatus.provider
        isShowingAutomationSetup = true
        checkCLI(setupProvider)
    }

    func cliReadiness(_ provider: OrganizerProvider) -> OrganizerCLIReadiness {
        readinessByProvider[provider] ?? .notChecked
    }

    func checkCLI(_ provider: OrganizerProvider) {
        guard cliReadiness(provider) != .checking, cliReadiness(provider) != .signingIn else { return }
        readinessByProvider[provider] = .checking
        Task { @MainActor [weak self] in
            let readiness = await Task.detached { Self.inspectCLI(provider) }.value
            self?.readinessByProvider[provider] = readiness
        }
    }

    func signIn(_ provider: OrganizerProvider) {
        guard case .signedOut(let path) = cliReadiness(provider) else { return }
        readinessByProvider[provider] = .signingIn
        Task { @MainActor [weak self] in
            let readiness = await Task.detached { Self.runCLILogin(provider, at: path) }.value
            self?.readinessByProvider[provider] = readiness
        }
    }

    func setUpAutomation() {
        let provider = setupProvider
        guard !isSettingUpAutomation,
              let libraryURL,
              let cliPath = cliReadiness(provider).readyPath
        else { return }
        let language = setupLanguage
        automationSetupError = nil
        isSettingUpAutomation = true
        Task { @MainActor [weak self] in
            let result = await Task.detached {
                Self.runAutomationSetup(
                    in: libraryURL,
                    cliPath: cliPath,
                    provider: provider,
                    language: language
                )
            }.value
            guard let self else { return }
            self.isSettingUpAutomation = false
            switch result {
            case .success:
                self.refreshOrganizerStatus()
                self.modelCatalog = CodexModelCatalog.read(from: libraryURL, provider: self.organizerStatus.provider)
                self.isShowingAutomationSetup = false
                self.noticeMessage = "Paper Organizer is ready. A Finder action will start it only when PDFs are added."
            case .failure(let message):
                self.automationSetupError = message
            }
        }
    }

    func migrateLegacyAutomationIfNeeded() {
        guard isAutomationConfigured, automationMigrationTask == nil, let libraryURL else { return }
        automationMigrationTask = Task { @MainActor [weak self] in
            let result = await Task.detached {
                Self.runOrganizerUtility("migrate", in: libraryURL)
            }.value
            guard let self else { return }
            self.automationMigrationTask = nil
            if case .failure(let message) = result {
                self.errorMessage = message
            }
            self.refreshOrganizerStatus()
        }
    }

    func startOrganizerInBackground() -> String? {
        guard let libraryURL else { return "Paper Library storage is unavailable." }
        switch Self.runOrganizerUtility("start", in: libraryURL) {
        case .success:
            refreshOrganizerStatus()
            return nil
        case .failure(let message):
            errorMessage = message
            return message
        }
    }

    @discardableResult
    func moveIncomingPDFs(_ sourceURLs: [URL]) -> PDFMoveResult {
        guard !isChangingLibraryFolder, let libraryURL else {
            let message = isChangingLibraryFolder ? "Paper Library is changing its storage folder. Try again in a moment."
                : needsLibraryAccessConsent || needsDocumentsPermission
                ? "Open Paper Library and choose a storage folder before adding PDFs from Finder."
                : "Paper Library storage is unavailable."
            let failures = sourceURLs.map {
                PDFMoveFailure(source: $0, message: message)
            }
            errorMessage = failures.map(\.message).first
            return PDFMoveResult(moved: [], failures: failures)
        }

        let result = IncomingPDFMover.move(
            sourceURLs,
            to: LibraryLayout.waitingURL(in: libraryURL),
            excluding: libraryURL
        )
        if !result.moved.isEmpty {
            let count = result.moved.count
            noticeMessage = "Added \(count) PDF\(count == 1 ? "" : "s"). The organizer will process \(count == 1 ? "it" : "them") next."
        }
        if !result.failures.isEmpty {
            errorMessage = result.failureSummary
        }
        return result
    }

    func save(_ editedPaper: Paper) -> Bool {
        guard summarizingFiles.isEmpty else {
            errorMessage = "Wait for summarization to finish before saving edits."
            return false
        }
        guard !isChangingLibraryFolder, let libraryURL else {
            errorMessage = "Paper Library storage is unavailable."
            return false
        }
        var cleaned = editedPaper
        cleaned.cleanEditableValues()
        if let validationError = cleaned.validationError() {
            errorMessage = validationError
            return false
        }

        do {
            papers = try PaperStorage.withOrganizerLock(in: libraryURL) {
                let current = try readCatalog(at: libraryURL)
                guard let index = current.firstIndex(where: { $0.file == cleaned.file }) else {
                    throw CocoaError(.fileNoSuchFile, userInfo: [
                        NSLocalizedDescriptionKey: "The paper was no longer present in the CSV when saving began.",
                    ])
                }
                var updated = current
                updated[index] = cleaned
                try writeCatalog(updated, at: libraryURL)
                return updated
            }
            noticeMessage = "Saved “\(cleaned.title)”."
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func delete(_ requestedPapers: [Paper]) -> Set<String> {
        guard !isChangingLibraryFolder, !requestedPapers.isEmpty else { return [] }
        guard let libraryURL else {
            errorMessage = "Paper Library storage is unavailable."
            return []
        }

        let fileIDs = Set(requestedPapers.map(\.file))
        let fileManager = FileManager.default
        var failures: [String] = []
        var usedLibraryTrash = false
        var acquiredLock = false
        defer {
            if acquiredLock, isAutomationConfigured, PaperStorage.hasPendingOrganizerRequest(in: libraryURL) {
                let deletionError = errorMessage
                if let organizerError = startOrganizerInBackground(), let deletionError {
                    errorMessage = deletionError + "\n" + organizerError
                }
            }
        }

        do {
            let trashedFiles = try PaperStorage.withOrganizerLock(in: libraryURL) {
                acquiredLock = true
                let current = try readCatalog(at: libraryURL)
                let candidates = current.filter { fileIDs.contains($0.file) }
                let missing = fileIDs.subtracting(candidates.map(\.file))
                failures = requestedPapers.filter { missing.contains($0.file) }.map {
                    "“\($0.title)” is no longer in the catalog."
                }

                let papersRoot = LibraryLayout.papersURL(in: libraryURL).resolvingSymlinksInPath()
                let recoveryFolder = PaperStorage.deletedPapersURL(in: libraryURL, nextTo: papersRoot)
                var moved: [(file: String, original: URL, trash: URL?)] = []
                for paper in candidates {
                    do {
                        let relative = paper.file.split(separator: "/").dropFirst().joined(separator: "/")
                        guard let pdfURL = paper.pdfURL(in: libraryURL),
                              pdfURL.path == papersRoot.appendingPathComponent(relative).standardizedFileURL.path,
                              try pdfURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
                        else {
                            failures.append("“\(paper.title)” does not have a regular PDF at its saved path.")
                            continue
                        }
                        let trash = try PaperStorage.trashPDF(at: pdfURL, recoveryFolder: recoveryFolder, fileManager: fileManager)
                        usedLibraryTrash = usedLibraryTrash || trash.isLibraryTrash
                        moved.append((paper.file, pdfURL, trash.url))
                    } catch {
                        failures.append("“\(paper.title)” · \(error.localizedDescription)")
                    }
                }

                let trashedFiles = Set(moved.map(\.file))
                guard !trashedFiles.isEmpty else {
                    papers = current
                    return trashedFiles
                }
                let updated = current.filter { !trashedFiles.contains($0.file) }
                do {
                    try writeCatalog(updated, at: libraryURL)
                } catch {
                    // The old catalog is still intact because its replacement is atomic.
                    let notRestored = moved.compactMap { item -> String? in
                        if let trash = item.trash {
                            do {
                                try fileManager.moveItem(at: trash, to: item.original)
                                return nil
                            } catch {}
                        }
                        return item.original.lastPathComponent
                    }
                    if !notRestored.isEmpty {
                        failures.insert("Restore these PDFs from the Trash or Recently Deleted: \(notRestored.joined(separator: ", ")).", at: 0)
                    }
                    failures.insert("The catalog could not be saved. \(error.localizedDescription)", at: 0)
                    return Set<String>()
                }

                papers = updated
                return trashedFiles
            }

            if !failures.isEmpty {
                let count = trashedFiles.count
                let summary = count == 0 ? "No papers were deleted."
                    : "Removed \(count) \(count == 1 ? "paper" : "papers") from the library."
                let recovery = count > 0 && usedLibraryTrash ? "\n\nPDFs that couldn’t go to the Trash are in Settings → Recently Deleted." : ""
                let details = failures.prefix(4).joined(separator: "\n")
                let remaining = failures.count > 4 ? "\nAnd \(failures.count - 4) more." : ""
                errorMessage = "\(summary)\n\n\(details)\(remaining)\(recovery)"
            } else if usedLibraryTrash {
                noticeMessage = "Removed \(trashedFiles.count) from the library. Check Recently Deleted in Settings for PDFs kept there."
            } else {
                noticeMessage = requestedPapers.count == 1
                    ? "Moved “\(requestedPapers[0].title)” to the Trash."
                    : "Moved \(trashedFiles.count) papers to the Trash."
            }
            return trashedFiles
        } catch StorageError.organizerBusy {
            errorMessage = "Paper Organizer is working. Try deleting again after it finishes."
            return []
        } catch {
            errorMessage = error.localizedDescription
            return []
        }
    }

    func openPDF(_ paper: Paper) {
        guard let libraryURL, let url = paper.pdfURL(in: libraryURL) else {
            errorMessage = "The PDF path is invalid."
            return
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            errorMessage = "The PDF could not be found at \(paper.file)."
            return
        }
        NSWorkspace.shared.open(url)
    }

    func revealPDF(_ paper: Paper) {
        guard let libraryURL, let url = paper.pdfURL(in: libraryURL) else {
            errorMessage = "The PDF path is invalid."
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func revealStorage() {
        guard let libraryURL else {
            errorMessage = "Paper Library storage is unavailable."
            return
        }
        NSWorkspace.shared.open(libraryURL)
    }

    func openLibraryFolder() {
        guard let libraryFolder, NSWorkspace.shared.open(libraryFolder) else {
            errorMessage = "The library folder could not be opened in Finder."
            return
        }
    }

    func revealRecentlyDeleted() {
        guard let libraryURL else { return }
        let papers = LibraryLayout.papersURL(in: libraryURL).resolvingSymlinksInPath()
        let folder = PaperStorage.deletedPapersURL(in: libraryURL, nextTo: papers)
        if FileManager.default.fileExists(atPath: folder.path) {
            NSWorkspace.shared.open(folder)
        } else {
            noticeMessage = "No PDFs in Recently Deleted."
        }
    }

    func revealPapers() {
        guard let libraryURL else { return }
        NSWorkspace.shared.open(LibraryLayout.papersURL(in: libraryURL).resolvingSymlinksInPath())
    }

    func openSite(_ paper: Paper) {
        guard let url = URL(string: paper.site), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            errorMessage = "The paper site URL is invalid."
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func loadCatalog(from root: URL) throws {
        isLoading = true
        defer { isLoading = false }
        papers = try readCatalog(at: root)
    }

    private func refreshCatalogAfterOrganizerCompletion(in root: URL) {
        catalogRefreshTask?.cancel()
        catalogRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for delay in [0, 2, 5, 10] {
                if delay > 0 {
                    try? await Task.sleep(for: .seconds(delay))
                }
                guard !Task.isCancelled, self.libraryURL == root else { return }
                guard let refreshedPapers = try? self.readCatalog(at: root) else { continue }
                if refreshedPapers != self.papers {
                    self.papers = refreshedPapers
                    self.noticeMessage = "Catalog updated after paper processing completed."
                    return
                }
            }
        }
    }

    private func readCatalog(at root: URL) throws -> [Paper] {
        let url = LibraryLayout.catalogCSVURL(in: root)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [
                NSLocalizedDescriptionKey: "The app catalog could not be found.",
            ])
        }
        return try CSVCodec.decode(String(contentsOf: url, encoding: .utf8))
    }

    private func writeCatalog(_ updated: [Paper], at root: URL) throws {
        let csvURL = LibraryLayout.catalogCSVURL(in: root)
        let csv = try CSVCodec.encode(updated)
        try csv.write(to: csvURL, atomically: true, encoding: .utf8)
    }

    nonisolated private static func runAutomationSetup(
        in root: URL,
        cliPath: String,
        provider: OrganizerProvider,
        language: String
    ) -> AutomationSetupResult {
        let script = root
            .appendingPathComponent(LibraryLayout.automationDirectoryName, isDirectory: true)
            .appendingPathComponent("paper-organizer.mjs", isDirectory: false)
        guard FileManager.default.fileExists(atPath: script.path) else {
            return .failure("The app's automation files are missing. Reinstall Paper Library and try again.")
        }
        guard let node = findNodeExecutable() else {
            return .failure("Paper Organizer needs Node.js 18 or newer. Install Node.js, then click Set Up Automation again.")
        }

        let process = Process()
        process.executableURL = node
        process.arguments = [
            script.path,
            "install",
            "--root", root.path,
            "--provider", provider.rawValue,
            "--" + provider.rawValue, cliPath,
            "--language", language,
        ]
        var environment = ProcessInfo.processInfo.environment
        let commonPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        environment["PATH"] = (commonPaths + [environment["PATH"] ?? ""])
            .joined(separator: ":")
        process.environment = environment

        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self).trimmed
            guard process.terminationStatus == 0 else {
                let detail = text.split(separator: "\n")
                    .first { $0.hasPrefix("Error: ") }
                    .map { String($0.dropFirst(7)) }
                return .failure(detail ?? (text.isEmpty ? "Paper Organizer setup failed. Try again." : text))
            }
            return .success
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    nonisolated private static func runOrganizerUtility(
        _ command: String,
        in root: URL
    ) -> AutomationSetupResult {
        let script = root
            .appendingPathComponent(LibraryLayout.automationDirectoryName, isDirectory: true)
            .appendingPathComponent("paper-organizer.mjs", isDirectory: false)
        guard FileManager.default.fileExists(atPath: script.path) else {
            return .failure("The app's automation files are missing. Reinstall Paper Library and try again.")
        }
        guard let node = findNodeExecutable() else {
            return .failure("Paper Organizer needs Node.js 18 or newer. Install Node.js, then try again.")
        }

        let process = Process()
        process.executableURL = node
        process.arguments = [script.path, command, "--root", root.path]
        var environment = ProcessInfo.processInfo.environment
        let commonPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        environment["PATH"] = (commonPaths + [environment["PATH"] ?? ""])
            .joined(separator: ":")
        process.environment = environment

        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
            process.waitUntilExit()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            let text = String(decoding: data, as: UTF8.self).trimmed
            guard process.terminationStatus == 0 else {
                return .failure(text.isEmpty ? "Paper Organizer could not start." : text)
            }
            return .success
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    nonisolated private static func runLibraryCommand(
        _ data: Data,
        command: String,
        in root: URL
    ) -> LibraryInstructionResult {
        let script = root
            .appendingPathComponent(LibraryLayout.automationDirectoryName, isDirectory: true)
            .appendingPathComponent("paper-organizer.mjs", isDirectory: false)
        guard FileManager.default.fileExists(atPath: script.path) else {
            return .failure("The app's automation files are missing. Reinstall Paper Library and try again.")
        }
        guard let node = findNodeExecutable() else {
            return .failure("Paper Organizer needs Node.js 18 or newer. Install Node.js, then try again.")
        }

        let fileManager = FileManager.default
        let temporaryDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("PaperLibraryCommand-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        } catch {
            return .failure(error.localizedDescription)
        }
        defer { try? fileManager.removeItem(at: temporaryDirectory) }

        let outputURL = temporaryDirectory.appendingPathComponent("output.json")
        let errorURL = temporaryDirectory.appendingPathComponent("error.log")
        guard fileManager.createFile(atPath: outputURL.path, contents: nil),
              fileManager.createFile(atPath: errorURL.path, contents: nil)
        else { return .failure("Paper Library could not prepare the command output.") }

        do {
            let outputHandle = try FileHandle(forWritingTo: outputURL)
            let errorHandle = try FileHandle(forWritingTo: errorURL)
            defer {
                try? outputHandle.close()
                try? errorHandle.close()
            }

            let process = Process()
            process.executableURL = node
            process.arguments = [script.path, command, "--root", root.path]
            var environment = ProcessInfo.processInfo.environment
            let commonPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
            environment["PATH"] = (commonPaths + [environment["PATH"] ?? ""])
                .joined(separator: ":")
            process.environment = environment
            let input = Pipe()
            process.standardInput = input
            process.standardOutput = outputHandle
            process.standardError = errorHandle

            try process.run()
            try input.fileHandleForWriting.write(contentsOf: data)
            try input.fileHandleForWriting.close()
            process.waitUntilExit()
            try outputHandle.synchronize()
            try errorHandle.synchronize()

            guard process.terminationStatus == 0 else {
                let rawError = (try? String(contentsOf: errorURL, encoding: .utf8))?.trimmed ?? ""
                let errorLine = rawError
                    .split(separator: "\n")
                    .reversed()
                    .first { $0.hasPrefix("Error: ") }
                    .map { String($0.dropFirst("Error: ".count)) }
                let message = errorLine ?? (rawError.isEmpty
                    ? "The AI CLI could not complete the library request."
                    : String(rawError.suffix(4_000)))
                return .failure(message)
            }
            let data = try Data(contentsOf: outputURL)
            let output = try JSONDecoder().decode(LibraryInstructionOutput.self, from: data)
            return .success(output)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    nonisolated private static func findNodeExecutable() -> URL? {
        let fileManager = FileManager.default
        let userApplications = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
        let systemApplications = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let applicationNames = ["ChatGPT.app", "Codex.app"]
        let bundledNodes = [systemApplications, userApplications].flatMap { applications in
            applicationNames.map { applicationName in
                applications
                    .appendingPathComponent(applicationName, isDirectory: true)
                    .appendingPathComponent("Contents/Resources/cua_node/bin/node", isDirectory: false)
                    .path
            }
        }
        let candidates = [
            "/opt/homebrew/bin/node",
            "/usr/local/bin/node",
            "/usr/bin/node",
        ] + bundledNodes
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            for directory in path.split(separator: ":") {
                let candidate = URL(fileURLWithPath: String(directory), isDirectory: true)
                    .appendingPathComponent("node", isDirectory: false)
                if fileManager.isExecutableFile(atPath: candidate.path) { return candidate }
            }
        }
        return candidates
            .map { URL(fileURLWithPath: $0, isDirectory: false) }
            .first { fileManager.isExecutableFile(atPath: $0.path) }
    }

    nonisolated private static func inspectCLI(_ provider: OrganizerProvider) -> OrganizerCLIReadiness {
        guard let binary = findCLIExecutable(provider) else { return .missing }
        guard findNodeExecutable() != nil else { return .runtimeMissing }

        let process = cliProcess(provider, executable: binary, arguments: provider.authStatusArguments)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let timeout = DispatchWorkItem {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timeout)
            process.waitUntilExit()
            timeout.cancel()
            if process.terminationReason == .uncaughtSignal {
                return .failed("Could not check \(provider.name) CLI sign-in. Check in Terminal and try again.")
            }
            return process.terminationStatus == 0 ? .ready(path: binary.path) : .signedOut(path: binary.path)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    nonisolated private static func runCLILogin(_ provider: OrganizerProvider, at path: String) -> OrganizerCLIReadiness {
        let executable = URL(fileURLWithPath: path, isDirectory: false)
        let process = cliProcess(provider, executable: executable, arguments: provider.loginArguments)
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let message = String(decoding: data, as: UTF8.self).trimmed
                return .failed(message.isEmpty ? "\(provider.name) sign-in did not complete." : message)
            }
            return inspectCLI(provider)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    nonisolated private static func cliProcess(_ provider: OrganizerProvider, executable: URL, arguments: [String]) -> Process {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        var environment = ProcessInfo.processInfo.environment
        let paths = [executable.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        environment["PATH"] = (paths + [environment["PATH"] ?? ""]).joined(separator: ":")
        if provider == .claude { environment.removeValue(forKey: "CLAUDECODE") }
        process.environment = environment
        return process
    }

    nonisolated private static func findCLIExecutable(_ provider: OrganizerProvider) -> URL? {
        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser
        let name = provider.rawValue
        var candidates = [
            home.appendingPathComponent(".local/bin/\(name)", isDirectory: false),
            URL(fileURLWithPath: "/opt/homebrew/bin/\(name)", isDirectory: false),
            URL(fileURLWithPath: "/usr/local/bin/\(name)", isDirectory: false),
        ]
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            candidates.insert(contentsOf: path.split(separator: ":").map {
                URL(fileURLWithPath: String($0), isDirectory: true)
                    .appendingPathComponent(name, isDirectory: false)
            }, at: 0)
        }
        if let explicit = ProcessInfo.processInfo.environment["PAPER_ORGANIZER_" + name.uppercased()], explicit.hasPrefix("/") {
            candidates.insert(URL(fileURLWithPath: explicit), at: 0)
        }
        if provider == .claude {
            return candidates.first { fileManager.isExecutableFile(atPath: $0.path) }
        }
        let applicationRoots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true),
        ]
        let bundledCandidates = applicationRoots.flatMap { applications in
            ["ChatGPT.app", "Codex.app"].flatMap { applicationName in
                let contents = applications
                    .appendingPathComponent(applicationName, isDirectory: true)
                    .appendingPathComponent("Contents", isDirectory: true)
                return [
                    contents.appendingPathComponent("Resources/codex", isDirectory: false),
                    contents.appendingPathComponent("MacOS/codex", isDirectory: false),
                ]
            }
        }
        candidates.append(contentsOf: bundledCandidates)
        return candidates.first { fileManager.isExecutableFile(atPath: $0.path) }
    }
}
