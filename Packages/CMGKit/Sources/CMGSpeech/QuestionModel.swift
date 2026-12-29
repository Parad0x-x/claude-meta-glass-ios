import CMGCore
import Foundation
import Speech

/// Teaches Apple's recogniser the uncommon words of the owner's questions (ADR 0069). `WakePhraseModel` is for the time between them.
enum QuestionModel {
    /// Measured with 211 words and 190 ordinary sentences (ADR 0069).
    private static let weight = 0.9
    private static let count = 50

    static let folder = URL.temporaryDirectory.appending(path: "QuestionModel")

    static func trainingData(for words: [UncommonWord]) -> SFCustomLanguageModelData {
        let data = SFCustomLanguageModelData(locale: Locale(identifier: WakePhraseModel.locale), identifier: "questions", version: "1")
        let name = UncommonWord(text: "Aternis", sounds: WakePhraseModel.pronunciations)
        // The gateway may send the name too, but its sounds were not measured.
        for word in [name] + words.filter({ $0.text != name.text }) {
            for phrase in ["\(word.text)", "what does \(word.text) mean", "about \(word.text)"] {
                data.insert(phraseCount: .init(phrase: phrase, count: count))
            }
            // Apple ignores it for a word that it knows.
            data.insert(term: .init(grapheme: word.text, phonemes: word.sounds))
        }
        return data
    }

    static func prepare(_ words: [UncommonWord]) async throws -> SFSpeechLanguageModel.Configuration {
        try await TrainedLanguageModel.prepare(trainingData(for: words), identifier: "questions", in: folder, weight: weight)
    }
}
