import DeclaredAgeRange
import Flutter
import UIKit

/// Asks Apple whether this person is 18 or over. vibeinstantchat only learns yes or no,
/// never a birthday, and tells nobody.
final class AgeBridge: NSObject {
  init(messenger: FlutterBinaryMessenger) {
    super.init()
    FlutterMethodChannel(name: "vibeinstantchat/age", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard #available(iOS 26.0, *) else {
          result(call.method == "can" ? false : "unsupported")
          return
        }
        if call.method == "can" {
          result(true)
          return
        }
        Task { @MainActor in result(await Self.ask()) }
      }
  }

  @available(iOS 26.0, *)
  @MainActor
  private static func ask() async -> String {
    let scene = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }
    guard var top = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
      return "unknown"
    }
    while let next = top.presentedViewController { top = next }
    do {
      switch try await AgeRangeService.shared.requestAgeRange(ageGates: 18, in: top) {
      case .sharing(let range):
        if let from = range.lowerBound, from >= 18 { return "adult" }
        // Either limit can be missing, but not both.
        return range.lowerBound == nil && range.upperBound == nil ? "unknown" : "minor"
      default: return "unknown"
      }
    } catch {
      return "unknown"
    }
  }
}
