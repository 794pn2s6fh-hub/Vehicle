import UIKit

/// UIAlertController presentation matching Erosion's native alert behavior.
@MainActor
final class VehicleAlertPresenter {
    static let shared = VehicleAlertPresenter()

    private var alertController: UIAlertController?

    func showOK(title: String, message: String, onOK: (() -> Void)? = nil) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in
            onOK?()
        })
        present(alert)
    }

    func showRespringPrompt(title: String, message: String, onRespring: @escaping () -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Respring", style: .default) { _ in
            onRespring()
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert)
    }

    func showCustomKeypadSizePrompt(
        width: Int,
        height: Int,
        onCancel: @escaping () -> Void,
        onSet: @escaping (Int, Int) -> Void
    ) {
        let alert = UIAlertController(
            title: "What would you like the custom size to be?",
            message: nil,
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.placeholder = "Width"
            field.keyboardType = .numberPad
            field.text = String(width)
        }
        alert.addTextField { field in
            field.placeholder = "Height"
            field.keyboardType = .numberPad
            field.text = String(height)
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in
            onCancel()
        })
        alert.addAction(UIAlertAction(title: "Set", style: .default) { _ in
            let enteredWidth = Int(alert.textFields?.first?.text ?? "") ?? 0
            let enteredHeight = Int(alert.textFields?.dropFirst().first?.text ?? "") ?? 0
            onSet(enteredWidth, enteredHeight)
        })
        // Match App Manager's native UIAlertController behavior: use the
        // adaptive system label color instead of Vehicle's red app accent.
        present(alert, tintColor: .label)
    }

    func showAddIconThemeAppPrompt(onAdd: @escaping (String, String) -> Void) {
        let alert = UIAlertController(
            title: "Which app you’d like to add?",
            message: nil,
            preferredStyle: .alert
        )
        let addAction = UIAlertAction(title: "Add", style: .default) { _ in
            let name = alert.textFields?.first?.text ?? ""
            let bundleID = alert.textFields?.dropFirst().first?.text ?? ""
            onAdd(name, bundleID)
        }
        addAction.isEnabled = false
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(addAction)
        alert.addTextField { field in
            field.placeholder = "Name"
            field.keyboardType = .default
            field.autocapitalizationType = .words
            field.autocorrectionType = .no
            field.clearButtonMode = .whileEditing
        }
        alert.addTextField { field in
            field.placeholder = "Bundle ID"
            field.keyboardType = .default
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.clearButtonMode = .whileEditing
            field.addAction(UIAction { [weak field, weak addAction] _ in
                let bundleID = (field?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                addAction?.isEnabled = !bundleID.isEmpty
            }, for: .editingChanged)
        }
        // Match the other Vehicle/App Manager prompts: system label colors,
        // never the app's red accent tint.
        present(alert, tintColor: .label)
    }

    func showTextInput(
        title: String,
        message: String,
        placeholder: String,
        initialValue: String,
        onSet: @escaping (String) -> Void
    ) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = placeholder
            field.text = initialValue
            field.keyboardType = .default
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Set", style: .default) { _ in
            onSet(alert.textFields?.first?.text ?? "")
        })
        present(alert, tintColor: .label)
    }

    func showCancelAndRespringPrompt(
        title: String,
        message: String,
        onRespring: @escaping () -> Void
    ) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Respring", style: .default) { _ in
            onRespring()
        })
        present(alert, tintColor: .label)
    }

    func showAction(title: String, message: String, actionTitle: String, action: @escaping () -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: actionTitle, style: .default) { _ in
            action()
        })
        present(alert)
    }

    func showCancelAndAction(
        title: String,
        message: String,
        actionTitle: String,
        action: @escaping () -> Void
    ) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: actionTitle, style: .default) { _ in
            action()
        })
        present(alert)
    }

    private func present(_ alert: UIAlertController, tintColor: UIColor? = nil) {
        alertController = alert
        alert.view.tintColor = tintColor ?? VehicleTheme.currentUIColor

        guard let windowScene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first,
              let window = windowScene.windows.first(where: \.isKeyWindow),
              var topController = window.rootViewController else {
            print("(alr) unable to present alert: no active key window")
            return
        }

        while let presented = topController.presentedViewController {
            topController = presented
        }

        topController.present(alert, animated: true)
    }
}
