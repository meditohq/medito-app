import Flutter
import UIKit
import UniformTypeIdentifiers
import Firebase
import app_links
import Intents
import IntentsUI
import AppTrackingTransparency
import AdServices
import FBSDKCoreKit
import WatchConnectivity
import HealthKit
import UserNotifications

@main
class AppDelegate: FlutterAppDelegate {
    
    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // Initialize Firebase
        FirebaseApp.configure()
        
        // Initialize Facebook SDK
        ApplicationDelegate.shared.application(
            application,
            didFinishLaunchingWithOptions: launchOptions
        )

        // Register Flutter plugins
        GeneratedPluginRegistrant.register(with: self)
        // Background pushes can arrive before a scene connects.
        if let registrar = registrar(forPlugin: "MeditoNotificationBadge") {
            registerNotificationBadgeChannel(with: registrar.messenger())
        }

        // Activate early so sessions finished on the watch are received even
        // when the app is launched in the background to deliver them.
        WatchSessionManager.shared.activate()
        
        // Set background fetch interval
        UIApplication.shared.setMinimumBackgroundFetchInterval(TimeInterval(60 * 15)) // 15 minutes
        
        // Set notification delegate for iOS 10+
        if #available(iOS 10.0, *) {
            UNUserNotificationCenter.current().delegate = self
        }

        // Handle app links if present
        if let url = AppLinks.shared.getLink(launchOptions: launchOptions) {
            #if DEBUG
            print("[DEEPLINK] Got initial link: \(url)")
            #endif
            AppLinks.shared.handleLink(url: url)
            return true
        }
                
        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }
    
    override func application(
        _ application: UIApplication,
        continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([UIUserActivityRestoring]?) -> Void
    ) -> Bool {
        #if DEBUG
        print("[DEEPLINK] Handling user activity: \(userActivity.activityType)")
        print("[DEEPLINK] User info: \(String(describing: userActivity.userInfo))")
        #endif
        
        if let url = userActivity.userInfo?["url"] as? String,
           let uri = URL(string: url) {
            #if DEBUG
            print("[DEEPLINK] Converting Siri shortcut to deep link: \(url)")
            #endif
            AppLinks.shared.handleLink(url: uri)
        }
        
        return super.application(application, continue: userActivity, restorationHandler: restorationHandler)
    }
    
    /// Registers method channels against a FlutterViewController's binary messenger.
    /// Called from SceneDelegate once the scene (and its FlutterViewController) is attached,
    /// because `self.window` is nil on the AppDelegate when using a UIScene lifecycle.
    func registerMethodChannels(with controller: FlutterViewController) {
        WatchSessionManager.shared.register(with: controller.binaryMessenger)
        PersonalAudioBridge.shared.register(with: controller)

        // Siri channel
        let siriChannel = FlutterMethodChannel(
            name: "com.medito.app/siri",
            binaryMessenger: controller.binaryMessenger
        )

        siriChannel.setMethodCallHandler { [weak self] call, result in
            guard call.method == "donateShortcut" else {
                result(FlutterMethodNotImplemented)
                return
            }

            guard let args = call.arguments as? [String: Any],
                  let title = args["title"] as? String,
                  let id = args["id"] as? String,
                  let url = args["url"] as? String else {
                result(false)
                return
            }

            self?.presentAddVoiceShortcutUI(title: title, id: id, url: url)
            result(true)
        }

        // Facebook SDK channel for iOS 14+ advertiser tracking
        let facebookChannel = FlutterMethodChannel(
            name: "com.medito.app/facebook",
            binaryMessenger: controller.binaryMessenger
        )

        facebookChannel.setMethodCallHandler { call, result in
            if call.method == "setAdvertiserTrackingEnabled" {
                if let enabled = call.arguments as? Bool {
                    Settings.shared.isAdvertiserTrackingEnabled = enabled
                    result(true)
                } else {
                    result(FlutterError(code: "INVALID_ARGUMENT", message: "Expected Bool argument", details: nil))
                }
            } else {
                result(FlutterMethodNotImplemented)
            }
        }

        // Apple Ads attribution token; Dart exchanges it with Apple's
        // AdServices API (see AppleAdsAttributionService). Needs no ATT consent.
        let adServicesChannel = FlutterMethodChannel(
            name: "com.medito.app/adservices",
            binaryMessenger: controller.binaryMessenger
        )

        adServicesChannel.setMethodCallHandler { call, result in
            guard call.method == "attributionToken" else {
                result(FlutterMethodNotImplemented)
                return
            }
            // attributionToken() can block, so keep it off the main thread.
            DispatchQueue.global(qos: .utility).async {
                do {
                    let token = try AAAttribution.attributionToken()
                    DispatchQueue.main.async { result(token) }
                } catch {
                    DispatchQueue.main.async {
                        result(FlutterError(code: "token_failed", message: error.localizedDescription, details: nil))
                    }
                }
            }
        }

        WatchPresence.shared.register(with: controller.binaryMessenger)
        MindfulnessHealthWriter.shared.register(with: controller.binaryMessenger)
    }

    private func registerNotificationBadgeChannel(with messenger: FlutterBinaryMessenger) {
        let channel = FlutterMethodChannel(
            name: "com.medito.app/notification_badge",
            binaryMessenger: messenger
        )
        channel.setMethodCallHandler { call, result in
            guard call.method == "clearBadge" else {
                result(FlutterMethodNotImplemented)
                return
            }

            if #available(iOS 16.0, *) {
                UNUserNotificationCenter.current().setBadgeCount(0) { error in
                    DispatchQueue.main.async {
                        if let error = error {
                            result(FlutterError(code: "BADGE_CLEAR_FAILED", message: error.localizedDescription, details: nil))
                        } else {
                            result(nil)
                        }
                    }
                }
            } else {
                UIApplication.shared.applicationIconBadgeNumber = 0
                result(nil)
            }
        }
    }

    private func presentAddVoiceShortcutUI(title: String, id: String, url: String) {
        let activity = NSUserActivity(activityType: "org.meditofoundation")
        activity.title = title
        activity.userInfo = ["url": url]
        activity.isEligibleForSearch = true
        activity.isEligibleForPrediction = true
        
        if #available(iOS 12.0, *) {
            activity.isEligibleForHandoff = true
            activity.suggestedInvocationPhrase = title
            
            let shortcut = INShortcut(userActivity: activity)
            let viewController = INUIAddVoiceShortcutViewController(shortcut: shortcut)
            viewController.delegate = self

            if let controller = keyWindow()?.rootViewController {
                controller.present(viewController, animated: true, completion: nil)
            }
        }
    }

    private func keyWindow() -> UIWindow? {
        if let window = window { return window }
        return UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first(where: { $0.isKeyWindow })
    }
}

