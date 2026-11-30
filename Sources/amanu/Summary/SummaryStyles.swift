import Foundation

/// Other ways to write up a recording, beside the summary it gets by
/// default: a few built in, and any `<name>.md` in the templates folder next
/// to the config file. A file with a built-in style's name replaces it.
///
/// A style never replaces `summary.md`. It is written beside it as
/// `summary.<name>.md`, so trying one costs nothing.
enum SummaryStyles {
    static var folder: URL {
        Home.current.configFile.deletingLastPathComponent()
            .appendingPathComponent("templates", isDirectory: true)
    }

    static let builtIn: [String: String] = [
        "brief": """
        Write five bullet points at most: what this recording was about and what came of it. \
        No headings, no preamble.
        """,
        "actions": """
        List only the tasks that came up, one per line, as Markdown checkboxes: \
        "- [ ] who — what — by when". Leave out who or when if they were not said. \
        If no task came up, write "No tasks."
        """,
        "research": """
        Write research notes with these sections:

        ## Question
        The scientific question or hypothesis discussed.

        ## Data and methods
        Datasets, samples, assays, analyses and tools mentioned.

        ## Findings
        Results reported, with numbers as they were said. Keep uncertainty as it was stated.

        ## Concerns
        Confounders, power, controls, reproducibility issues raised.

        ## Next experiments
        What will be done next, and by whom if said.

        ## References
        Papers, people, labs or resources named.

        Write "None mentioned." under any section the recording did not cover.
        """,
    ]

    /// Every style name, sorted: built-in ones and the folder's.
    static func names(in folder: URL = folder) -> [String] {
        let own = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasSuffix(".md") && !$0.hasPrefix(".") }
            .map { String($0.dropLast(3)) }
        return Set(builtIn.keys).union(own).sorted()
    }

    /// The instructions for `name`, from the folder first.
    static func template(named name: String, in folder: URL = folder) -> String? {
        let file = folder.appendingPathComponent("\(name).md")
        if let own = try? String(contentsOf: file, encoding: .utf8),
           !own.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return own
        }
        return builtIn[name]
    }

    /// Where a style's write-up of a session goes.
    static func file(for name: String, in dir: URL) -> URL {
        dir.appendingPathComponent("summary.\(name).md")
    }
}
