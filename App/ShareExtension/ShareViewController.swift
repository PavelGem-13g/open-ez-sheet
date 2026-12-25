import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private let appGroupId = "group.com.openezsheet.app"
    private let statusLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        statusLabel.text = NSLocalizedString("Сохранение документа в OpenEZSheet…", comment: "")
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24)
        ])
        handleInput()
    }

    private func handleInput() {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            finish(message: nil)
            return
        }
        let providers = items.flatMap { $0.attachments ?? [] }
        let supportedTypes = Self.supportedFileTypes
        func matches(_ provider: NSItemProvider) -> String? {
            if let id = provider.registeredTypeIdentifiers.first(where: { identifier in
                guard let type = UTType(identifier) else { return false }
                return supportedTypes.contains { type.conforms(to: $0) }
            }) {
                return id
            }
            return nil
        }
        guard let provider = providers.first(where: { matches($0) != nil }) else {
            let message = providers.isEmpty
                ? NSLocalizedString("Не найден файл для импорта.", comment: "")
                : NSLocalizedString("Формат файла не поддерживается.", comment: "")
            finish(message: message)
            return
        }
        let typeIdentifier = matches(provider) ?? provider.registeredTypeIdentifiers.first ?? UTType.data.identifier

        provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { [weak self] url, error in
            guard let self else { return }
            guard let url, error == nil else {
                DispatchQueue.main.async {
                    self.finish(message: NSLocalizedString("Не удалось прочитать выбранный файл.", comment: ""))
                }
                return
            }
            do {
                guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: self.appGroupId) else {
                    throw NSError(domain: "OpenEZSheet", code: 1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("Недоступен общий контейнер приложения.", comment: "")])
                }
                let inbox = container.appendingPathComponent("PendingImports", isDirectory: true)
                try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
                let candidateName = (url.lastPathComponent as NSString).lastPathComponent
                let suggested = (provider.suggestedName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let originalName: String
                if (candidateName as NSString).pathExtension.isEmpty, !suggested.isEmpty {
                    originalName = (suggested as NSString).lastPathComponent
                } else {
                    originalName = candidateName
                }
                let destination = inbox.appendingPathComponent("\(Int(Date().timeIntervalSince1970))_\(originalName)")
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.copyItem(at: url, to: destination)
                try? FileManager.default.setAttributes(
                    [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                    ofItemAtPath: destination.path
                )
                DispatchQueue.main.async {
                    self.finish(message: nil, savedName: originalName)
                }
            } catch {
                DispatchQueue.main.async {
                    self.finish(message: error.localizedDescription)
                }
            }
        }
    }

    private static let supportedFileTypes: [UTType] = {
        var types: [UTType] = [.pdf, .plainText, .rtf, .html, .image]
        for ext in ["docx", "doc", "odt", "epub", "fb2", "tex", "texz", "md", "markdown", "xhtml", "heic", "heif"] {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        types.append(.zip)
        var seen = Set<String>()
        return types.filter { seen.insert($0.identifier).inserted }
    }()

    private func finish(message: String?, savedName: String? = nil) {
        if let message {
            let alert = UIAlertController(title: "OpenEZSheet", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: NSLocalizedString("Закрыть", comment: ""), style: .default) { [weak self] _ in
                self?.extensionContext?.cancelRequest(withError: NSError(domain: "OpenEZSheet", code: 2, userInfo: [NSLocalizedDescriptionKey: message]))
            })
            present(alert, animated: true)
            return
        }
        if let savedName {
            statusLabel.text = String(format: NSLocalizedString("Файл «%@» добавлен. Откройте OpenEZSheet, чтобы подтвердить импорт.", comment: ""), savedName)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil)
            }
        } else {
            extensionContext?.completeRequest(returningItems: nil)
        }
    }
}
