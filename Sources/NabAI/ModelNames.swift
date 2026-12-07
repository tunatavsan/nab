import Foundation

/// Readable model names for chips and chat footers.
public enum ModelNames {
    /// A Claude id reads as family and version ("Sonnet 5.5"), a Claude family as its name ("Opus"); other ids come
    /// back as they are.
    public static func display(_ id: String) -> String {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if ModelCatalog.seed.contains(id) { return ModelCatalog.title(ofFamily: id) }
        guard id.hasPrefix("claude-") else { return id }
        var words: [String] = []
        var numbers: [String] = []
        for part in id.dropFirst("claude-".count).split(separator: "-") {
            if part.allSatisfy(\.isNumber) {
                // A trailing date (20250514) is not a version.
                if part.count < 8 { numbers.append(String(part)) }
            } else {
                words.append(part.prefix(1).uppercased() + part.dropFirst())
            }
        }
        guard !words.isEmpty else { return id }
        return (words + (numbers.isEmpty ? [] : [numbers.joined(separator: ".")])).joined(separator: " ")
    }

    /// The models the picker offers for a provider before a list arrives: the Claude families, or nothing.
    public static func choices(for kind: ProviderKind) -> [String] {
        kind.suggestedModels
    }
}
