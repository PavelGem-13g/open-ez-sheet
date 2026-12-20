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
        let docxType = UTType(filenameExtension: "docx") ?? .data
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(docxType.identifier) }) ?? providers.first else {
            finish(message: NSLocalizedString("Не найден файл для импорта.", comment: ""))
            return
        }
        let typeIdentifier: String
        if provider.hasItemConformingToTypeIdentifier(docxType.identifier) {
            typeIdentifier = docxType.identifier
        } else if provider.hasItemConformingToTypeIdentifier(UTType.zip.identifier) {
            typeIdentifier = UTType.zip.identifier
        } else {
            typeIdentifier = provider.registeredTypeIdentifiers.first ?? UTType.data.identifier
        }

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
                let originalName = (url.lastPathComponent as NSString).lastPathComponent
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