/// Writes mindfulness metadata that the health plugin cannot currently export.
/// Dart uses the plugin's existing authorization flow before calling this writer.
final class MindfulnessHealthWriter {
    static let shared = MindfulnessHealthWriter()
    private let healthStore = HKHealthStore()

    func register(with messenger: FlutterBinaryMessenger) {
        let channel = FlutterMethodChannel(
            name: "com.medito.app/health",
            binaryMessenger: messenger
        )
        channel.setMethodCallHandler { [self] call, result in
            guard call.method == "writeMindfulnessSession" else {
                result(FlutterMethodNotImplemented)
                return
            }
            guard HKHealthStore.isHealthDataAvailable() else {
                result(false)
                return
            }
            guard let arguments = call.arguments as? [String: Any],
                  let sample = Self.makeSample(arguments: arguments) else {
                result(FlutterError(code: "INVALID_ARGUMENT", message: "Invalid mindfulness session", details: nil))
                return
            }

            healthStore.save(sample) { success, error in
                DispatchQueue.main.async {
                    if let error = error {
                        result(FlutterError(code: "HEALTH_WRITE_FAILED", message: error.localizedDescription, details: nil))
                    } else {
                        result(success)
                    }
                }
            }
        }
    }

    static func makeSample(arguments: [String: Any]) -> HKCategorySample? {
        guard let startEpochMs = arguments["startEpochMs"] as? Int64,
              let endEpochMs = arguments["endEpochMs"] as? Int64,
              startEpochMs <= endEpochMs,
              let type = HKCategoryType.categoryType(forIdentifier: .mindfulSession) else {
            return nil
        }

        let title = (arguments["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var metadata: [String: Any] = [
            "org.meditofoundation.title": title.flatMap { $0.isEmpty ? nil : $0 } ?? "Medito",
            HKMetadataKeyWasUserEntered: false,
            // HealthKit deduplicates samples with the same sync identifier/version.
            HKMetadataKeySyncIdentifier: "medito-\(endEpochMs)",
            HKMetadataKeySyncVersion: 1,
        ]
        for key in ["trackId", "fileId"] {
            if let value = arguments[key] as? String, !value.isEmpty {
                metadata["org.meditofoundation.\(key)"] = value
            }
        }

        return HKCategorySample(
            type: type,
            value: HKCategoryValue.notApplicable.rawValue,
            start: Date(timeIntervalSince1970: Double(startEpochMs) / 1000),
            end: Date(timeIntervalSince1970: Double(endEpochMs) / 1000),
            metadata: metadata
        )
    }
}

extension AppDelegate: INUIAddVoiceShortcutViewControllerDelegate {
    @available(iOS 12.0, *)
    func addVoiceShortcutViewController(_ controller: INUIAddVoiceShortcutViewController, didFinishWith voiceShortcut: INVoiceShortcut?, error: Error?) {
        controller.dismiss(animated: true, completion: nil)
    }
    
