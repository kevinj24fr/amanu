import ArgumentParser
import Foundation

/// `amanu ask` — a question answered from every recording, with sources.
struct AskCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ask",
        abstract: "Answer a question from all recordings, citing the ones it came from."
    )

    @Argument(help: "The question.")
    var question: [String]

    @Option(name: .long, help: "Recordings root directory (overrides the config file).")
    var out: String?

    func run() throws {
        let root = Config.resolveRoot(cliOverride: out)
        let question = question.joined(separator: " ")
        let result: Result<Ask.Answer, Error> = blockingRun { try await Ask.answer(question, root: root) }
        switch result {
        case .success(let answer):
            print(answer.text)
            let cited = Set(Ask.citations(in: answer.text))
            let used = answer.sources.enumerated().filter { cited.contains($0.offset + 1) }
            if !used.isEmpty { print("\nSources:") }
            for (index, passage) in used {
                print("[\(index + 1)] \(passage.label)\n    \(passage.session.path)")
            }
        case .failure(let error):
            SessionLog.complain("\(error)")
            throw ExitCode(1)
        }
    }
}

/// Wait for async work from a one-shot command, whose whole job it is.
func blockingRun<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) -> Result<T, Error> {
    let semaphore = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var result: Result<T, Error>?
    Task {
        do { result = .success(try await work()) } catch { result = .failure(error) }
        semaphore.signal()
    }
    semaphore.wait()
    return result!
}

/// `amanu summarize` — write a recording up in another style, beside its
/// summary.
struct SummarizeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "summarize",
        abstract: "Write a recording up in another style (summary.<style>.md). --list shows the styles."
    )

    @Argument(help: "The session folder. Defaults to the current directory.")
    var folder: String?

    @Option(name: .long, help: "The style to use.")
    var style: String?

    @Flag(name: .long, help: "List the styles and where to add your own.")
    var list = false

    func run() throws {
        if list || style == nil {
            for name in SummaryStyles.names() { print(name) }
            print("\nAdd your own as <name>.md in \(SummaryStyles.folder.path)")
            return
        }
        let dir = URL(
            fileURLWithPath: (folder ?? FileManager.default.currentDirectoryPath).expandingTilde,
            isDirectory: true
        ).standardizedFileURL
        let style = style!
        switch blockingRun({ try await Summarizer.restyle(dir, style: style) }) {
        case .success(let written):
            print("\(written.file.path) (\(written.backend))")
        case .failure(let error):
            SessionLog.complain("\(error)")
            throw ExitCode(1)
        }
    }
}
