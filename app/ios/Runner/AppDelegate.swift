import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var screenGuard: ScreenGuard?
  private var push: PushBridge?
  private var bridges: [NSObject] = []

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ScreenGuard") {
      screenGuard = ScreenGuard(messenger: registrar.messenger())
      push = PushBridge(messenger: registrar.messenger())
      bridges = [
        MediaBridge(messenger: registrar.messenger(), textures: registrar.textures()),
        StoreBridge(messenger: registrar.messenger()),
        IconBridge(messenger: registrar.messenger()),
        IntegrityBridge(messenger: registrar.messenger()),
        AgeBridge(messenger: registrar.messenger()),
        FilesBridge(messenger: registrar.messenger()),
      ]
    }
  }

  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    push?.finish(deviceToken.map { String(format: "%02x", $0) }.joined())
    super.application(
      application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
  }

  override func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    push?.finish(FlutterError(code: "failed", message: nil, details: nil))
    super.application(
      application, didFailToRegisterForRemoteNotificationsWithError: error)
  }

  // Third-party keyboards can record what is typed.
  override func application(
    _ application: UIApplication,
    shouldAllowExtensionPointIdentifier identifier: UIApplication.ExtensionPointIdentifier
  ) -> Bool {
    return identifier != .keyboard
  }
}

/// Asks for permission and Apple's token for this phone. The notification text
/// is fixed and says only that someone is waiting.
final class PushBridge: NSObject {
  private var waiting: [FlutterResult] = []

  init(messenger: FlutterBinaryMessenger) {
    super.init()
    FlutterMethodChannel(name: "vibeinstantchat/push", binaryMessenger: messenger)
      .setMethodCallHandler { [weak self] call, result in
        switch call.method {
        case "register": self?.register(result)
        case "unregister":
          UIApplication.shared.unregisterForRemoteNotifications()
          UNUserNotificationCenter.current().removeAllDeliveredNotifications()
          result(nil)
        default: result(FlutterMethodNotImplemented)
        }
      }
  }

  private func register(_ result: @escaping FlutterResult) {
    let center = UNUserNotificationCenter.current()
    center.removeAllDeliveredNotifications()
    center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
      DispatchQueue.main.async {
        guard granted else {
          result(FlutterError(code: "denied", message: nil, details: nil))
          return
        }
        self.waiting.append(result)
        UIApplication.shared.registerForRemoteNotifications()
      }
    }
  }

  func finish(_ value: Any) {
    for result in waiting { result(value) }
    waiting.removeAll()
  }
}

/// Keeps the folder with chats out of backups, and closed while the phone is
/// locked. The files are encrypted as well.
final class FilesBridge: NSObject {
  init(messenger: FlutterBinaryMessenger) {
    super.init()
    FlutterMethodChannel(name: "vibeinstantchat/files", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard call.method == "protect", let path = call.arguments as? String else {
          result(FlutterMethodNotImplemented)
          return
        }
        do {
          var url = URL(fileURLWithPath: path, isDirectory: true)
          var values = URLResourceValues()
          values.isExcludedFromBackup = true
          try url.setResourceValues(values)
          try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.complete], ofItemAtPath: path)
          result(nil)
        } catch {
          result(FlutterError(code: "failed", message: nil, details: nil))
        }
      }
  }
}

/// Tells Flutter about screen recording, mirroring and screenshots.
final class ScreenGuard: NSObject, FlutterStreamHandler {
  private var sink: FlutterEventSink?

  init(messenger: FlutterBinaryMessenger) {
    super.init()
    FlutterEventChannel(name: "vibeinstantchat/screen", binaryMessenger: messenger)
      .setStreamHandler(self)
    let center = NotificationCenter.default
    center.addObserver(
      self, selector: #selector(captureChanged),
      name: UIScreen.capturedDidChangeNotification, object: nil)
    center.addObserver(
      self, selector: #selector(tookScreenshot),
      name: UIApplication.userDidTakeScreenshotNotification, object: nil)
  }

  @objc private func captureChanged() {
    sink?(UIScreen.main.isCaptured ? "captured" : "clear")
  }

  @objc private func tookScreenshot() { sink?("screenshot") }

  func onListen(withArguments arguments: Any?, eventSink: @escaping FlutterEventSink)
    -> FlutterError?
  {
    sink = eventSink
    captureChanged()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    sink = nil
    return nil
  }
}
