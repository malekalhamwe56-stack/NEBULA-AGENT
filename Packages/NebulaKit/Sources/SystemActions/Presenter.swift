#if os(iOS)
import AgentCore
import Foundation
import MessageUI
import UIKit

public enum SheetResult: Hashable, Sendable { case sent, saved, cancelled, failed, unavailable }

/// Everything that puts something on screen or leaves the app.
@MainActor
public protocol ActionPresenting: Sendable {
    func open(_ url: URL) async -> Bool
    func canOpen(_ url: URL) -> Bool
    func composeMessage(to recipients: [String], body: String) async -> SheetResult
    func composeMail(to recipients: [String], subject: String, body: String) async -> SheetResult
    func openAppSettings() async -> Bool
}

@MainActor
public final class SystemPresenter: NSObject, ActionPresenting {
    private var sheet: CheckedContinuation<SheetResult, Never>?

    public override init() { super.init() }

    public func open(_ url: URL) async -> Bool { await UIApplication.shared.open(url) }

    public func canOpen(_ url: URL) -> Bool { UIApplication.shared.canOpenURL(url) }

    public func openAppSettings() async -> Bool {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return false }
        return await open(url)
    }

    public func composeMessage(to recipients: [String], body: String) async -> SheetResult {
        guard MFMessageComposeViewController.canSendText() else { return .unavailable }
        let controller = MFMessageComposeViewController()
        controller.recipients = recipients
        controller.body = body
        controller.messageComposeDelegate = self
        return await present(controller)
    }

    public func composeMail(to recipients: [String], subject: String, body: String) async -> SheetResult {
        guard MFMailComposeViewController.canSendMail() else { return .unavailable }
        let controller = MFMailComposeViewController()
        controller.setToRecipients(recipients)
        controller.setSubject(subject)
        controller.setMessageBody(body, isHTML: false)
        controller.mailComposeDelegate = self
        return await present(controller)
    }

    private func present(_ controller: UIViewController) async -> SheetResult {
        guard sheet == nil, let top = Self.topController() else { return .unavailable }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                sheet = continuation
                top.present(controller, animated: true)
            }
        } onCancel: {
            Task { @MainActor in self.finish(controller, .cancelled) }
        }
    }

    private func finish(_ controller: UIViewController, _ result: SheetResult) {
        controller.dismiss(animated: true)
        sheet?.resume(returning: result)
        sheet = nil
    }

    private static func topController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        var top = scene?.keyWindow?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}

// MessageUI calls its delegates on the main thread.
extension SystemPresenter: @preconcurrency MFMessageComposeViewControllerDelegate, @preconcurrency MFMailComposeViewControllerDelegate {
    public func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
        finish(controller, result == .sent ? .sent : result == .cancelled ? .cancelled : .failed)
    }

    public func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: (any Error)?) {
        let outcome: SheetResult =
            switch result {
            case .sent: .sent
            case .saved: .saved
            case .cancelled: .cancelled
            default: .failed
            }
        finish(controller, outcome)
    }
}
#endif
