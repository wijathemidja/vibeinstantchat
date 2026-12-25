import CryptoKit
import Flutter
import Foundation
import MachO

/// Looks for signs that this iPhone is jailbroken or that code was injected
/// into vibeinstantchat. A determined attacker who controls the phone can defeat any
/// such check; this stops ordinary tweaks and tools.
enum Integrity {
  /// The frameworks vibeinstantchat ships with. Everything else is linked statically.
  /// The release build fails if this list and the app disagree.
  static let ownFrameworks: Set<String> = ["App", "Flutter", "tor", "vibeinstantchat_crypto", "objective_c"]

  private static let jailbreakFiles = [
    "/Applications/Cydia.app", "/Applications/Sileo.app", "/Applications/Zebra.app",
    "/Applications/Filza.app", "/Library/MobileSubstrate", "/usr/lib/TweakInject",
    "/usr/lib/libhooker.dylib", "/usr/lib/libsubstitute.dylib", "/usr/lib/libellekit.dylib",
    "/usr/lib/libjailbreak.dylib", "/usr/lib/substrate", "/usr/libexec/cydia",
    "/usr/sbin/frida-server", "/usr/sbin/sshd", "/bin/bash", "/etc/apt",
    "/private/var/lib/apt", "/private/var/lib/cydia", "/private/var/lib/dpkg", "/var/jb",
    "/var/binpack", "/.bootstrapped", "/.installed_unc0ver", "/.procursus_strapped",
  ]

  private static let hostileNames = [
    "frida", "substrate", "substitute", "libhooker", "ellekit", "tweakinject", "tweakloader",
    "cycript", "systemhook", "roothide", "sslkillswitch", "libjailbreak", "/var/jb/",
  ]

  /// Short descriptions of what was found, empty on a healthy phone.
  static func problems() -> [String] {
    #if targetEnvironment(simulator)
      return []
    #else
      var found: [String] = []
      if let file = jailbreakFiles.first(where: { access($0, F_OK) == 0 }) {
        found.append("jailbreak file \(file)")
      }
      if escapedSandbox() { found.append("sandbox is open") }
      if let image = foreignImage() { found.append("injected code \(image)") }
      let foreign = String(cString: vibeinstantchat_foreign_library())
      if !foreign.isEmpty { found.append("injected code \(foreign)") }
      if let name = changedLibrary() { found.append("changed library \(name)") }
      if getenv("DYLD_INSERT_LIBRARIES") != nil { found.append("injected libraries") }
      #if !DEBUG
        if traced() { found.append("debugger attached") }
      #endif
      return found
    #endif
  }

  private static func escapedSandbox() -> Bool {
    let path = "/private/vibeinstantchat-\(UUID().uuidString)"
    let file = open(path, O_CREAT | O_WRONLY, 0o600)
    guard file >= 0 else { return false }
    close(file)
    unlink(path)
    return true
  }

  /// iOS itself loads only from the system and from inside the app.
  private static func foreignImage() -> String? {
    func plain(_ path: String) -> String {
      path.hasPrefix("/private/var/") ? String(path.dropFirst("/private".count)) : path
    }
    let bundle = plain(Bundle.main.bundlePath) + "/"
    let own = plain(Bundle.main.executablePath ?? "")
    for i in 0..<_dyld_image_count() {
      guard let raw = _dyld_get_image_name(i) else { continue }
      let path = plain(String(cString: raw)), low = path.lowercased()
      let name = (path as NSString).lastPathComponent
      if hostileNames.contains(where: low.contains) { return name }
      if path.hasPrefix(bundle) {
        if path == own { continue }
        let rest = path.dropFirst(bundle.count).split(separator: "/")
        if rest.count >= 2, rest[0] == "Frameworks", rest[1].hasSuffix(".framework"),
          ownFrameworks.contains(String(rest[1].dropLast(".framework".count)))
        {
          continue
        }
        return name
      }
      if path.hasPrefix("/var/") { return name }
    }
    return nil
  }

  /// Compares the code now in memory with the fingerprints from the build, so
  /// it notices a swapped library and one that was patched after loading.
  private static func changedLibrary() -> String? {
    let measured = measure()
    for entry in String(cString: vibeinstantchat_fingerprints()).split(separator: ";") {
      let parts = entry.split(separator: "=")
      // Libraries that are not loaded yet are checked once they are.
      guard parts.count == 2, let now = measured[String(parts[0])] else { continue }
      if now != parts[1] { return String(parts[0]) }
    }
    return nil
  }

  /// SHA-256 of the machine code of each of vibeinstantchat's libraries in memory.
  static func measure() -> [String: String] {
    var result: [String: String] = [:]
    for i in 0..<_dyld_image_count() {
      guard let raw = _dyld_get_image_name(i), let header = _dyld_get_image_header(i) else { continue }
      let path = String(cString: raw), name = (path as NSString).lastPathComponent
      guard path.hasSuffix(".app/Frameworks/\(name).framework/\(name)"), ownFrameworks.contains(name)
      else { continue }
      var size: UInt = 0
      let start = UnsafeRawPointer(header).assumingMemoryBound(to: mach_header_64.self)
      guard let code = getsectiondata(start, "__TEXT", "__text", &size) else {
        result[name] = "none"
        continue
      }
      let digest = SHA256.hash(data: UnsafeRawBufferPointer(start: code, count: Int(size)))
      result[name] = digest.map { String(format: "%02x", $0) }.joined()
    }
    return result
  }

  private static func traced() -> Bool {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return false }
    return info.kp_proc.p_flag & P_TRACED != 0
  }
}

final class IntegrityBridge: NSObject {
  init(messenger: FlutterBinaryMessenger) {
    super.init()
    FlutterMethodChannel(name: "vibeinstantchat/integrity", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        // Hashing takes a moment, so not on the main thread.
        DispatchQueue.global(qos: .userInitiated).async {
          let answer: Any = call.method == "measure" ? Integrity.measure() : Integrity.problems()
          DispatchQueue.main.async { result(answer) }
        }
      }
  }
}
