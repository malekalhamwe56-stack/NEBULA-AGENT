import Foundation

/// Who runs the phone.
enum Brain: String, CaseIterable, Sendable {
    /// Skydive is one OpenAI model that listens, watches and acts. `mix` is a
    /// speech service and a vision model of the owner's choice, both paid from
    /// their OpenRouter account. `phone` is a small model on this iPhone with
    /// Apple's own speech recognition. Nothing leaves the phone. `claude` listens
    /// the same way and asks Claude for the steps, with the owner's own API key.
    case skydive, claude, mix, phone
    private static let slot = "brain"
    static var chosen: Self {
        get { UserDefaults.standard.string(forKey: slot).flatMap(Self.init) ?? first }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: slot) }
    }
    /// Before anyone chose: the AI on this iPhone where it fits, which is free and needs no account.
    static var first: Self { ProcessInfo.processInfo.physicalMemory > 7_000_000_000 ? .phone : .skydive }
    var routed: Bool { self == .mix }
    /// Mobile Dive takes the steps itself, instead of Skydive.
    var own: Bool { self != .skydive }
    /// What the app calls it in a sentence or on a button.
    var name: String { own ? "Screen Control" : "Skydive" }
    /// What a call needs first: an account, or the model made ready.
    var account: String {
        switch self {
        case .skydive: "ChatGPT"
        case .claude: "Claude"
        case .mix: "OpenRouter"
        case .phone: "the AI on this iPhone"
        }
    }
    var missing: String { self == .phone ? "Get the AI ready" : "Connect \(account)" }
    /// Who is on the line, and whom that can't be reached without.
    var service: String { self == .mix ? "OpenRouter" : self == .claude ? "Claude" : "Skydive" }
    var company: String { self == .skydive ? "OpenAI" : service }
    /// Its owner signs in on a web page. A key for Claude is pasted.
    var signsIn: Bool { self == .skydive || self == .mix }
    var title: String {
        switch self {
        case .skydive: "Skydive"
        case .claude: "Claude"
        case .mix: "OpenRouter"
        case .phone: "Local"
        }
    }
}
