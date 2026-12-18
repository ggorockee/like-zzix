// [LikeZZIX] 카메라 뷰티(피부 보정). 원본 플러그인에는 없는 파일.
//
// Android(LikeZzixEffect.java + LikeZzixPreviewRenderer.java)와 같은 동작을 Core Image(Metal)로 한다.
// 얼굴 점·피부 영역은 MediaPipe(LikeZzixFaceTracker), 보정 계산은 LikeZzixBeauty 커널.
// 1.2.1 부터 색감 필터(LUT)는 없다.

import CoreImage
import CoreVideo
import Flutter
import ImageIO
import QuartzCore
import UIKit

/// 앱(Dart) 채널 "likezzix/camera_effect":
/// - setEnabled(bool): 끄기 스위치 (Remote Config camera_filter_enabled)
/// - setBeauty(double): 뷰티 세기 0~1. 0 이면 얼굴 인식도 하지 않는다
/// - setFilter: 색감 필터는 없어졌다. 옛 앱 코드와 맞추려고 성공만 돌려준다
/// - applyToPhoto({path, ratio, id, beauty}): 찍은 사진에 같은 뷰티 + 비율 자르기 → 새 경로.
///   beauty 가 true 면 지금 미리보기 세기를 쓴다
/// 네이티브 → 앱: failed({stage, message})
final class LikeZzixEffect: NSObject {
  static let shared = LikeZzixEffect()

  /// 얼굴 인식용 작은 이미지의 긴 변 (Android 와 같음)
  static let detectSize: CGFloat = 480
  /// 사진 인식용 긴 변
  static let photoDetectSize: CGFloat = 1024
  // Android LikeZzixPreviewRenderer 와 같은 따라가기
  private static let smooth: Float = 0.75
  private static let fade: Float = 0.15

  private let lock = NSLock()
  private var enabled = true
  private var beauty: Float = 0
  /// Flutter 에셋의 모델 경로 (앱 번들 안)
  private var faceModelPath: String?
  private var skinModelPath: String?

  // 미리보기 전용 (Flutter 래스터 스레드에서만 쓴다)
  private var pool: CVPixelBufferPool?
  private var poolSize = CGSize.zero
  private var detectPool: CVPixelBufferPool?
  private var detectPoolSize = CGSize.zero
  private var tracker: LikeZzixFaceTracker?
  private var lastSeq = 0
  private var target: [Float]?
  private var shown: [Float]?
  private var presence: Float = 0
  /// 피부 영역과 그때의 얼굴 값 (미리보기 크기 기준)
  private var skin: LikeZzixBeauty.SkinMask?
  private var skinPose: [Float]?
  private var lastSkinSeq = 0
  private var frameSize = CGSize.zero
  private var reportedPreviewError = false
  private var reportedFaceError = false

  private lazy var context = CIContext(options: [.cacheIntermediates: false])
  private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
  private let photoQueue = DispatchQueue(label: "likezzix.effect.photo", qos: .userInitiated)
  private var channel: FlutterMethodChannel?

