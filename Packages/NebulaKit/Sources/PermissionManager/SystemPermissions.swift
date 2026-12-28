#if os(iOS)
import AVFoundation
import AgentCore
import Contacts
import EventKit
import Foundation
import Photos
import Speech

/// Reads and requests real iOS permissions. Each prompt appears only when a step needs it.
public struct SystemPermissions: PermissionChecking {
    public init() {}

    public func status(of permission: PermissionKind) async -> PermissionStatus {
        switch permission {
        case .calendars: Self.map(EKEventStore.authorizationStatus(for: .event))
        case .reminders: Self.map(EKEventStore.authorizationStatus(for: .reminder))
        case .contacts:
            switch CNContactStore.authorizationStatus(for: .contacts) {
            case .authorized: .granted
            case .limited: .limited
            case .denied: .denied
            case .restricted: .restricted
            case .notDetermined: .notDetermined
            @unknown default: .notDetermined
            }
        case .photos:
            // The system picker runs outside the app and hands over only what the person picks.
            .askedByIOS
        case .camera: Self.map(AVCaptureDevice.authorizationStatus(for: .video))
        case .microphone:
            switch AVAudioApplication.shared.recordPermission {
            case .granted: .granted
            case .denied: .denied
            case .undetermined: .notDetermined
            @unknown default: .notDetermined
            }
        case .speechRecognition:
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized: .granted
            case .denied: .denied
            case .restricted: .restricted
            case .notDetermined: .notDetermined
            @unknown default: .notDetermined
            }
        case .clipboard: .askedByIOS
        case .network: .granted
        }
    }

    public func request(_ permission: PermissionKind) async -> PermissionStatus {
        guard await status(of: permission) == .notDetermined else { return await status(of: permission) }
        switch permission {
        case .calendars: _ = try? await EKEventStore().requestFullAccessToEvents()
        case .reminders: _ = try? await EKEventStore().requestFullAccessToReminders()
        case .contacts: _ = try? await CNContactStore().requestAccess(for: .contacts)
        case .camera: _ = await AVCaptureDevice.requestAccess(for: .video)
        case .microphone: _ = await AVAudioApplication.requestRecordPermission()
        case .speechRecognition: await Self.requestSpeech()
        case .photos, .clipboard, .network: break
        }
        return await status(of: permission)
    }

    /// The callback arrives on a background queue, so it must not inherit an actor.
    private static func requestSpeech() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            SFSpeechRecognizer.requestAuthorization { @Sendable _ in continuation.resume() }
        }
    }

    private static func map(_ status: EKAuthorizationStatus) -> PermissionStatus {
        switch status {
        case .fullAccess: .granted
        case .writeOnly: .limited
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .notDetermined
        @unknown default: .notDetermined
        }
    }

    private static func map(_ status: AVAuthorizationStatus) -> PermissionStatus {
        switch status {
        case .authorized: .granted
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .notDetermined
        @unknown default: .notDetermined
        }
    }
}
#endif
