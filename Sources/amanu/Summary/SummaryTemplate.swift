import Foundation

/// The user-editable instructions that shape `summary.md`.
///
/// Kept apart from `Summarizer` so the settings schema can show the exact
/// instructions that an untouched installation sends to a model. The default
/// is a real field value in the window rather than a shortened example: a
/// person editing a template needs a useful starting point, not a blank page.
enum SummaryTemplate {
    static let `default` = """
    Below is a meeting transcript with speaker labels.

    Write a Markdown note with exactly this structure:

    ## What this was about
    Two or three sentences: the topic and why they met.

    ## Key points
    5–10 substantive bullets. Each one a complete thought, not a fragment.

    ## Decisions
    What was decided. If nothing was, say that plainly.

    ## Action items
    Lines of "— who: what to do (deadline, if one was named)". If there are none, say so.

    ## Open questions
    What was left unresolved. Skip the section entirely if there's nothing.

    No preamble, no "here's your note" — start with the Markdown.
    """

    /// For one person thinking aloud. A meeting's headings — decisions, who
    /// does what — have nothing to hold on to in a voice note, and a model
    /// asked to fill them invents. What a note needs kept is the idea itself,
    /// in the speaker's terms, and how it could be checked.
    static let note = """
    Below is a voice note: one person thinking aloud, transcribed by machine.

    Write a Markdown note with exactly this structure:

    ## The idea
    One to three sentences, in the speaker's own terms. Do not upgrade a hunch into a claim.

    ## Reasoning
    The steps or observations the speaker gave for it, as bullets. Only what was said.

    ## How it could be tested
    Any test, measurement, dataset or check the speaker mentioned. If none was mentioned, \
    write "None mentioned." — do not propose one.

    ## Next step
    What the speaker said they would do next. If nothing, write "None mentioned."

    ## Open questions
    Doubts or unknowns the speaker raised. Skip the section if there are none.

    No preamble — start with the Markdown.
    """
}
