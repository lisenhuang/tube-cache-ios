import UIKit
import UniformTypeIdentifiers

@MainActor
final class ShareViewController: UIViewController {
    private let badge = UIImageView()
    private let heading = UILabel()
    private let detail = UILabel()
    private let done = UIButton(configuration: .filled())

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
        let scroll = UIScrollView()
        let stack = UIStackView(arrangedSubviews: [badge, heading, detail, done])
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
        Task { await handleShare() }
    }

    private func handleShare() async {
        guard let context = extensionContext, let items = context.inputItems as? [NSExtensionItem] else {
            showError("No shared items were found.")
            return
        }
        for item in items {
            if let text = item.attributedContentText?.string, let link = VideoLink(text) {
                save(link, context: context)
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
                        save(link, context: context)
                        return
                    }
                }
            }
        }
        showError("Share a video link or text containing one.")
    }

    private func save(_ link: VideoLink, context: NSExtensionContext) {
        do { try SharedInbox.save(link) }
        catch {
            showError("Couldn’t save the link. Check the shared App Group in both targets.")
            return
        }
        badge.image = UIImage(systemName: "checkmark.circle.fill")
        badge.tintColor = .systemGreen
        heading.text = "Link saved"
        detail.text = "Open TubeCache to choose a format and download."
        // Share extensions don't have a guaranteed foreground transition on iOS.
        // Leave Done available regardless of whether the host calls the completion.
        if let url = link.handoff {
            context.open(url, completionHandler: { [weak self] opened in
                if opened { Task { @MainActor [weak self] in self?.finish() } }
            })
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
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }
}
