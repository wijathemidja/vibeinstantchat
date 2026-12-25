import Flutter
import StoreKit
import UIKit

/// Purchases through Apple alone. iOS checks Apple's signature on every
/// purchase, on this phone; vibeinstantchat has no purchase server and learns nothing
/// about the buyer.
final class StoreBridge: NSObject {
  private let channel: FlutterMethodChannel
  private var updates: Task<Void, Never>?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "vibeinstantchat/store", binaryMessenger: messenger)
    super.init()
    // Approvals by a parent, refunds, and purchases on another device.
    updates = Task { [weak self] in
      for await update in Transaction.updates {
        guard case .verified(let transaction) = update else { continue }
        await transaction.finish()
        await self?.changed()
      }
    }
    channel.setMethodCallHandler { call, result in
      let args = call.arguments
      Task { @MainActor in
        do {
          switch call.method {
          case "products": result(try await Self.products(args as? [String] ?? []))
          case "owned": result(await Self.owned())
          case "buy": result(try await Self.buy(args as? String ?? ""))
          case "restore":
            try await AppStore.sync()
            result(await Self.owned())
          default: result(FlutterMethodNotImplemented)
          }
        } catch StoreKitError.userCancelled {
          result(FlutterError(code: "cancelled", message: nil, details: nil))
        } catch {
          result(FlutterError(code: "store", message: nil, details: nil))
        }
      }
    }
  }

  deinit { updates?.cancel() }

  @MainActor private func changed() { channel.invokeMethod("changed", arguments: nil) }

  private static func products(_ ids: [String]) async throws -> [String: String] {
    var prices: [String: String] = [:]
    for product in try await Product.products(for: ids) { prices[product.id] = product.displayPrice }
    return prices
  }

  private static func owned() async -> [String] {
    var ids: [String] = []
    for await entitlement in Transaction.currentEntitlements {
      if case .verified(let t) = entitlement, t.revocationDate == nil { ids.append(t.productID) }
    }
    return ids
  }

  @MainActor private static func buy(_ id: String) async throws -> String {
    guard let product = try await Product.products(for: [id]).first else { throw StoreKitError.unknown }
    switch try await product.purchase() {
    case .success(.verified(let transaction)):
      await transaction.finish()
      return "bought"
    case .pending: return "pending"
    case .userCancelled: return "cancelled"
    default: throw StoreKitError.unknown
    }
  }
}

/// Changes the icon on the home screen.
final class IconBridge: NSObject {
  init(messenger: FlutterBinaryMessenger) {
    super.init()
    FlutterMethodChannel(name: "vibeinstantchat/icon", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        let app = UIApplication.shared
        switch call.method {
        case "get": result(app.alternateIconName)
        case "set":
          app.setAlternateIconName(call.arguments as? String) { error in
            DispatchQueue.main.async {
              result(error == nil ? nil : FlutterError(code: "icon", message: nil, details: nil))
            }
          }
        default: result(FlutterMethodNotImplemented)
        }
      }
  }
}
