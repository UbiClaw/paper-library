import CryptoKit
import Darwin
import Foundation
import PDFKit

/// Keep user PDFs visible while preserving the catalog's Papers/... paths.
/// The private Papers entry is a link, not a second copy of the user's PDFs.
enum PaperStorage {
    static func defaultPapersURL(fileManager: FileManager = .default) throws -> URL {
        let documents = try fileManager.url(
            for: .documentDirectory, in: .userDomainMask,
            appropriateFor: nil, create: false
        )
        return documents.appendingPathComponent("Paper Library/Papers", isDirectory: true)
    }

    @discardableResult
    static func prepare(
        in root: URL,
        at destination: URL,
        lockDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) throws -> Bool {
        let source = LibraryLayout.papersURL(in: root)
        let attributes = try fileManager.attributesOfItem(atPath: source.path)
        if attributes[.type] as? FileAttributeType == .typeSymbolicLink {
            let link = try fileManager.destinationOfSymbolicLink(atPath: source.path)
            let target = URL(fileURLWithPath: link, relativeTo: root).resolvingSymlinksInPath()
            do {
                guard try target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                    throw StorageError.missingPDFDirectory(target.path)
                }
            } catch let error as NSError where error.domain == NSCocoaErrorDomain
                && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                throw StorageError.missingPDFDirectory(target.path)
            }
            let lock = try lockDirectory ?? organizerLockDirectory(in: root, fileManager: fileManager)
            do {
                try acquireLock(at: lock, fileManager: fileManager)
            } catch StorageError.organizerBusy {
                // An existing library stays readable while the organizer is writing.
                return false
            }
            defer { try? fileManager.removeItem(at: lock) }
            try recoverCatalog(in: root, from: target, fileManager: fileManager)
            return false
        }
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            throw StorageError.invalidPDFDirectory
        }

        let target = destination.standardizedFileURL
        guard !target.path.hasPrefix(root.standardizedFileURL.path + "/") else {
            throw StorageError.invalidPDFDirectory
        }
        let lock = try lockDirectory ?? organizerLockDirectory(in: root, fileManager: fileManager)
        try acquireLock(at: lock, fileManager: fileManager)
        defer { try? fileManager.removeItem(at: lock) }

        let sourceContents = try fileManager.contentsOfDirectory(atPath: source.path)
        let targetExists = fileManager.fileExists(atPath: target.path)
        if targetExists {
            let values = try target.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true, sourceContents.isEmpty else {
                throw StorageError.destinationConflict(target.path)
            }
            // Reattach an existing Documents shelf, including one whose local
            // catalog was lost. Write its catalog before linking so a retry can
            // recover if the process exits between these operations.
            try recoverCatalog(in: root, from: target, requireExistingFiles: true, fileManager: fileManager)
            try fileManager.removeItem(at: source) // Verified empty directory.
        } else {
            try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.moveItem(at: source, to: target)
        }

        do {
            try fileManager.createSymbolicLink(at: source, withDestinationURL: target)
            guard source.resolvingSymlinksInPath().standardizedFileURL == target.resolvingSymlinksInPath().standardizedFileURL else {
                throw StorageError.invalidPDFDirectory
            }
        } catch {
            // Remove only a link we just created, then restore the original
            // directory. Never delete the target or merge/overwrite PDFs.
            if (try? fileManager.attributesOfItem(atPath: source.path)[.type] as? FileAttributeType) == .typeSymbolicLink {
                try? fileManager.removeItem(at: source)
            }
            if !targetExists {
                try? fileManager.moveItem(at: target, to: source)
            } else {
                try? fileManager.createDirectory(at: source, withIntermediateDirectories: false)
            }
            throw error
        }
        return true
    }

    static func recoverCatalog(
        in root: URL,
        from directory: URL,
        requireExistingFiles: Bool = false,
        fileManager: FileManager
    ) throws {
        let catalogURL = LibraryLayout.catalogCSVURL(in: root)
        var papers = try CSVCodec.decode(String(contentsOf: catalogURL, encoding: .utf8))
        let originalCount = papers.count
        let directory = directory.standardizedFileURL.resolvingSymlinksInPath()
        if requireExistingFiles {
            for paper in papers {
                let relative = paper.file.split(separator: "/").dropFirst().joined(separator: "/")
                let candidate = directory.appendingPathComponent(relative).resolvingSymlinksInPath()
                guard candidate.path.hasPrefix(directory.path + "/"),
                      (try? candidate.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                    throw StorageError.destinationConflict(directory.path)
                }
            }
        }
        let knownFiles = Set(papers.map(\.file))
        var enumerationError: Error?
        guard let entries = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .creationDateKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, error in enumerationError = error; return false }
        ) else { throw enumerationError ?? StorageError.missingPDFDirectory(directory.path) }
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        for case let url as URL in entries {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .creationDateKey])
            guard values.isSymbolicLink != true else {
                continue
            }
            guard values.isRegularFile == true, url.pathExtension.lowercased() == "pdf",
                  url.resolvingSymlinksInPath().path.hasPrefix(directory.path + "/") else { continue }
            let relative = String(url.resolvingSymlinksInPath().path.dropFirst(directory.path.count + 1))
            let file = "Papers/" + relative
            guard !knownFiles.contains(file) else { continue }
            let components = relative.split(separator: "/").map(String.init)
            guard [2, 3].contains(components.count) else { continue }
            var attributes = stat()
            let metadata = lstat(url.path, &attributes) == 0
                ? recoveryMetadata(at: url, fileFlags: attributes.st_flags) : nil
            let title = (metadata?[PDFDocumentAttribute.titleAttribute] as? String)?.cleanedCell ?? ""
            let titleFromFilename = url.deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: #"\s*[:：;]\s*"#, with: ": ", options: .regularExpression)
                .trimmed
            papers.append(Paper(
                category: components[0], subcategory: components.count == 3 ? components[1] : "",
                venue: "", year: "", track: "", workshop: "", presentation: "",
                title: title.isEmpty ? titleFromFilename : title,
                authors: (metadata?[PDFDocumentAttribute.authorAttribute] as? String)?.cleanedCell ?? "",
                affiliation: "", summary: "", novelty: "", site: "",
                addedAt: dateFormatter.string(from: values.creationDate ?? Date()), file: file
            ))
        }
        if let enumerationError { throw enumerationError }
        guard papers.count != originalCount else { return }
        // Preserve existing rows and their user-edited metadata in their original order.
        let recovered = papers[originalCount...].sorted { $0.file < $1.file }
        papers.replaceSubrange(originalCount..., with: recovered)
        try CSVCodec.encode(papers).write(to: catalogURL, atomically: true, encoding: .utf8)
    }

    static func recoveryMetadata(at url: URL, fileFlags: UInt32) -> [AnyHashable: Any]? {
        // iCloud placeholders must not block opening the library while downloading.
        guard fileFlags & UInt32(SF_DATALESS) == 0 else { return nil }
        return PDFDocument(url: url)?.documentAttributes
    }

    static func requestSpotlightImport(at url: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdimport")
        process.arguments = ["-i", url.resolvingSymlinksInPath().path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    static func withOrganizerLock<T>(in root: URL, _ operation: () throws -> T) throws -> T {
        let fileManager = FileManager.default
        let lock = try organizerLockDirectory(in: root, fileManager: fileManager)
        try acquireLock(at: lock, fileManager: fileManager)
        defer { try? fileManager.removeItem(at: lock) }
        return try operation()
    }

    static func copyOrganizerConfiguration(from source: URL, to destination: URL, fileManager: FileManager) throws {
        let previous = try organizerLockDirectory(in: source, fileManager: fileManager).deletingLastPathComponent()
        let next = try organizerLockDirectory(in: destination, fileManager: fileManager).deletingLastPathComponent()
        try fileManager.createDirectory(at: next, withIntermediateDirectories: true)
        for name in ["install.json", "ignored-pdfs.json"] {
            let input = previous.appendingPathComponent(name)
            let output = next.appendingPathComponent(name)
            if fileManager.fileExists(atPath: input.path), !fileManager.fileExists(atPath: output.path) {
                try Data(contentsOf: input).write(to: output, options: .atomic)
            }
        }
    }

    static func deletedPapersURL(in root: URL, nextTo papers: URL) -> URL {
        if root.lastPathComponent == LibraryLayout.metadataDirectoryName {
            return root.appendingPathComponent("Recently Deleted", isDirectory: true)
        }
        return papers.deletingLastPathComponent().appendingPathComponent(".paper-library-trash", isDirectory: true)
    }

    static func trashPDF(
        at source: URL, recoveryFolder: URL, fileManager: FileManager = .default,
        systemTrash: ((URL) throws -> URL?)? = nil
    ) throws -> (url: URL?, isLibraryTrash: Bool) {
        do {
            if let systemTrash { return (try systemTrash(source), false) }
            var resultingURL: NSURL?
            try fileManager.trashItem(at: source, resultingItemURL: &resultingURL)
            return (resultingURL as URL?, false)
        } catch {
            let trash = recoveryFolder
            try fileManager.createDirectory(at: trash, withIntermediateDirectories: true)
            guard try trash.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]).isDirectory == true,
                  trash.resolvingSymlinksInPath() == trash.standardizedFileURL
            else { throw StorageError.invalidPDFDirectory }
            let batch = trash.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fileManager.createDirectory(at: batch, withIntermediateDirectories: false)
            let target = batch.appendingPathComponent(source.lastPathComponent)
            do {
                try fileManager.moveItem(at: source, to: target)
                return (target, true)
            } catch {
                try? fileManager.removeItem(at: batch)
                throw error
            }
        }
    }

    static func hasPendingOrganizerRequest(in root: URL) -> Bool {
        let fileManager = FileManager.default
        guard let lock = try? organizerLockDirectory(in: root, fileManager: fileManager) else { return false }
        return fileManager.fileExists(atPath: lock.deletingLastPathComponent().appendingPathComponent("on-demand-trigger").path)
    }

    private static func organizerLockDirectory(in root: URL, fileManager: FileManager) throws -> URL {
        // Matches platformPaths in paper-organizer.mjs.
        if root.lastPathComponent == LibraryLayout.metadataDirectoryName {
            return root.appendingPathComponent("Organizer/on-demand-worker.lock", isDirectory: true)
        }
        let digest = SHA256.hash(data: Data(root.standardizedFileURL.path.utf8))
        let id = digest.map { String(format: "%02x", $0) }.joined().prefix(12)
        let support = try fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return support.appendingPathComponent("PaperOrganizer/\(id)/on-demand-worker.lock", isDirectory: true)
    }

    private static func acquireLock(at lock: URL, fileManager: FileManager) throws {
        try fileManager.createDirectory(at: lock.deletingLastPathComponent(), withIntermediateDirectories: true)
        for _ in 0..<2 {
            if mkdir(lock.path, 0o700) == 0 {
                do {
                    let owner = try JSONSerialization.data(withJSONObject: ["pid": ProcessInfo.processInfo.processIdentifier])
                    try owner.write(to: lock.appendingPathComponent("owner.json"), options: .atomic)
                    return
                } catch {
                    try? fileManager.removeItem(at: lock)
                    throw error
                }
            }
            guard errno == EEXIST else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            let ownerData = try? Data(contentsOf: lock.appendingPathComponent("owner.json"))
            let owner = ownerData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let pid = (owner?["pid"] as? NSNumber)?.int32Value
            if let pid, pid > 0, kill(pid, 0) == 0 || errno == EPERM { throw StorageError.organizerBusy }
            let modified = try fileManager.attributesOfItem(atPath: lock.path)[.modificationDate] as? Date
            if owner == nil, let modified, Date().timeIntervalSince(modified) < 30 { throw StorageError.organizerBusy }
            try fileManager.removeItem(at: lock)
        }
        throw StorageError.organizerBusy
    }
}

enum StorageError: LocalizedError {
    case organizerBusy
    case documentsAccessDenied
    case destinationConflict(String)
    case missingPDFDirectory(String)
    case invalidPDFDirectory

    var errorDescription: String? {
        switch self {
        case .organizerBusy:
            "Paper Organizer is still working. Try again after it finishes."
        case .documentsAccessDenied:
            "Allow Paper Library to access Documents in System Settings → Privacy & Security → Files and Folders."
        case .destinationConflict(let path):
            "The PDF folder at \(path) already exists. No PDFs were overwritten or merged. Move that folder elsewhere, then reopen Paper Library."
        case .missingPDFDirectory(let path):
            "The PDF folder is unavailable at \(path). Restore the folder, then reopen Paper Library."
        case .invalidPDFDirectory:
            "The PDF storage path is not a valid folder."
        }
    }
}
