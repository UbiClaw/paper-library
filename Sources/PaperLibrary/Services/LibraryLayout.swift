import Foundation

enum LibraryLayout {
    static let rootDirectoryName = "Paper Library"
    static let waitingDirectoryName = "Waiting"
    static let papersDirectoryName = "Papers"
    static let catalogDirectoryName = "Catalog"
    static let automationDirectoryName = "Automation"
    static let locationBookmarkKey = "libraryFolderBookmark"
    static let metadataDirectoryName = ".paper-library"

    static func savedFolder(in defaults: UserDefaults = .standard) throws -> URL? {
        guard let bookmark = defaults.data(forKey: locationBookmarkKey) else { return nil }
        var stale = false
        let folder = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil,
                             bookmarkDataIsStale: &stale)
        if stale {
            defaults.set(try folder.bookmarkData(options: .minimalBookmark), forKey: locationBookmarkKey)
        }
        return folder
    }

    static func openFolder(_ folder: URL, fileManager: FileManager = .default) throws -> URL {
        let root = folder.appendingPathComponent(metadataDirectoryName, isDirectory: true)
        let papers = papersURL(in: folder)
        guard fileManager.fileExists(atPath: catalogCSVURL(in: root).path),
              root.resolvingSymlinksInPath().path == root.path,
              papers.resolvingSymlinksInPath().path == papers.path,
              papersURL(in: root).resolvingSymlinksInPath().path == papers.path
        else { throw StorageError.missingPDFDirectory(papers.path) }
        try checkWritable(folder, fileManager: fileManager)
        try checkWritable(papers, fileManager: fileManager)
        try checkWritable(catalogURL(in: root), fileManager: fileManager)
        return try prepareLibrary(at: root, fileManager: fileManager)
    }

    static func selectFolder(_ chosen: URL, copying source: URL?, fileManager: FileManager = .default) throws -> URL {
        let folder = chosen.standardizedFileURL.resolvingSymlinksInPath()
        try checkWritable(folder, fileManager: fileManager)
        let root = folder.appendingPathComponent(metadataDirectoryName, isDirectory: true)
        if fileManager.fileExists(atPath: catalogCSVURL(in: root).path) {
            return try openFolder(folder, fileManager: fileManager)
        }
        let papers = papersURL(in: folder)
        let sourcePapers = source.map { papersURL(in: $0).resolvingSymlinksInPath() }
        let reusePapers = sourcePapers?.path == papers.path
        for existing in [source?.resolvingSymlinksInPath(), sourcePapers].compactMap({ $0 }) {
            guard folder.path != existing.path, !folder.path.hasPrefix(existing.path + "/"),
                  !existing.path.hasPrefix(root.path + "/"),
                  reusePapers || !existing.path.hasPrefix(papers.path + "/")
            else { throw StorageError.destinationConflict(folder.path) }
        }
        guard !fileManager.fileExists(atPath: root.path),
              reusePapers || !fileManager.fileExists(atPath: papers.path)
        else { throw StorageError.destinationConflict(folder.path) }

        let staging = folder.appendingPathComponent(".paper-library-setup-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: staging) }
        let stagedRoot = staging.appendingPathComponent(metadataDirectoryName, isDirectory: true)
        let stagedPapers = papersURL(in: staging)
        try fileManager.createDirectory(at: stagedRoot, withIntermediateDirectories: false)

        func populate() throws {
            if let source {
                for name in [catalogDirectoryName, waitingDirectoryName] {
                    try fileManager.copyItem(at: source.appendingPathComponent(name), to: stagedRoot.appendingPathComponent(name))
                }
                if let sourcePapers, !reusePapers {
                    try fileManager.copyItem(at: sourcePapers, to: stagedPapers)
                }
                _ = try CSVCodec.decode(String(contentsOf: catalogCSVURL(in: stagedRoot), encoding: .utf8))
            } else {
                try fileManager.createDirectory(at: stagedPapers, withIntermediateDirectories: false)
            }
            _ = try prepareLibrary(at: stagedRoot, fileManager: fileManager)
            let placeholder = papersURL(in: stagedRoot)
            try fileManager.removeItem(at: placeholder) // The new, empty staging directory.
            try fileManager.createSymbolicLink(atPath: placeholder.path, withDestinationPath: "../Papers")
            if let source, let sourcePapers {
                try PaperStorage.copyOrganizerConfiguration(from: source, to: stagedRoot, fileManager: fileManager)
                let oldRecovery = PaperStorage.deletedPapersURL(in: source, nextTo: sourcePapers)
                if fileManager.fileExists(atPath: oldRecovery.path) {
                    try fileManager.copyItem(at: oldRecovery, to: stagedRoot.appendingPathComponent("Recently Deleted"))
                }
            }
            if !reusePapers { try fileManager.moveItem(at: stagedPapers, to: papers) }
            do {
                try fileManager.moveItem(at: stagedRoot, to: root)
            } catch {
                if !reusePapers { try? fileManager.moveItem(at: papers, to: stagedPapers) }
                throw error
            }
        }

        if let source {
            try PaperStorage.withOrganizerLock(in: source) { try populate() }
        } else {
            try populate()
        }
        return root
    }

    private static func checkWritable(_ directory: URL, fileManager: FileManager) throws {
        let probe = directory.appendingPathComponent(".paper-library-access-\(UUID().uuidString)")
        try Data().write(to: probe, options: .withoutOverwriting)
        try fileManager.removeItem(at: probe)
    }

    static func managedRoot(fileManager: FileManager = .default) throws -> URL {
        guard let applicationSupport = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            throw CocoaError(.fileNoSuchFile, userInfo: [
                NSLocalizedDescriptionKey: "The Application Support folder is unavailable.",
            ])
        }
        return applicationSupport.appendingPathComponent(rootDirectoryName, isDirectory: true)
    }

    static func waitingURL(in root: URL) -> URL {
        root.appendingPathComponent(waitingDirectoryName, isDirectory: true)
    }

    static func papersURL(in root: URL) -> URL {
        root.appendingPathComponent(papersDirectoryName, isDirectory: true)
    }

    static func catalogURL(in root: URL) -> URL {
        root.appendingPathComponent(catalogDirectoryName, isDirectory: true)
    }

    static func catalogCSVURL(in root: URL) -> URL {
        catalogURL(in: root).appendingPathComponent("papers.csv", isDirectory: false)
    }

    /// Inspect only app-owned storage; do not touch Documents before explaining access.
    static func hasExistingCatalog(fileManager: FileManager = .default) -> Bool {
        guard let root = try? managedRoot(fileManager: fileManager) else { return false }
        return fileManager.fileExists(atPath: catalogCSVURL(in: root).path)
    }

    static func prepareManagedLibrary(
        bundle: Bundle = .main,
        fileManager: FileManager = .default
    ) throws -> URL {
        let root = try managedRoot(fileManager: fileManager)
        _ = try prepareLibrary(at: root, bundle: bundle, fileManager: fileManager)
        do {
            let destination = try PaperStorage.defaultPapersURL(fileManager: fileManager)
            if try PaperStorage.prepare(in: root, at: destination, fileManager: fileManager) {
                PaperStorage.requestSpotlightImport(at: destination)
            }
        } catch where isPermissionError(error) {
            throw StorageError.documentsAccessDenied
        }
        return root
    }

    static func isPermissionError(_ error: Error) -> Bool {
        let failure = error as NSError
        switch failure.domain {
        case NSCocoaErrorDomain:
            return [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(failure.code)
                || (failure.userInfo[NSUnderlyingErrorKey] as? Error).map(isPermissionError) == true
        case NSPOSIXErrorDomain:
            return [Int(EACCES), Int(EPERM)].contains(failure.code)
        default:
            return false
        }
    }

    static func prepareLibrary(
        at root: URL,
        bundle: Bundle = .main,
        fileManager: FileManager = .default
    ) throws -> URL {
        for directory in [
            root,
            waitingURL(in: root),
            papersURL(in: root),
            catalogURL(in: root),
            root.appendingPathComponent(automationDirectoryName, isDirectory: true),
        ] {
            if fileManager.fileExists(atPath: directory.path) { continue }
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: nil
            )
        }

        let csvURL = catalogCSVURL(in: root)
        if !fileManager.fileExists(atPath: csvURL.path) {
            try (CSVCodec.headers.joined(separator: ",") + "\n")
                .write(to: csvURL, atomically: true, encoding: .utf8)
        }

        try installBundledResources(into: root, bundle: bundle, fileManager: fileManager)
        return root
    }

    private static func installBundledResources(
        into root: URL,
        bundle: Bundle,
        fileManager: FileManager
    ) throws {
        guard let seedRoot = bundle.resourceURL?
            .appendingPathComponent("LibrarySeed", isDirectory: true),
              fileManager.fileExists(atPath: seedRoot.path)
        else { return }

        let relativeFiles = [
            "Automation/PAPER_LIBRARY_EDITOR.md",
            "Automation/PAPER_ORGANIZER.md",
            "Automation/library-command-schema.json",
            "Automation/paper-summary-schema.json",
            "Automation/PAPER_SUMMARY.md",
            "Automation/arxiv-figures.mjs",
            "Automation/paper-organizer.mjs",
            "Automation/codex-models.mjs",
            "Automation/claude-cli.mjs",
        ]
        for relativePath in relativeFiles {
            let source = seedRoot.appendingPathComponent(relativePath, isDirectory: false)
            guard fileManager.fileExists(atPath: source.path) else {
                throw CocoaError(.fileNoSuchFile, userInfo: [
                    NSLocalizedDescriptionKey: "The app is missing the bundled resource \(relativePath).",
                ])
            }
            let destination = root.appendingPathComponent(relativePath, isDirectory: false)
            let data = try Data(contentsOf: source)
            try data.write(to: destination, options: .atomic)
        }
    }
}


