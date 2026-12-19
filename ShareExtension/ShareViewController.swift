import UIKit
import UniformTypeIdentifiers

@MainActor
final class ShareViewController: UIViewController {
    private let badge = UIImageView()
    private let heading = UILabel()
    private let detail = UILabel()
    private let done = UIButton(configuration: .filled())
    private let retry = UIButton(configuration: .filled())
    private var started = false
    private var handoffURL: URL?
    private var attempt = 0
    private var timeout: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        preferredContentSize = CGSize(width: 420, height: 340)
        badge.preferredSymbolConfiguration = .init(pointSize: 44, weight: .medium)
        badge.tintColor = .systemIndigo
        badge.contentMode = .scaleAspectFit
        badge.image = UIImage(systemName: "arrow.down.circle")
        heading.font = .preferredFont(forTextStyle: .title2)
        heading.text = "TubeCache"
        detail.font = .preferredFont(forTextStyle: .body)
        detail.textColor = .secondaryLabel
        detail.text = "Checking link…"
        for label in [heading, detail] {
            label.textAlignment = .center
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
        }
        done.configuration?.title = "Done"
        done.configuration?.baseBackgroundColor = .systemIndigo
        done.configuration?.buttonSize = .large
        done.addTarget(self, action: #selector(finish), for: .touchUpInside)
        retry.configuration?.title = "Open TubeCache"
        retry.configuration?.baseBackgroundColor = .systemIndigo
        retry.configuration?.buttonSize = .large
        retry.addTarget(self, action: #selector(openTubeCache), for: .touchUpInside)
        retry.isHidden = true
        let scroll = UIScrollView()
        let stack = UIStackView(arrangedSubviews: [badge, heading, detail, retry, done])
        stack.axis = .vertical
        stack.spacing = 16
        stack.setCustomSpacing(24, after: detail)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        let safe = view.safeAreaLayoutGuide
        let area = scroll.contentLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safe.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -56),
            stack.leadingAnchor.constraint(equalTo: area.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: area.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: area.topAnchor, constant: 36),
            stack.bottomAnchor.constraint(equalTo: area.bottomAnchor, constant: -28)
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Wait until the extension is attached to the host's responder chain.
        guard !started else { return }
        started = true
        Task { await handleShare() }
    }

    private func handleShare() async {
        guard let context = extensionContext, let items = context.inputItems as? [NSExtensionItem] else {
            showError("No shared items were found.")
            return
        }
        for item in items {
            if let text = item.attributedContentText?.string, let link = VideoLink(text) {
                save(link)
                return
            }
            for provider in item.attachments ?? [] {
                for type in [UTType.url, .plainText, .text] where provider.hasItemConformingToTypeIdentifier(type.identifier) {
                    let text: String? = await withCheckedContinuation { continuation in
                        provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { @Sendable value, _ in
                            if let url = value as? URL { continuation.resume(returning: url.absoluteString) }
                            else if let data = value as? Data {
                                continuation.resume(returning: String(data: data, encoding: .utf8))
                            } else { continuation.resume(returning: value as? String) }
                        }
                    }
                    if let text, let link = VideoLink(text) {
                        save(link)
                        return
                    }
                }
            }
        }
        showError("Share a video link or text containing one.")
    }

    private func save(_ link: VideoLink) {
        guard done.isEnabled else { return }
        do { try SharedInbox.save(link) }
        catch {
            showError("Couldn’t save the link. Try sharing again.")
            return
        }
        badge.image = UIImage(systemName: "checkmark.circle.fill")
        badge.tintColor = .systemGreen
        heading.text = "Link saved"
        handoffURL = link.handoff
        openTubeCache()
    }

    @objc private func openTubeCache() {
        guard done.isEnabled, timeout == nil else { return }
        guard let url = handoffURL else {
            detail.text = "Open TubeCache to continue with your saved link."
            return
        }
        attempt += 1
        let current = attempt
        retry.isHidden = true
        detail.text = "Opening TubeCache…"
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.resolve(opened: false, attempt: current)
        }

        // Some hosts expose UIApplication only after presentation. The saved
        // link remains available even if the host refuses the foreground switch.
        var responder: UIResponder? = self
        while let next = responder {
            if let application = next as? UIApplication {
                application.open(url, options: [:]) { [weak self] opened in
                    self?.resolve(opened: opened, attempt: current)
                }
                return
            }
            responder = next.next
        }
        extensionContext?.open(url) { [weak self] opened in
            Task { @MainActor in self?.resolve(opened: opened, attempt: current) }
        }
    }

    private func resolve(opened: Bool, attempt current: Int) {
        guard current == attempt, timeout != nil else { return }
        timeout?.cancel()
        timeout = nil
        if opened {
            finish()
        } else {
            detail.text = "Tap Open TubeCache to try again. You can also open it from your Home Screen."
            retry.isHidden = false
            done.configuration = .plain()
            done.configuration?.title = "Done"
        }
    }

    private func showError(_ message: String) {
        badge.image = UIImage(systemName: "exclamationmark.circle")
        heading.text = "Can’t add link"
        detail.text = message
    }

    @objc private func finish() {
        guard done.isEnabled else { return }
        done.isEnabled = false
        timeout?.cancel()
        timeout = nil
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }
}