    @available(iOS 12.0, *)
    func addVoiceShortcutViewControllerDidCancel(_ controller: INUIAddVoiceShortcutViewController) {
        controller.dismiss(animated: true, completion: nil)
    }
}

/// Tells Dart whether an Apple Watch is paired (and whether the Medito watch
/// app is on it) for analytics and the Settings install prompt.
///
/// Both flags are only valid once WCSession has activated. If nothing else
/// has claimed the session it activates it itself; if another delegate owns
/// it (the watch app's WatchSessionManager), it just waits for that
/// activation and reads the state.
final class WatchPresence: NSObject, WatchPresenceApi, WCSessionDelegate {
    static let shared = WatchPresence()
    private typealias Completion = (Result<WatchStatus, Error>) -> Void
    private var waiting: [Completion] = []

    func register(with messenger: FlutterBinaryMessenger) {
        WatchPresenceApiSetup.setUp(binaryMessenger: messenger, api: self)
    }

    func getStatus(completion: @escaping (Result<WatchStatus, Error>) -> Void) {
        guard WCSession.isSupported() else {
            return completion(.success(WatchStatus(paired: false, appInstalled: false)))
        }
        let session = WCSession.default
        if session.activationState == .activated { return completion(.success(snapshot(session))) }
        waiting.append(completion)
        if session.delegate == nil {
            session.delegate = self
            session.activate()
        } else {
            // Someone else activates it; read once they have.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.flush() }
        }
    }

    /// iOS can't install a watch app from the phone, so open the Watch app
    /// where Medito can be installed. `itms-watchs://` is undocumented but
    /// long-standing; Dart shows the manual steps too in case it stops working.
    func openWatchInstall(completion: @escaping (Result<Bool, Error>) -> Void) {
        guard let url = URL(string: "itms-watchs://") else { return completion(.success(false)) }
        UIApplication.shared.open(url) { opened in completion(.success(opened)) }
    }

    private func snapshot(_ session: WCSession) -> WatchStatus {
        WatchStatus(paired: session.isPaired, appInstalled: session.isWatchAppInstalled)
    }

    private func flush() {
        let session = WCSession.default
        // If activation didn't succeed, report an error (Dart skips the update)
        // rather than a false "no watch" that would skew the audience count.
        let pending = waiting
        waiting.removeAll()
        let result: Result<WatchStatus, Error> = session.activationState == .activated
            ? .success(snapshot(session))
            : .failure(WatchPresencePigeonError(code: "activation_failed", message: "WCSession not activated", details: nil))
        pending.forEach { $0(result) }
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        DispatchQueue.main.async { self.flush() }
    }
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}

/// Native bridge for importing a user's personal audio file via
/// `UIDocumentPickerViewController` into a backup-excluded Application Support
/// subfolder (`personal_audio`).
final class PersonalAudioBridge: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    static let shared = PersonalAudioBridge()
    private static let channelName = "medito.app/personal_audio"
    private static let dirName = "personal_audio"

    private weak var presenter: UIViewController?
    private var pendingTargetBasePath: String?
    private var pendingAllowedExtensions: Set<String> = []
    private var pendingMaxBytes: Int64 = 250 * 1024 * 1024
    private var pendingResult: FlutterResult?

