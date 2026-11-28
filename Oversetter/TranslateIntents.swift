import AppIntents
import Foundation

// Siri og Snarveier.
//
// «Hei Siri, oversett med Oversetter»          → Siri spør om teksten og svarer med oversettelsen.
// «Hei Siri, snakk bengali med Oversetter»      → åpner appen og begynner å lytte med en gang.
//
// Begge vises også i Snarveier-appen, der de kan kombineres med f.eks. «Dikter tekst» og «Les opp tekst».

extension Language: AppEnum {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Language" }

    static var caseDisplayRepresentations: [Language: DisplayRepresentation] {
        [
            .norwegian: "Norwegian",
            .bengali: "Bengali",
            .hindi: "Hindi",
            .urdu: "Urdu",
            .persian: "Persian",
            .danish: "Danish",
            .swedish: "Swedish",
            .german: "German",
            .french: "French",
            .spanish: "Spanish",
            .english: "English",
        ]
    }
}

/// Oversetter en tekst uten å åpne appen.
struct TranslateTextIntent: AppIntent {
    static var title: LocalizedStringResource = "Translate Text"
    static var description = IntentDescription("Translates text on the phone with NLLB, fully offline.")

    @Parameter(title: "Text", requestValueDialog: "What do you want to translate?")
    var text: String

    @Parameter(title: "From", default: .norwegian)
    var source: Language

    @Parameter(title: "To", default: .bengali)
    var target: Language

    static var parameterSummary: some ParameterSummary {
        Summary("Translate \(\.$text) from \(\.$source) to \(\.$target)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let result = try await Shared.translator.translate(text, from: source, to: target)
        return .result(value: result, dialog: "\(result)")
    }
}

/// Åpner appen og starter opptak med valgt språkpar.
struct ListenIntent: AppIntent {
    static var title: LocalizedStringResource = "Speak and Translate"
    static var description = IntentDescription("Opens Oversetter and starts listening.")
    static var openAppWhenRun = true

    @Parameter(title: "From", default: .norwegian)
    var source: Language

    @Parameter(title: "To", default: .bengali)
    var target: Language

    @MainActor
    func perform() async throws -> some IntentResult {
        PendingListenRequest.shared.request(source: source, target: target)
        return .result()
    }
}

/// Holder på en «begynn å lytte»-forespørsel fra Siri til appen er klar.
@MainActor
final class PendingListenRequest {
    static let shared = PendingListenRequest()
    private(set) var pending: (source: Language, target: Language)?

    func request(source: Language, target: Language) {
        pending = (source, target)
        NotificationCenter.default.post(name: .listenRequested, object: nil)
    }

    func take() -> (source: Language, target: Language)? {
        defer { pending = nil }
        return pending
    }
}

extension Notification.Name {
    static let listenRequested = Notification.Name("ListenRequested")
}

struct OversetterShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: TranslateTextIntent(),
            phrases: [
                "Translate with \(.applicationName)",
                "Translate to \(\.$target) with \(.applicationName)",
            ],
            shortTitle: "Translate Text",
            systemImageName: "character.bubble"
        )
        AppShortcut(
            intent: ListenIntent(),
            phrases: [
                "Speak \(\.$target) with \(.applicationName)",
                "Start \(.applicationName)",
            ],
            shortTitle: "Speak and Translate",
            systemImageName: "mic.fill"
        )
    }
}
