import CMGAudio
import CMGCore
@testable import CMGSpeech
import Foundation
import Speech
import Testing

/// The model with the uncommon words for questions (ADR 0069).
struct QuestionModelTests {
    private static let words = [
        UncommonWord(text: "hamartia", sounds: ["h @ m \"A r t i @", "h A m A r \"t i @"]), UncommonWord(text: "deus ex machina", sounds: []),
    ]

    /// Two models with the same files would spoil each other.
    @Test func itHasItsOwnFolderThatAppleCanRead() {
        #expect(QuestionModel.folder != WakePhraseModel.folder)
        #expect(QuestionModel.folder.path().hasPrefix(URL.temporaryDirectory.path()))
    }

    /// The size of the training data. The simulator writes it and then cannot build the model.
    private func size(for words: [UncommonWord]) async throws -> Int {
        let folder = URL.temporaryDirectory.appending(path: "QuestionModelTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try? await TrainedLanguageModel.prepare(QuestionModel.trainingData(for: words), identifier: "questions", in: folder, weight: 0.9)
        return try Data(contentsOf: folder.appending(path: "training.bin")).count
    }

    /// Without the queue, one of two exports at the same moment fails, because Apple writes both to one folder first.
    @Test func modelsAtTheSameMomentAreBuiltOneAfterTheOther() async throws {
        let many = (0..<300).map { UncommonWord(text: "word\($0)", sounds: ["w \"@r d"]) }
        async let few = size(for: Self.words)
        async let lots = size(for: many)
        async let again = size(for: Self.words)
        #expect(try await few > 0)
        #expect(try await lots > few)
        #expect(try await again > 0)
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
