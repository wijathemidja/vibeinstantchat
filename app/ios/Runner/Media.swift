import AVFoundation
import Flutter
import ImageIO
import UIKit

/// Prepares photos and plays videos without writing either to storage.
final class MediaBridge: NSObject {
  private let textures: FlutterTextureRegistry
  private var player: MemoryPlayer?

  init(messenger: FlutterBinaryMessenger, textures: FlutterTextureRegistry) {
    self.textures = textures
    super.init()
    FlutterMethodChannel(name: "vibeinstantchat/media", binaryMessenger: messenger)
      .setMethodCallHandler { [weak self] call, result in
        guard let self = self else { return }
        let bytes = (call.arguments as? FlutterStandardTypedData)?.data
        switch (call.method, bytes) {
        case ("photo", let bytes?):
          DispatchQueue.global(qos: .userInitiated).async {
            let small = Self.shrink(bytes)
            DispatchQueue.main.async { result(small.map { FlutterStandardTypedData(bytes: $0) }) }
          }
        case ("frames", let bytes?):
          DispatchQueue.global(qos: .userInitiated).async {
            let frames = Self.frames(bytes).map { FlutterStandardTypedData(bytes: $0) }
            DispatchQueue.main.async { result(frames) }
          }
        case ("play", let bytes?):
          self.player?.stop()
          self.player = MemoryPlayer(bytes, textures: self.textures, ready: result)
        case ("stop", _):
          self.player?.stop()
          self.player = nil
          result(nil)
        default: result(FlutterMethodNotImplemented)
        }
      }
  }

  /// Redraws the picture, which also leaves out where and how it was taken.
  static func shrink(_ data: Data) -> Data? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    for (side, quality) in [(1600, 0.7), (1600, 0.5), (1200, 0.5), (900, 0.4)] {
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: side,
        kCGImageSourceShouldCache: false,
      ]
      guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
        let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: quality)
      else { return nil }
      if jpeg.count <= 400 * 1024 { return jpeg }
    }
    return nil
  }
}

extension MediaBridge {
  /// Pictures from all through a video for the nudity check: 384 pixels
  /// square, RGBA. Empty if the video cannot be read.
  static func frames(_ data: Data) -> [Data] {
    let video = MemoryVideo(data)
    defer { video.wipe() }
    let seconds = video.asset.duration.seconds
    // The camera stops at ten seconds. Anything longer was made by something
    // else, and is refused rather than checked in part.
    guard seconds.isFinite, seconds > 0, seconds <= 11 else { return [] }
    let generator = AVAssetImageGenerator(asset: video.asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 768, height: 768)
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    let count = max(3, Int((seconds / 0.8).rounded(.up)))
    var out: [Data] = []
    for i in 0..<count {
      // Not at fixed moments, which someone could avoid.
      let at = (Double(i) + Double.random(in: 0..<1)) * seconds / Double(count)
      let time = CMTime(seconds: at, preferredTimescale: 600)
      if let image = try? generator.copyCGImage(at: time, actualTime: nil), let p = pixels(image) {
        out.append(p)
      }
    }
    // The sound can last a little longer than the picture.
    return out.count >= count - 1 ? out : []
  }

  private static func pixels(_ image: CGImage) -> Data? {
    let side = 384
    guard
      let c = CGContext(
        data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    c.interpolationQuality = .high
    c.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
    return c.data.map { Data(bytes: $0, count: side * side * 4) }
  }
}

/// Hands iOS the bytes of a video from memory.
final class MemoryVideo: NSObject, AVAssetResourceLoaderDelegate {
  private var data: Data
  private let queue = DispatchQueue(label: "vibeinstantchat.media")
  // Not a real address: it makes iOS ask this object for the bytes.
  let asset = AVURLAsset(url: URL(string: "vibeinstantchat-memory://video.mp4")!)

  init(_ data: Data) {
    self.data = data
    super.init()
    asset.resourceLoader.setDelegate(self, queue: queue)
  }

  func wipe() {
    queue.async { self.data.resetBytes(in: 0..<self.data.count) }
  }

  func resourceLoader(
    _ loader: AVAssetResourceLoader,
    shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
  ) -> Bool {
    if let info = request.contentInformationRequest {
      info.contentType = AVFileType.mp4.rawValue
      info.contentLength = Int64(data.count)
      info.isByteRangeAccessSupported = true
    }
    if let wanted = request.dataRequest {
      let from = min(Int(wanted.currentOffset), data.count)
      let to =
        wanted.requestsAllDataToEndOfResource
        ? data.count : min(Int(wanted.requestedOffset) + wanted.requestedLength, data.count)
      if from < to { wanted.respond(with: data.subdata(in: from..<to)) }
    }
    request.finishLoading()
    return true
  }
}

/// Plays a video straight from memory into a Flutter texture.
final class MemoryPlayer: NSObject, FlutterTexture {
  private let video: MemoryVideo
  private let textures: FlutterTextureRegistry
  private var ready: FlutterResult?
  private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
  ])
  private var player: AVPlayer?
  private var link: CADisplayLink?
  private var watch: NSKeyValueObservation?
  private var texture: Int64 = -1

  init(_ data: Data, textures: FlutterTextureRegistry, ready: @escaping FlutterResult) {
    video = MemoryVideo(data)
    self.textures = textures
    self.ready = ready
    super.init()
    texture = textures.register(self)

    let item = AVPlayerItem(asset: video.asset)
    item.add(output)
    let player = AVPlayer(playerItem: item)
    // Never on a TV or another screen.
    player.allowsExternalPlayback = false
    self.player = player
    // Quiet when the phone is on silent.
    try? AVAudioSession.sharedInstance().setCategory(.ambient)

    watch = item.observe(\.status) { [weak self] item, _ in
      DispatchQueue.main.async { self?.changed(item) }
    }
    let link = CADisplayLink(target: self, selector: #selector(tick))
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  private func changed(_ item: AVPlayerItem) {
    guard let ready = ready, item.status != .unknown else { return }
    self.ready = nil
    guard item.status == .readyToPlay,
      let track = item.asset.tracks(withMediaType: .video).first,
      // Someone else made this file. Turning a strange number into a whole one
      // would crash the app.
      item.duration.seconds.isFinite, track.naturalSize.width > 0, track.naturalSize.height > 0
    else {
      ready(FlutterError(code: "unplayable", message: nil, details: nil))
      return
    }
    let t = track.preferredTransform
    let turn = Int((atan2(t.b, t.a) * 180 / .pi).rounded())
    ready([
      "texture": texture,
      "width": Double(track.naturalSize.width), "height": Double(track.naturalSize.height),
      "quarterTurns": ((turn + 360) % 360) / 90,
      "milliseconds": Int(item.duration.seconds * 1000),
    ])
    player?.play()
  }

  @objc private func tick() {
    if output.hasNewPixelBuffer(forItemTime: output.itemTime(forHostTime: CACurrentMediaTime())) {
      textures.textureFrameAvailable(texture)
    }
  }

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    let time = output.itemTime(forHostTime: CACurrentMediaTime())
    return output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil)
      .map { Unmanaged.passRetained($0) }
  }

  func stop() {
    ready?(FlutterError(code: "stopped", message: nil, details: nil))
    ready = nil
    link?.invalidate()
    watch?.invalidate()
    player?.pause()
    player?.replaceCurrentItem(with: nil)
    player = nil
    textures.unregisterTexture(texture)
    video.wipe()
  }
}
