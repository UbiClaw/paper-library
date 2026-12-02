import Darwin
import Foundation

enum CodexCLIResult<Value: Sendable>: Sendable {
    case success(Value)
    case failure(String)
}

struct CodexCLIUpdate: Decodable, Sendable {
    let current: String
    let latest: String
}

struct CodexCLIInstallation: Decodable, Sendable {
    let version: String
}

enum CodexModelService {
    static func fetch(in root: URL, node: URL, provider: OrganizerProvider) -> CodexCLIResult<CodexModelCatalog> {
        run("models", in: root, node: node, provider: provider, timeout: 35,
            failure: "Could not refresh \(provider.name) models. Check the CLI setup and try again.") {
            try CodexModelCatalog.decode($0, provider: provider)
        }
    }

    static func checkUpdate(in root: URL, node: URL, provider: OrganizerProvider) -> CodexCLIUpdate? {
        let result = run("check-cli-update", in: root, node: node, provider: provider, timeout: 40,
                         failure: "Could not check for a \(provider.name) CLI update.") {
            try JSONDecoder().decode(CodexCLIUpdate?.self, from: $0)
        }
        if case .success(let update) = result { return update }
        return nil
    }

    static func update(in root: URL, node: URL, provider: OrganizerProvider) -> CodexCLIResult<CodexCLIInstallation> {
        run("update-cli", in: root, node: node, provider: provider, timeout: 220,
            failure: "Could not update \(provider.name) CLI. Run \(provider.rawValue) update in Terminal, then refresh the model list.") {
            try JSONDecoder().decode(CodexCLIInstallation.self, from: $0)
        }
    }

    // The helper uses the same configured CLI as the organizer. Run off the main actor.
    private static func run<Value: Sendable>(
        _ command: String, in root: URL, node: URL, provider: OrganizerProvider, timeout: TimeInterval,
        failure: String, decode: (Data) throws -> Value
    ) -> CodexCLIResult<Value> {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("PaperLibraryCodex-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: temporary) }
            let outputURL = temporary.appendingPathComponent("output.json")
            let errorURL = temporary.appendingPathComponent("error.txt")
            FileManager.default.createFile(atPath: outputURL.path, contents: nil)
            FileManager.default.createFile(atPath: errorURL.path, contents: nil)
            let output = try FileHandle(forWritingTo: outputURL)
            let errors = try FileHandle(forWritingTo: errorURL)
            defer { try? output.close(); try? errors.close() }

            let process = Process()
            process.executableURL = node
            process.arguments = [
                root.appendingPathComponent("Automation/paper-organizer.mjs").path,
                command, "--root", root.path, "--provider", provider.rawValue,
            ]
            process.currentDirectoryURL = root
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = errors
            try process.run()
            let watchdog = DispatchWorkItem {
                guard process.isRunning else { return }
                process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
            process.waitUntilExit()
            watchdog.cancel()

            guard process.terminationStatus == 0 else {
                let diagnostic = (try? String(contentsOf: errorURL, encoding: .utf8)) ?? ""
                let message = diagnostic.split(separator: "\n")
                    .last { $0.hasPrefix("Error: ") }
                    .map { String($0.dropFirst(7)) }
                return .failure(message ?? failure)
            }
            let data = try Data(contentsOf: outputURL)
            return .success(try decode(data))
        } catch {
            return .failure(failure)
        }
    }
}
