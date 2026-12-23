@testable import CMGSpeech
import Foundation
import Speech
import Testing

struct WakePhraseModelTests {
    /// Apple drops a pronunciation with an unknown sound without any error. Then the recogniser never learns the name.
    @Test func everySoundOfTheNameIsOneAppleKnows() {
        let known = Set(SFCustomLanguageModelData.supportedPhonemes(locale: Locale(identifier: WakePhraseModel.locale)))
        #expect(!known.isEmpty)
        for pronunciation in WakePhraseModel.pronunciations {
            for sound in pronunciation.split(separator: " ").map(String.init) {
                #expect(known.contains(sound), "\(sound) in \(pronunciation)")
            }
        }
    }

    /// Another language has other sounds, so its recogniser listens without the model.
    @Test func onlyAmericanEnglishGetsTheModel() {
        #expect(WakePhraseModel.isAvailable(for: "en-US"))
        #expect(WakePhraseModel.isAvailable(for: "en_US"))
        #expect(!WakePhraseModel.isAvailable(for: "en-GB"))
        #expect(!WakePhraseModel.isAvailable(for: "nl-NL"))
    }

    /// Apple's speech service runs in its own process. In Caches it was refused the vocabulary file, and the recogniser then
    /// ignored the model without any error (ADR 0045).
    @Test func theModelLiesInTheFolderAppleCanRead() {
        #expect(WakePhraseModel.folder.path().hasPrefix(URL.temporaryDirectory.path()))
    }

    /// Apple crashed on half a training file, and ignored the model without any error when only the vocabulary was gone (ADR 0045).
    /// So nothing of an earlier launch may stay. The simulator writes the training data and then cannot build the model.
    @Test func everyLaunchStartsWithNoOldFiles() async throws {
        let folder = WakePhraseModel.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("half a file".utf8).write(to: folder.appending(path: "training.bin"))
        try Data("old".utf8).write(to: folder.appending(path: "vocabulary"))

        _ = try? await WakePhraseModel.prepare()

        #expect(try Data(contentsOf: folder.appending(path: "training.bin")).count > 1000)
        #expect((try? Data(contentsOf: folder.appending(path: "vocabulary"))) != Data("old".utf8))
    }
}
