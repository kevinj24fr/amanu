import AppKit

/// A question box over every recording. The answer comes back as Markdown
/// with its sources as links that open the summary or transcript they came
/// from.
@MainActor
final class AskWindow: NSObject, NSTextFieldDelegate {
    private let root: () -> URL
    private var window: NSWindow?
    private let field = NSTextField()
    private let button = NSButton()
    private let spinner = NSProgressIndicator()
    private let answer = NSTextView()
    private var task: Task<Void, Never>?

    init(root: @escaping () -> URL) {
        self.root = root
    }

    func show() {
        if window == nil { build() }
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(field)
    }

    private func build() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 460),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false)
        window.title = localised("Ask your recordings", "Спросить записи")
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 420, height: 260)
        window.center()

        field.placeholderString = localised(
            "What did we decide about…?", "Что мы решили насчёт…?")
        field.delegate = self
        field.target = self
        field.action = #selector(askClicked)

        button.title = localised("Ask", "Спросить")
        button.bezelStyle = .rounded
        button.keyEquivalent = "\r"
        button.target = self
        button.action = #selector(askClicked)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        answer.isEditable = false
        answer.isSelectable = true
        answer.textContainerInset = NSSize(width: 8, height: 8)
        answer.isAutomaticLinkDetectionEnabled = false
        let scroll = NSTextView.scrollableTextView()
        scroll.documentView = answer
        answer.minSize = .zero
        answer.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                height: CGFloat.greatestFiniteMagnitude)
        answer.isVerticallyResizable = true
        answer.autoresizingMask = [.width]
        answer.textContainer?.widthTracksTextView = true

        let row = NSStackView(views: [field, spinner, button])
        row.orientation = .horizontal
        row.spacing = 8
        let stack = NSStackView(views: [row, scroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = NSView()
        window.contentView?.addSubview(stack)
        if let content = window.contentView {
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                stack.topAnchor.constraint(equalTo: content.topAnchor),
                stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
                row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
                scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            ])
        }
        show(text: localised(
            "Questions are answered from your transcripts and summaries. The best-matching "
                + "passages go to your summary model; nothing else leaves this Mac.",
            "Ответ строится по расшифровкам и конспектам. Подходящие фрагменты уходят "
                + "в модель конспектов; больше ничего не покидает этот Mac."))
        self.window = window
    }

    @objc private func askClicked() {
        let question = field.stringValue
        guard !question.trimmingCharacters(in: .whitespaces).isEmpty, task == nil else { return }
        let root = root()
        button.isEnabled = false
        spinner.startAnimation(nil)
        show(text: localised("Searching your recordings…", "Ищу в записях…"))
        task = Task { [weak self] in
            let result: Result<Ask.Answer, Error>
            do { result = .success(try await Ask.answer(question, root: root)) }
            catch { result = .failure(error) }
            guard let self else { return }
            self.task = nil
            self.button.isEnabled = true
            self.spinner.stopAnimation(nil)
            switch result {
            case .success(let answer):
                self.answer.textStorage?.setAttributedString(
                    MarkdownPreview.render(Ask.markdown(answer)))
            case .failure(let error):
                self.show(text: "\(error)")
            }
        }
    }

    private func show(text: String) {
        answer.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor,
        ]))
    }
}