enum LibraryPrompt: String, CaseIterable, Identifiable {
    case summary, organizer, editor

    var id: Self { self }

    var title: String {
        switch self {
        case .summary: "Summarize"
        case .organizer: "Organize PDFs"
        case .editor: "Edit Library"
        }
    }

    private var defaultFilename: String {
        switch self {
        case .summary: "PAPER_SUMMARY.md"
        case .organizer: "PAPER_ORGANIZER.md"
        case .editor: "PAPER_LIBRARY_EDITOR.md"
        }
    }

    static let maxLength = 20_000

    static func defaults(bundle: Bundle = .main) throws -> [Self: String] {
        guard let directory = bundle.resourceURL?.appendingPathComponent("LibrarySeed/Automation") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try Dictionary(uniqueKeysWithValues: allCases.map { kind in
            (kind, try String(contentsOf: directory.appendingPathComponent(kind.defaultFilename), encoding: .utf8).trimmed)
        })
    }

    static func load(in library: URL, defaults: [Self: String]) throws -> [Self: String] {
        do {
            let data = try Data(contentsOf: overridesURL(in: library))
            let stored = try JSONDecoder().decode([String: String].self, from: data)
            return defaults.merging(Dictionary(uniqueKeysWithValues: allCases.compactMap { kind in
                stored[kind.rawValue].map { (kind, $0) }
            })) { _, choice in choice }
        } catch CocoaError.fileReadNoSuchFile {
            return defaults
        }
    }

    static func save(_ prompts: [Self: String], defaults: [Self: String], in library: URL) throws {
        var overrides: [String: String] = [:]
        for kind in allCases {
            guard let prompt = prompts[kind]?.trimmed, !prompt.isEmpty, prompt.utf16.count <= maxLength,
                  !prompt.contains("\0") else {
                throw CocoaError(.fileWriteUnknown, userInfo: [
                    NSLocalizedDescriptionKey: "Each prompt must be 1 to 20,000 characters."
                ])
            }
            if prompt != defaults[kind] { overrides[kind.rawValue] = prompt }
        }
        let url = overridesURL(in: library)
        if overrides.isEmpty {
            do { try FileManager.default.removeItem(at: url) }
            catch CocoaError.fileNoSuchFile {}
        } else {
            try JSONEncoder().encode(overrides).write(to: url, options: .atomic)
        }
    }

    private static func overridesURL(in library: URL) -> URL {
        LibraryLayout.catalogURL(in: library).appendingPathComponent("prompt-overrides.json")
    }
}