    func register(with controller: FlutterViewController) {
        self.presenter = controller
        let channel = FlutterMethodChannel(
            name: Self.channelName,
            binaryMessenger: controller.binaryMessenger
        )
        channel.setMethodCallHandler { [weak self] call, result in
            self?.handle(call, result: result)
        }
    }

    private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "getStorageDirectory":
            do {
                let dir = try ensureStorageDirectory()
                result(dir.path)
            } catch {
                result(FlutterError(code: "storage_unavailable", message: "Storage unavailable", details: nil))
            }
        case "pickAndStageAudio":
            guard let args = call.arguments as? [String: Any],
                  let targetBasePath = args["targetBasePath"] as? String,
                  !targetBasePath.isEmpty else {
                result(FlutterError(code: "storage_unavailable", message: "Document picker unavailable", details: nil))
                return
            }
            let allowed = (args["allowedExtensions"] as? [String] ?? []).map { $0.lowercased() }
            let maxBytes = (args["maxBytes"] as? NSNumber)?.int64Value ?? (250 * 1024 * 1024)

            DispatchQueue.main.async {
                guard self.pendingResult == nil else {
                    result(FlutterError(code: "copy_failed", message: "Another import is already in progress", details: nil))
                    return
                }
                guard let host = self.presenter,
                      host.viewIfLoaded?.window != nil,
                      host.presentedViewController == nil else {
                    result(FlutterError(code: "storage_unavailable", message: "Document picker unavailable", details: nil))
                    return
                }
                self.pendingTargetBasePath = targetBasePath
                self.pendingAllowedExtensions = Set(allowed)
                self.pendingMaxBytes = maxBytes
                self.pendingResult = result

                let types: [UTType] = [.mp3, .mpeg4Audio, .wav, .audio]
                let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
                picker.allowsMultipleSelection = false
                picker.delegate = self
                picker.presentationController?.delegate = self
                host.present(picker, animated: true)
            }
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func ensureStorageDirectory() throws -> URL {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        var dir = support.appendingPathComponent(Self.dirName, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try dir.setResourceValues(resourceValues)
        return dir
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        finishPending(value: nil)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        finishPending(value: nil)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let sourceURL = urls.first else {
            finishPending(value: nil)
            return
        }
        guard let targetBasePath = pendingTargetBasePath else {
            finishPending(value: FlutterError(code: "copy_failed", message: "Invalid target path", details: nil))
            return
        }
        let allowed = pendingAllowedExtensions
        let maxBytes = pendingMaxBytes

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer {
                try? FileManager.default.removeItem(at: sourceURL)
            }
            guard let self = self else { return }
            let ext = sourceURL.pathExtension.lowercased()
            guard !ext.isEmpty, allowed.contains(ext) else {
                self.finishPending(value: FlutterError(code: "unsupported_format", message: "Unsupported audio format", details: nil))
                return
            }
            do {
                let attrs = try FileManager.default.attributesOfItem(atPath: sourceURL.path)
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                if size > maxBytes {
                    self.finishPending(value: FlutterError(code: "file_too_large", message: "Audio file exceeds size limit", details: nil))
                    return
                }
                let baseDir = try self.ensureStorageDirectory().standardizedFileURL
                var stagedURL = URL(fileURLWithPath: "\(targetBasePath).part.\(ext)").standardizedFileURL
                guard stagedURL.path.hasPrefix(baseDir.path + "/") else {
                    self.finishPending(value: FlutterError(code: "copy_failed", message: "Invalid staging path", details: nil))
                    return
                }
                if FileManager.default.fileExists(atPath: stagedURL.path) {
                    try FileManager.default.removeItem(at: stagedURL)
                }
                try FileManager.default.copyItem(at: sourceURL, to: stagedURL)
                try? FileManager.default.setAttributes(
                    [.modificationDate: Date()],
                    ofItemAtPath: stagedURL.path
                )
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? stagedURL.setResourceValues(values)

                self.finishPending(value: [
                    "stagedPath": stagedURL.path,
                    "displayName": sourceURL.lastPathComponent,
                    "extension": ext,
                ])
            } catch {
                self.finishPending(value: FlutterError(code: "copy_failed", message: "Failed to copy selected file", details: nil))
            }
        }
    }

    private func finishPending(value: Any?) {
        DispatchQueue.main.async {
            let callback = self.pendingResult
            self.pendingResult = nil
            self.pendingTargetBasePath = nil
            self.pendingAllowedExtensions = []
            callback?(value)
        }
    }
}
