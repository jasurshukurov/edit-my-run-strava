import UIKit
import UniformTypeIdentifiers

final class ShareController: UIViewController {
    private let label = UILabel()
    private let button = UIButton(configuration: .filled())
    private var started = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        label.numberOfLines = 0
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        label.text = "Send \(providers.count) file(s) to Pacefolio for import next time you open the app."
        button.setTitle("Add to Pacefolio", for: .normal)
        button.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if started {
                extensionContext?.completeRequest(returningItems: nil)
                return
            }
            started = true
            button.isEnabled = false
            Task { await self.stage(providers) }
        }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [label, button])
        stack.axis = .vertical
        stack.spacing = 24
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor)
        ])
    }

    private func stage(_ providers: [NSItemProvider]) async {
        defer {
            button.setTitle("Done", for: .normal)
            button.isEnabled = true
        }
        guard let group = Bundle.main.object(forInfoDictionaryKey: "InboxGroup") as? String,
              let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            label.text = "The shared inbox is unavailable. Use Import workouts in Pacefolio."
            return
        }
        var count = 0
        for provider in providers.prefix(20) {
            guard let type = provider.registeredTypeIdentifiers.first(where: {
                UTType($0)?.conforms(to: .data) == true && $0 != UTType.fileURL.identifier
            }) else { continue }
            let suggestedName = provider.suggestedName
            let saved: Bool = await withCheckedContinuation { continuation in
                provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                    guard let url else { continuation.resume(returning: false); return }
                    do {
                        try Self.copyToInbox(url, root: root, suggestedName: suggestedName)
                        continuation.resume(returning: true)
                    } catch { continuation.resume(returning: false) }
                }
            }
            if saved { count += 1 }
        }
        label.text = "Queued \(count) of \(providers.count). Open Pacefolio to review the results."
        if count < providers.count { label.text?.append(" Choose FIT, TCX, GPX or ZIP files up to 32 MB each.") }
    }

    private nonisolated static func copyToInbox(_ url: URL, root: URL, suggestedName: String?) throws {
        let supported = ["fit", "gpx", "tcx", "zip"]
        var name = url.lastPathComponent
        if !supported.contains(url.pathExtension.lowercased()), let suggestedName {
            name = URL(fileURLWithPath: suggestedName).lastPathComponent
        }
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard supported.contains(URL(fileURLWithPath: name).pathExtension.lowercased()),
              properties.isRegularFile == true, properties.isSymbolicLink != true,
              let size = properties.fileSize, size > 0, size <= 32 * 1024 * 1024 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let manager = FileManager.default
        let id = UUID().uuidString
        var staging = root.appending(path: ".pending-" + id, directoryHint: .isDirectory)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try staging.setResourceValues(values)
        let destination = staging.appendingPathComponent(name)
        try manager.copyItem(at: url, to: destination)
        try manager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: destination.path)
        try manager.moveItem(at: staging, to: root.appending(path: "Ready-" + id))
    }
}
