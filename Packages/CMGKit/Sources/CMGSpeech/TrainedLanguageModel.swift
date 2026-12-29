import Foundation
import Speech

/// Builds a language model for Apple's recogniser on the phone.
enum TrainedLanguageModel {
    /// Ends with the last build that began.
    @MainActor private static var last: Task<Void, Never>?

    /// Waits until the builds before this one have ended. Apple's export writes every model to the same folder first, whatever file it gets.
    /// So two at the same moment failed every time, also the one for the wake phrase (ADR 0069).
    ///
    /// - Returns: Finish it at the end of the build.
    @MainActor private static func turn() async -> AsyncStream<Never>.Continuation {
        let before = last
        let (running, end) = AsyncStream<Never>.makeStream()
        last = Task { for await _ in running {} }
        await before?.value
        return end
    }

    /// Call it once in every launch for the same data: the recogniser ignores a model that this process did not prepare.
    /// It takes a second or two and never uses the files of an earlier launch. Apple crashes on half a training file, and
    /// ignores the model without any error when iOS cleared only the vocabulary (ADR 0045).
    ///
    /// - Parameters:
    ///   - folder: Only for this model, in the temporary folder. In Caches, Apple's speech service may not read the vocabulary file, and
    ///     then the recogniser ignores the model without any error.
    ///   - weight: How much the data counts against Apple's own language model, from 0 to 1. iOS 17 and 18 use their own value.
    static func prepare(
        _ data: SFCustomLanguageModelData, identifier: String, in folder: URL, weight: Double
    ) async throws -> SFSpeechLanguageModel.Configuration {
        let end = await turn()
        defer { end.finish() }
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let asset = folder.appending(path: "training.bin")
        try await data.export(to: asset)
        let model = folder.appending(path: "model"), vocabulary = folder.appending(path: "vocabulary")
        if #available(iOS 26.0, *) {
            let configuration = SFSpeechLanguageModel.Configuration(
                languageModel: model, vocabulary: vocabulary, weight: NSNumber(value: weight))
            try await SFSpeechLanguageModel.prepareCustomLanguageModel(for: asset, configuration: configuration)
            return configuration
        }
        let configuration = SFSpeechLanguageModel.Configuration(languageModel: model, vocabulary: vocabulary)
        try await SFSpeechLanguageModel.prepareCustomLanguageModel(
            for: asset, clientIdentifier: identifier, configuration: configuration)
        return configuration
    }
}
