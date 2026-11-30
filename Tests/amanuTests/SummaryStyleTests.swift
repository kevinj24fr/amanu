import Foundation
import Testing

@testable import amanu

struct SummaryStyleTests {
    @Test("Built-in styles are listed; a file in the folder adds one or replaces a built-in")
    func styles() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("amanu-styles-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        #expect(SummaryStyles.names(in: folder) == ["actions", "brief", "research"])
        try Data("Mine.".utf8).write(to: folder.appendingPathComponent("journal-club.md"))
        try Data("Shorter.".utf8).write(to: folder.appendingPathComponent("brief.md"))
        try Data("   ".utf8).write(to: folder.appendingPathComponent("research.md"))

        #expect(SummaryStyles.names(in: folder) == ["actions", "brief", "journal-club", "research"])
        #expect(SummaryStyles.template(named: "journal-club", in: folder) == "Mine.")
        #expect(SummaryStyles.template(named: "brief", in: folder) == "Shorter.")
        #expect(SummaryStyles.template(named: "research", in: folder) == SummaryStyles.builtIn["research"])
        #expect(SummaryStyles.template(named: "missing", in: folder) == nil)
        #expect(SummaryStyles.file(for: "brief", in: folder).lastPathComponent == "summary.brief.md")
    }

    @Test("The mind map is asked for only when it is on, for meetings and notes alike")
    func mindMap() {
        #expect(!Config.summary(in: [:]).mindMap)
        let on = Config.summary(in: ["summary": ["mind_map": true]])
        #expect(on.mindMap)
        #expect(Summarizer.prompts(isNote: false, settings: on).template.hasSuffix(Summarizer.mindMapInstructions))
        #expect(Summarizer.prompts(isNote: true, settings: on).template.hasSuffix(Summarizer.mindMapInstructions))
        let off = Config.summary(in: [:])
        #expect(!Summarizer.prompts(isNote: false, settings: off).template.contains("mindmap"))
    }
}
