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
        alert.view.tintColor = tintColor ?? UIColor(
            red: 240.0 / 255.0,
            green: 0,
            blue: 0,
            alpha: 1
        )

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
