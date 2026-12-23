import Foundation
import Speech

/// Teaches Apple's recogniser the made-up name "Aternis": how people say it, and the words it is mixed up with.
/// Without it the recogniser writes "attorney" or "add this" for the name, or leaves it out (ADR 0045).
///
/// The sounds are Apple's phonemes for American English, so other languages listen without the model.
enum WakePhraseModel {
    static let locale = "en-US"

    /// The ways people say the name: "uh-TUR-nis" first, then other vowels, another stress, a soft "t" and swallowed sounds.
    static let pronunciations = [
        "@ t \"@r n I s", "@ t \"@r n @ s", "\"{ t @r n I s", "@ t \"E r n I s", "i t \"@r n I s",
        "%e t \"@r n I s", "A t \"@r n I s", "@ t \"O r n I s", "@ d \"@r n I s", "\"{ d @r n I s",
        "@ t @r n I s", "\"A t @r n I s", "@ t \"@r n i s", "@ t \"@r n E s", "t \"@r n I s",
        "@ t \"V n I s", "I t \"@r n I s", "\"A t V n I s", "@ t \"@r n Z",
    ]

    /// What the listener may hear, and how often.
    static let phrases: [String: Int] = [
        "Hey Aternis": 1000, "Aternis": 500, "Okay Aternis": 300, "Hi Aternis": 200,
        // Words that sound like the name, so the recogniser can still choose them when somebody really says them.
        // The name counts far more than they do: with a tenth of its counts the recogniser heard it less often.
        "my attorney": 20, "the attorneys": 20, "attorney general": 10, "Artemis mission": 10, "play tennis": 20,
        "Bruce Turner": 10, "Dennis": 10, "turn left": 20, "turn right": 10, "a turn": 20, "your turn": 20,
        "it turns out": 20, "eternal": 10, "eternity": 10, "alternatives": 10, "the internet": 20,
        "the internist": 5, "returns": 10, "this afternoon": 20, "tournament": 10,
    ]

    /// How much the phrases count against Apple's own language model, from 0 to 1. iOS 17 and 18 use their own value.
    private static let weight = 0.9

    static func isAvailable(for locale: String) -> Bool {
        Locale(identifier: locale).identifier(.bcp47) == Self.locale
    }

    static func trainingData() -> SFCustomLanguageModelData {
        let data = SFCustomLanguageModelData(locale: Locale(identifier: locale), identifier: "wakePhrase", version: "1")
        for (phrase, count) in phrases.sorted(by: { $0.key < $1.key }) {
            data.insert(phraseCount: .init(phrase: phrase, count: count))
        }
        data.insert(term: .init(grapheme: "Aternis", phonemes: pronunciations))
        return data
    }

    /// The temporary folder, not Caches: Apple's speech service may not read the vocabulary file there, and then the
    /// recogniser ignores the model without any error.
    static let folder = URL.temporaryDirectory.appending(path: "WakePhraseModel")

    /// Builds the model. Call it once in every launch: the recogniser ignores a model that this process did not prepare.
    /// It takes a second or two and never uses the files of an earlier launch. Apple crashes on half a training file, and
    /// ignores the model without any error when iOS cleared only the vocabulary.
    static func prepare() async throws -> SFSpeechLanguageModel.Configuration {
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let asset = folder.appending(path: "training.bin")
        try await trainingData().export(to: asset)
        let model = folder.appending(path: "model"), vocabulary = folder.appending(path: "vocabulary")
        if #available(iOS 26.0, *) {
            let configuration = SFSpeechLanguageModel.Configuration(
                languageModel: model, vocabulary: vocabulary, weight: NSNumber(value: weight))
            try await SFSpeechLanguageModel.prepareCustomLanguageModel(for: asset, configuration: configuration)
            return configuration
        }
        let configuration = SFSpeechLanguageModel.Configuration(languageModel: model, vocabulary: vocabulary)
        try await SFSpeechLanguageModel.prepareCustomLanguageModel(
            for: asset, clientIdentifier: "wakePhrase", configuration: configuration)
        return configuration
    }
}
