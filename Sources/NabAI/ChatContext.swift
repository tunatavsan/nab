import NabCore

public enum ChatContext {
    /// The videos as the model sees them: the same pack the user copies, minus earlier summaries
    /// (the conversation already carries them). Each video keeps the number it has in its chat (`PackNumbering`).
    public static func pack(_ captures: [(number: Int, capture: Capture)]) -> String {
        ContextPack.render(
            numbered: captures.map {
                var capture = $0.capture
                capture.aiSummary = nil
                capture.aiModel = nil
                return (number: $0.number, capture: capture)
            })
    }
}
