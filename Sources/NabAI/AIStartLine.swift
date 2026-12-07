import Foundation

/// The AI line at the foot of the first-run page (S-16). It says what is true: nothing chosen yet, a CLI that is
/// missing or signed out, a setup that cannot answer, or ready. It is built from what was saved and what the CLI's own
/// checks found, never from the default settings alone.
public enum AIStartLine: Equatable, Sendable {
    case choose
    case checking(String)
    case notInstalled(String)
    case signedOut(String)
    case problem(String)
    case ready(provider: String, model: String)

    /// `cli` is the result of `CLIStatus.check` for a CLI provider; nil until it came back.
    public static func make(saved: Bool, settings: AISettings, problem: String?, cli: CLIState?) -> AIStartLine {
        guard saved else { return .choose }
        let name = settings.kind.shortTitle
        if settings.kind.isCLI {
            switch cli ?? .checking {
            case .checking: return .checking(name)
            case .notInstalled: return .notInstalled(name)
            case .signedOut: return .signedOut(name)
            case .ready: break
            }
        }
        if let problem { return .problem(problem) }
        return .ready(provider: name, model: settings.model)
    }

    public var text: String {
        switch self {
        case .choose: "Choose an AI"
        case .checking(let name): "Looking for \(name)…"
        case .notInstalled(let name): "\(name) is not installed"
        case .signedOut(let name): "\(name) is not signed in"
        case .problem(let problem): "AI not set up · \(problem)"
        case .ready(let provider, let model):
            model.isEmpty ? "AI ready · \(provider)" : "AI ready · \(provider) · \(ModelNames.display(model))"
        }
    }

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}
