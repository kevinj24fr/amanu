import Foundation
import Testing

@testable import amanu

/// The names engines call themselves, against the names the config file uses
/// for them. A mismatch is not an error anywhere, which is how local Whisper
/// once called itself "whisper.cpp" while everything else said "whisper".
struct EngineVocabularyTests {
    /// Every engine the program can build, with a key for each cloud one so
    /// that its initializer has nothing to refuse.
    private static func everyEngine() throws -> [any TranscriptionEngine] {
        try withFreshHome { home in
            try FileManager.default.createDirectory(
                at: home.keysDirectory, withIntermediateDirectories: true)
            for service in ["assemblyai", "openai", "elevenlabs"] {
                try Data("test-key".utf8).write(
                    to: home.keysDirectory.appendingPathComponent(service))
            }
            return [
                ParakeetEngine(), WhisperEngine(), GigaAMEngine(),
                try AssemblyAIEngine(), try OpenAITranscriptionEngine(), try ElevenLabsEngine(),
            ]
        }
    }

    @Test("An engine's name is the one the config file uses for it")
    func engineNamesMatchTheConfig() throws {
        let names = Set(try Self.everyEngine().map(\.name))
        #expect(names == Config.localEngines.union(Config.cloudEngines))
    }
}