  func attach(messenger: FlutterBinaryMessenger, faceModelPath: String?, skinModelPath: String?) {
    self.faceModelPath = faceModelPath
    self.skinModelPath = skinModelPath
    let channel = FlutterMethodChannel(name: "likezzix/camera_effect", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = channel
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "setEnabled":
      lock.lock()
      enabled = (call.arguments as? Bool) ?? false
      lock.unlock()
      result(nil)
    case "setBeauty":
      lock.lock()
      beauty = min(1, max(0, (call.arguments as? NSNumber)?.floatValue ?? 0))
      lock.unlock()
      result(nil)
    case "setFilter":
      result(nil)
    case "applyToPhoto":
      applyToPhoto(call.arguments as? [String: Any] ?? [:], result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private var level: Float {
    lock.lock()
    defer { lock.unlock() }
    return enabled ? beauty : 0
  }

  private var ready: Bool {
    faceModelPath != nil && skinModelPath != nil && LikeZzixBeauty.available
  }

  // MARK: 미리보기

  /// 미리보기 프레임에 뷰티를 입힌다. 보정할 게 없으면 그대로 돌려준다. Flutter 래스터 스레드에서 호출.
  /// iOS 미리보기 버퍼는 이미 바로 서 있고 전면 카메라는 거울(보이는 그대로)이다.
  func process(_ buffer: CVPixelBuffer) -> CVPixelBuffer {
    let level = self.level
    let width = CVPixelBufferGetWidth(buffer)
    let height = CVPixelBufferGetHeight(buffer)
    guard level > 0, ready else {
      reset()
      return buffer
    }
    let size = CGSize(width: width, height: height)
    if size != frameSize {
      // 크기가 바뀌면(카메라 전환·해상도) 이전 얼굴은 쓸 수 없다
      reset()
      frameSize = size
    }
    let source = CIImage(cvPixelBuffer: buffer)
    detect(source, width: width, height: height)
    follow()

    guard let shown, presence > 0, let skin, let skinPose,
      let matrix = LikeZzixFaceShape.skinMatrix(cur: shown, old: skinPose, width: width, height: height),
      let image = LikeZzixBeauty.apply(
        to: source, face: shown, strength: level * presence, skin: skin, skinMatrix: matrix)
    else { return buffer }

    guard let output = dequeue(&pool, &poolSize, width: width, height: height) else { return buffer }
    context.render(image, to: output, bounds: CGRect(origin: .zero, size: size), colorSpace: sRGB)
    return output
  }

  /// 얼굴 인식이 쉬고 있으면 작은 이미지를 넘기고, 새 결과가 있으면 받아 둔다.
  private func detect(_ source: CIImage, width: Int, height: Int) {
    if tracker == nil, let face = faceModelPath, let skinPath = skinModelPath {
      tracker = LikeZzixFaceTracker(faceModelPath: face, skinModelPath: skinPath) {
        [weak self] stage, message in
        self?.reportFailure(stage: stage, message: message)
      }
    }
    guard let tracker else { return }
    if tracker.wantsFrame {
      let scale = min(1, Self.detectSize / CGFloat(max(width, height)))
      let w = Int((CGFloat(width) * scale).rounded())
      let h = Int((CGFloat(height) * scale).rounded())
      if let small = dequeue(&detectPool, &detectPoolSize, width: w, height: h) {
        context.render(
          source.transformed(by: CGAffineTransform(scaleX: CGFloat(w) / CGFloat(width), y: CGFloat(h) / CGFloat(height))),
          to: small, bounds: CGRect(x: 0, y: 0, width: w, height: h), colorSpace: sRGB)
        tracker.submit(small)
      }
    }
    if let result = tracker.latest, result.seq != lastSeq {
      lastSeq = result.seq
      target = result.landmarks.flatMap { LikeZzixFaceShape.compute($0, width: width, height: height) }
    }
    if let result = tracker.latestSkin, result.seq != lastSkinSeq,
      let pose = LikeZzixFaceShape.compute(result.landmarks, width: width, height: height)
    {
      lastSkinSeq = result.seq
      skin = result.mask
      skinPose = pose
    }
  }

  /// 인식은 몇 프레임 늦게 오므로 보이는 값이 목표를 빠르게 따라가게 하고, 얼굴이 사라지면 서서히 뺀다.
  private func follow() {
    if let target {
      if var s = shown, s.count == target.count {
        for i in s.indices { s[i] += (target[i] - s[i]) * Self.smooth }
        shown = s
      } else {
        shown = target
      }
      presence = min(1, presence + Self.fade)
    } else {
      presence = max(0, presence - Self.fade)
      if presence <= 0 { shown = nil }
    }
  }

  private func reset() {
    target = nil
    shown = nil
    presence = 0
    skin = nil
    skinPose = nil
  }

  private func dequeue(
    _ pool: inout CVPixelBufferPool?, _ poolSize: inout CGSize, width: Int, height: Int
  ) -> CVPixelBuffer? {
    let size = CGSize(width: width, height: height)
    if pool == nil || poolSize != size {
      let attributes: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        kCVPixelBufferMetalCompatibilityKey as String: true,
      ]
      var newPool: CVPixelBufferPool?
      CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &newPool)
      pool = newPool
      poolSize = size
    }
    guard let pool else {
      if !reportedPreviewError {
        reportedPreviewError = true
        reportFailure(stage: "preview_draw", message: "픽셀 버퍼 풀 생성 실패")
      }
      return nil
    }
    var out: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
    return out
  }

  // MARK: 사진

  private func applyToPhoto(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let path = args["path"] as? String, let ratio = args["ratio"] as? Double else {
      result(FlutterError(code: "bad_args", message: "path·ratio 필요", details: nil))
      return
    }
    let level = (args["beauty"] as? Bool) == true ? self.level : 0
    photoQueue.async { [self] in
      do {
        let out = try renderPhoto(path: path, ratio: ratio, level: level)
        DispatchQueue.main.async { result(out) }
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(code: "photo_failed", message: "\(error)", details: nil))
        }
      }
    }
  }

  private struct PhotoError: Error, CustomStringConvertible {
    let description: String
  }

  /// EXIF 회전 반영 → 뷰티 → 뷰파인더 비율로 가운데 자르기(Dart PhotoCropper.region 과 같은 계산) → JPEG.
  /// 뷰티는 사진에서 얼굴·피부를 다시 찾는다. 못 찾으면 뷰티만 빼고 저장한다.
  private func renderPhoto(path: String, ratio: Double, level: Float) throws -> String {
    let url = URL(fileURLWithPath: path)
    guard var source = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
      throw PhotoError(description: "사진을 읽지 못함")
    }
    let extent = source.extent.integral
    if level > 0 { source = beautifyPhoto(source, extent: extent, level: level) }
    let width = Int(extent.width)
    let height = Int(extent.height)
    let current = Double(width) / Double(height)
    var w = width
    var h = height
    if abs(current - ratio) >= 0.01 {
      w = current > ratio ? Int((Double(height) * ratio).rounded()) : width
      h = current > ratio ? height : Int((Double(width) / ratio).rounded())
    }
    let left = (width - w) / 2
    let top = (height - h) / 2
    // Core Image 는 아래가 원점
    let rect = CGRect(
      x: extent.minX + CGFloat(left), y: extent.minY + CGFloat(height - top - h),
      width: CGFloat(w), height: CGFloat(h))
    let output = source.cropped(to: rect)
      .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))

    let outURL = url.deletingPathExtension().appendingPathExtension("fx.jpg")
    let quality = kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption
    try context.writeJPEGRepresentation(
      of: output, to: outURL, colorSpace: sRGB, options: [quality: 0.95])
    return outURL.path
  }

  /// 바로 선 사진 [source] 에서 얼굴·피부를 찾아 뷰티를 입힌다. 없거나 실패하면 그대로 (실패는 기록).
  private func beautifyPhoto(_ source: CIImage, extent: CGRect, level: Float) -> CIImage {
    guard let facePath = faceModelPath, let skinPath = skinModelPath, LikeZzixBeauty.available
    else { return source }
    do {
      // 인식은 긴 변 1024 로 줄여서 (얼굴 점은 0~1 이라 원본 크기로 바로 옮길 수 있다)
      let scale = min(1, Self.photoDetectSize / max(extent.width, extent.height))
      let small = source.transformed(
        by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
          .concatenating(CGAffineTransform(scaleX: scale, y: scale)))
      guard let image = context.createCGImage(small, from: small.extent.integral, format: .RGBA8, colorSpace: sRGB)
      else { throw PhotoError(description: "얼굴 인식용 이미지 생성 실패") }
      guard let landmarks = try LikeZzixFaceTracker.detectStill(image, modelPath: facePath),
        let face = LikeZzixFaceShape.compute(
          landmarks, width: Int(extent.width), height: Int(extent.height))
      else { return source }
      let skin = try LikeZzixFaceTracker.segmentStill(image, modelPath: skinPath)
      guard
        let matrix = LikeZzixFaceShape.skinMatrix(
          cur: face, old: face, width: Int(extent.width), height: Int(extent.height)),
        let out = LikeZzixBeauty.apply(
          to: source, face: face, strength: level, skin: skin, skinMatrix: matrix)
      else { throw PhotoError(description: "뷰티 적용 실패") }
      return out
    } catch {
      reportFailure(stage: "photo_face", message: "\(error)", once: false)
      return source
    }
  }

  // MARK: 도우미

  /// [once] 면 앱 실행 중 한 번만 보낸다 (프레임마다 실패할 수 있는 단계).
  private func reportFailure(stage: String, message: String, once: Bool = true) {
    if once {
      lock.lock()
      let already = reportedFaceError
      reportedFaceError = true
      lock.unlock()
      if already { return }
    }
    NSLog("[LikeZzixEffect] \(stage) 실패: \(message)")
    DispatchQueue.main.async { [weak self] in
      self?.channel?.invokeMethod("failed", arguments: ["stage": stage, "message": message])
    }
  }
}
