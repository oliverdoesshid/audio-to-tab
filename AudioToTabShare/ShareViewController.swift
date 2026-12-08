import UIKit
import UniformTypeIdentifiers

/// Share sheet entry point. Takes the first audio file it is handed, copies it into
/// the App Group inbox, and asks iOS to open the app.
///
/// The UI is plain UIKit on purpose: a share sheet has a few seconds of screen
/// time, and a hosting controller would add nothing.
final class ShareViewController: UIViewController {
    private let titleLabel = UILabel()
    private let messageLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let doneButton = UIButton(type: .system)

    private var hasStarted = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        buildInterface()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !hasStarted else { return }
        hasStarted = true
        receive()
    }

    // MARK: - Interface

    private func buildInterface() {
        titleLabel.text = "Audio to Tab"
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.textAlignment = .center

        messageLabel.text = "Looking for an audio file or link…"
        messageLabel.font = .preferredFont(forTextStyle: .subheadline)
        messageLabel.textColor = .secondaryLabel
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0

        spinner.startAnimating()

        doneButton.setTitle("Done", for: .normal)
        doneButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        doneButton.addTarget(self, action: #selector(dismissSheet), for: .touchUpInside)
        doneButton.isHidden = true

        let stack = UIStackView(arrangedSubviews: [titleLabel, spinner, messageLabel, doneButton])
        stack.axis = .vertical
        stack.spacing = 14
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    /// Every ending here leaves the sheet on screen, so the Done button always
    /// appears with the message.
    private func finish(with message: String) {
        spinner.stopAnimating()
        messageLabel.text = message
        doneButton.isHidden = false
    }

    // MARK: - Hand-off

    private func receive() {
        let attachments = (extensionContext?.inputItems as? [NSExtensionItem] ?? [])
            .flatMap { $0.attachments ?? [] }

        if let audio = attachments.first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.audio.identifier)
        }) {
            audio.loadFileRepresentation(forTypeIdentifier: UTType.audio.identifier) { [weak self] url, error in
                guard let self else { return }
                guard let url else {
                    let reason = error?.localizedDescription ?? "The file couldn't be read."
                    DispatchQueue.main.async { self.finish(with: reason) }
                    return
                }

                do {
                    try ShareInbox.deliver(url)
                } catch {
                    let reason = error.localizedDescription
                    DispatchQueue.main.async { self.finish(with: reason) }
                    return
                }

                DispatchQueue.main.async { self.openApp() }
            }
            return
        }

        if let provider = attachments.first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.url.identifier)
        }) {
            _ = provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { [weak self] item, error in
                guard let self else { return }
                guard let link = Self.webLink(from: item) else {
                    let reason = error?.localizedDescription ?? "That share didn't include a web link."
                    DispatchQueue.main.async { self.finish(with: reason) }
                    return
                }

                do {
                    try ShareInbox.deliver(link: link)
                } catch {
                    let reason = error.localizedDescription
                    DispatchQueue.main.async { self.finish(with: reason) }
                    return
                }

                DispatchQueue.main.async { self.openApp() }
            }
            return
        }

        finish(with: "That share didn't include an audio file or web link.")
    }

    private static func webLink(from item: Any?) -> URL? {
        let url: URL?
        if let value = item as? URL {
            url = value
        } else if let value = item as? NSURL {
            url = value as URL
        } else if let value = item as? String {
            url = URL(string: value)
        } else if let data = item as? Data {
            url = URL(dataRepresentation: data, relativeTo: nil)
        } else {
            url = nil
        }

        guard let url,
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty
        else { return nil }
        return url
    }

    private func openApp() {
        // A literal URL, so this cannot fail.
        let appURL = URL(string: "audiototab://share")!

        extensionContext?.open(appURL) { [weak self] opened in
            guard let self else { return }
            if opened {
                self.extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
            } else {
                // iOS declines opens from some hosts. The file is already in the
                // inbox, so the app picks it up as soon as it is opened.
                self.finish(with: "Saved. Open Audio to Tab to transcribe it.")
            }
        }
    }

    @objc private func dismissSheet() {
        extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
    }
}
