import CMGAudio
import CMGCore
@testable import CMGSpeech
import Foundation
import Speech
import Testing

/// The model with the uncommon words for questions (ADR 0068).
struct QuestionModelTests {
    private static let words = [
        UncommonWord(text: "hamartia", sounds: ["h @ m \"A r t i @", "h A m A r \"t i @"]), UncommonWord(text: "deus ex machina", sounds: []),
    ]

    /// Two models with the same files would spoil each other.
    @Test func itHasItsOwnFolderThatAppleCanRead() {
        #expect(QuestionModel.folder != WakePhraseModel.folder)
        #expect(QuestionModel.folder.path().hasPrefix(URL.temporaryDirectory.path()))
    }

    @Test func theWordsAreInTheTrainingData() async throws {
        let file = URL.temporaryDirectory.appending(path: "QuestionModelTests-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: file) }
        try await QuestionModel.trainingData(for: Self.words).export(to: file)
        let few = try Data(contentsOf: file).count
        let many = (0..<300).map { UncommonWord(text: "word\($0)", sounds: ["w \"@r d"]) }
        try await QuestionModel.trainingData(for: many).export(to: file)
        #expect(try Data(contentsOf: file).count > few)
    }

    /// The simulator cannot build the model. A question then works as it did before the words.
    @Test @MainActor func wordsThatCannotBeLearnedChangeNothing() async {
        let transcriber = SystemTranscriber(engine: AudioEngineController())
        transcriber.learn(Self.words)
        transcriber.learn(Self.words)
        transcriber.learn([])
        #expect(transcriber.model == nil)
    }
}
