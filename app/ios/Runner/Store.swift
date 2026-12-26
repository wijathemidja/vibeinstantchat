import CryptoKit
import Flutter
import Security
import StoreKit
import UIKit

/// Purchases through Apple alone. iOS checks Apple's signature on every
/// purchase, on this phone; instantchat has no purchase server and learns nothing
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
    var signed: [String] = []
    for await entitlement in Transaction.currentEntitlements {
      guard case .verified(let t) = entitlement, t.revocationDate == nil else { continue }
      ids.append(t.productID)
      signed.append(entitlement.jwsRepresentation)
    }
    SharedPurchases.leave(signed)
    return ids + SharedPurchases.found()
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

/// Passes purchases on between minute, instantchat and minutex on this phone.
/// Each app leaves what Apple signed for it in a part of the Keychain that only
/// these three can open. The others check Apple's signature themselves before
/// they believe it. Nothing leaves the phone.
enum SharedPurchases {
  private static let service = "com.wijathemidja.purchases"
  private static let family = "com.wijathemidja."
  private static let apps = ["minute", "vibeinstantchat", "minutex"]
  private static let kinds = [
    "plus", "plus200", "plus300", "plus100to200", "plus100to300", "plus200to300", "looks",
  ]
  private static let me = Bundle.main.bundleIdentifier ?? ""

  /// SHA-256 of Apple Root CA - G3, from apple.com/certificateauthority.
  private static let root = "63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179"
  /// Apple's marks on the certificate that signs purchases and on its issuer:
  /// 1.2.840.113635.100.6.11.1 and 1.2.840.113635.100.6.2.1.
  private static let signerMark = Data([0x06, 0x0A, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x63, 0x64, 0x06, 0x0B, 0x01])
  private static let issuerMark = Data([0x06, 0x0A, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x63, 0x64, 0x06, 0x02, 0x01])

  /// Replaces what this app left for the others. Refunded purchases drop out.
  static func leave(_ signed: [String]) {
    guard let place = place(me) else { return }
    SecItemDelete(place as CFDictionary)
    guard !signed.isEmpty, let data = try? JSONEncoder().encode(signed) else { return }
    var item = place
    item[kSecValueData] = data
    item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    SecItemAdd(item as CFDictionary, nil)
  }

  /// What was bought in the other apps, as this app's own product ids.
  static func found() -> [String] {
    var ids: [String] = []
    for app in apps.map({ family + $0 }) where app != me {
      guard var query = place(app) else { continue }
      query[kSecReturnData] = true
      var item: CFTypeRef?
      guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
        let signed = try? JSONDecoder().decode([String].self, from: data)
      else { continue }
      ids += signed.compactMap { kind($0, boughtIn: app) }.map { me + "." + $0 }
    }
    return ids
  }

  private static func place(_ app: String) -> [CFString: Any]? {
    guard let team = team() else { return nil }
    return [
      kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: app,
      kSecAttrAccessGroup: team + "." + family + "shared",
    ]
  }

  /// The developer's team id, which iOS puts in front of every Keychain group.
  /// An empty item of our own shows it.
  private static func team() -> String? {
    var query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword, kSecAttrService: service + ".team", kSecAttrAccount: "team",
      kSecReturnAttributes: true,
    ]
    var item: CFTypeRef?
    var status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecItemNotFound {
      query[kSecValueData] = Data()
      query[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      status = SecItemAdd(query as CFDictionary, &item)
    }
    guard status == errSecSuccess, let found = item as? [String: Any],
      let group = found[kSecAttrAccessGroup as String] as? String, let dot = group.firstIndex(of: ".")
    else { return nil }
    return String(group[..<dot])
  }

  /// One of [kinds] if Apple signed this purchase for that app and it still
  /// counts, otherwise nil.
  private static func kind(_ signed: String, boughtIn app: String) -> String? {
    let parts = signed.components(separatedBy: ".")
    guard parts.count == 3, let head = object(parts[0]), let body = object(parts[1]),
      let signature = bytes(parts[2]), head["alg"] as? String == "ES256",
      let chain = (head["x5c"] as? [String])?.compactMap({ Data(base64Encoded: $0) }), chain.count == 3,
      let signedAt = body["signedDate"] as? Double,
      let key = signer(chain, at: Date(timeIntervalSince1970: signedAt / 1000)),
      let proof = try? P256.Signing.ECDSASignature(rawRepresentation: signature),
      key.isValidSignature(proof, for: Data((parts[0] + "." + parts[1]).utf8)),
      body["bundleId"] as? String == app, body["type"] as? String == "Non-Consumable",
      body["revocationDate"] == nil
    else { return nil }
    // Test purchases are free, so only test installs accept them.
    let testing = Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
    guard let made = body["environment"] as? String, made == "Production" || testing else { return nil }
    return kinds.first { body["productId"] as? String == app + "." + $0 }
  }

  private static func signer(_ chain: [Data], at date: Date) -> P256.Signing.PublicKey? {
    guard SHA256.hash(data: chain[2]).map({ String(format: "%02x", $0) }).joined() == root,
      chain[0].range(of: signerMark) != nil, chain[1].range(of: issuerMark) != nil
    else { return nil }
    let certificates = chain.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
    var made: SecTrust?
    guard certificates.count == 3,
      SecTrustCreateWithCertificates(
        [certificates[0], certificates[1]] as CFArray, SecPolicyCreateBasicX509(), &made) == errSecSuccess,
      let trust = made,
      SecTrustSetAnchorCertificates(trust, [certificates[2]] as CFArray) == errSecSuccess,
      SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
      SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
      SecTrustSetVerifyDate(trust, date as CFDate) == errSecSuccess,
      SecTrustEvaluateWithError(trust, nil),
      let key = SecTrustCopyKey(trust),
      let raw = SecKeyCopyExternalRepresentation(key, nil) as Data?
    else { return nil }
    return try? P256.Signing.PublicKey(x963Representation: raw)
  }

  private static func bytes(_ text: String) -> Data? {
    let plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    return Data(base64Encoded: plain + String(repeating: "=", count: (4 - plain.count % 4) % 4))
  }

  private static func object(_ text: String) -> [String: Any]? {
    bytes(text).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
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
