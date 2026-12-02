import Foundation

enum OrganizerDefaults {
    static let model = "gpt-6.2-sol"
    static let reasoning = "low"
}

struct CodexModel: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let displayName: String
    let reasoningEfforts: [String]
    let defaultReasoningEffort: String

    func compatibleReasoning(preferred: String) -> String {
        reasoningEfforts.contains(preferred) ? preferred : defaultReasoningEffort
    }

    static func isValidID(_ value: String, provider: OrganizerProvider = .codex) -> Bool {
        let pattern = provider == .claude
            ? #"\A[A-Za-z0-9][A-Za-z0-9._:/()\[\]-]{0,199}\z"#
            : #"\A[A-Za-z0-9][A-Za-z0-9._:/-]{0,199}\z"#
        return value.range(of: pattern, options: .regularExpression) != nil
    }

    static func isValidReasoning(_ value: String) -> Bool {
        value.range(of: #"\A[a-z][a-z0-9_-]{0,31}\z"#, options: .regularExpression) != nil
    }

    static func name(for id: String) -> String {
        guard id.hasPrefix("gpt-") else { return id }
        let parts = id.dropFirst(4).split(separator: "-", maxSplits: 1)
        return "GPT-" + parts.enumerated().map { $0.offset == 0 ? String($0.element) : $0.element.capitalized }.joined(separator: " ")
    }
}

struct CodexModelCatalog: Codable, Equatable, Sendable {
    let version: Int
    let codexPath: String
    let fetchedAt: String
    let models: [CodexModel]

    private static func cachePath(for provider: OrganizerProvider) -> String {
        "Catalog/\(provider.rawValue)-models.json"
    }

    func model(withID id: String) -> CodexModel? {
        models.first { $0.id == id }
    }

    static func decode(_ data: Data, provider: OrganizerProvider = .codex) throws -> CodexModelCatalog {
        let catalog = try JSONDecoder().decode(Self.self, from: data)
        guard catalog.version == 1, !catalog.codexPath.isEmpty, !catalog.models.isEmpty,
              Set(catalog.models.map(\.id)).count == catalog.models.count,
              catalog.models.allSatisfy({ model in
                  CodexModel.isValidID(model.id, provider: provider) && !model.displayName.isEmpty
                      && model.reasoningEfforts.allSatisfy(CodexModel.isValidReasoning)
                      && (model.reasoningEfforts.contains(model.defaultReasoningEffort)
                          || provider == .claude && model.defaultReasoningEffort.isEmpty)
              })
        else { throw CocoaError(.fileReadCorruptFile) }
        return catalog
    }

    static func read(from root: URL, provider: OrganizerProvider = .codex) -> CodexModelCatalog? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(cachePath(for: provider))) else { return nil }
        return try? decode(data, provider: provider)
    }

    func save(in root: URL, provider: OrganizerProvider = .codex) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: root.appendingPathComponent(Self.cachePath(for: provider)), options: .atomic)
    }
}
