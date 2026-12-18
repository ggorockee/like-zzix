// [LikeZZIX] 카메라 색감 필터(LUT)와 얼굴 선(턱선) 보정. 원본 플러그인에는 없는 파일.
//
// OpenGL ES 는 iOS 에서 폐기 예정이라 Core Image(Metal)로 같은 LUT PNG 를 적용한다.
// Android(LikeZzixLutProgram.java)와 같은 배치: 512×512, 64단계, 8×8 칸.
// 칸 번호 = 파랑, 칸 안의 가로 = 빨강, 세로(위에서 아래) = 초록. 색 공간은 sRGB 값 그대로.

import CoreImage
import CoreVideo
import Flutter
import ImageIO
import UIKit

/// 앱(Dart) 채널 "likezzix/camera_effect":
/// - setEnabled(bool): 끄기 스위치
/// - setFilter({id, lut}): 지금 필터. lut 은 PNG 바이트, 원본이면 null
/// - setFaceSlim({strength, boosts}): 얼굴 선 기본 세기 0~1 과 턱선 점 10개의 문지른 세기.
///   기본 세기가 0 이면 얼굴 인식도 하지 않는다
/// - rub({x, y, front}): 미리보기에 보이는 위치(0~1)를 문질렀다 → 새 boosts (얼굴이 없거나 멀면 null)
/// - applyToPhoto({path, ratio, id, slim}): 찍은 사진에 같은 필터·얼굴 선 + 비율 자르기 → 새 경로.
///   id 가 original 이면 색은 그대로, slim 이 true 면 지금 얼굴 선 값을 쓴다
/// 네이티브 → 앱: failed({stage, message})
final class LikeZzixEffect: NSObject {
  static let shared = LikeZzixEffect()

  static let lutSize = 512
  static let cubeDimension = 64

  private let lock = NSLock()
  private var enabled = true
  /// 지금 필터 id. nil 이면 원본.
  private var currentId: String?
  /// id → CIColorCube 데이터 (64³ × RGBA float)
  private var cubes: [String: Data] = [:]
  /// 얼굴 선 보정 세기 0~1
  private var faceSlim: Float = 0
  /// 턱선 점별 문지른 세기 (LikeZzixFaceShape.jaw 순서)
  private var boosts = [Float](repeating: 0, count: LikeZzixFaceShape.points)
  /// 미리보기에서 마지막으로 찾은 얼굴 (버퍼 0~1, 보이는 그대로) 과 버퍼 가로/세로 비율
  private var faceLandmarks: [Float]?
  private var faceAspect: Float = 1
  /// 한 번 문지를 때 올리는 세기 (앱이 초당 약 30번 보낸다)
  private static let rubStep: Float = 0.03
  /// Flutter 에셋의 얼굴 모델 경로 (앱 번들 안)
  private var faceModelPath: String?

  // 미리보기 전용 (Flutter 래스터 스레드에서만 쓴다)
  private var previewFilter: CIFilter?
  private var previewFilterId: String?
  private var pool: CVPixelBufferPool?
  private var poolSize = CGSize.zero
  private var reportedPreviewError = false

  // 얼굴 선 (래스터 스레드에서만 쓴다). Android LikeZzixPreviewRenderer 와 같은 부드럽게 따라가기.
  private static let smooth: Float = 0.5
  private static let fade: Float = 0.15
  private var tracker: LikeZzixFaceTracker?
  private var lastSeq = 0
  private var targetShape: LikeZzixFaceShape.Shape?
  private var shownShape: LikeZzixFaceShape.Shape?
  private var presence: Float = 0
  private var reportedFaceError = false

  private lazy var context = CIContext(options: [.cacheIntermediates: false])
  private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
  private let photoQueue = DispatchQueue(label: "likezzix.effect.photo", qos: .userInitiated)
  private var channel: FlutterMethodChannel?

  func attach(messenger: FlutterBinaryMessenger, faceModelPath: String?) {
    self.faceModelPath = faceModelPath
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
    case "setFilter":
      setFilter(call.arguments as? [String: Any] ?? [:], result: result)
    case "setFaceSlim":
      let args = call.arguments as? [String: Any] ?? [:]
      let values = (args["boosts"] as? [NSNumber]) ?? []
      lock.lock()
      faceSlim = min(1, max(0, (args["strength"] as? NSNumber)?.floatValue ?? 0))
      boosts = (0..<LikeZzixFaceShape.points).map { i in
        i < values.count ? min(LikeZzixFaceShape.maxBoost, max(0, values[i].floatValue)) : 0
      }
      lock.unlock()
      result(nil)
    case "rub":
      let args = call.arguments as? [String: Any] ?? [:]
      guard let x = (args["x"] as? NSNumber)?.floatValue,
        let y = (args["y"] as? NSNumber)?.floatValue
      else {
        result(nil)
        return
      }
      // iOS 미리보기 버퍼는 전면 카메라도 이미 보이는 그대로(거울)라서 좌표를 뒤집지 않는다
      lock.lock()
      var next = boosts
      let changed =
        faceSlim > 0
        && faceLandmarks.map {
          LikeZzixFaceShape.rub(
            $0, aspect: faceAspect, a: x, b: y, boosts: &next, step: Self.rubStep)
        } ?? false
      if changed { boosts = next }
      lock.unlock()
      result(changed ? next.map { Double($0) } : nil)
    case "applyToPhoto":
      applyToPhoto(call.arguments as? [String: Any] ?? [:], result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func setFilter(_ args: [String: Any], result: FlutterResult) {
    guard let id = args["id"] as? String else {
      result(FlutterError(code: "bad_args", message: "id 없음", details: nil))
      return
    }
    if let typed = args["lut"] as? FlutterStandardTypedData {
      guard let cube = Self.cubeData(fromPNG: typed.data) else {
        result(
          FlutterError(
            code: "bad_lut", message: "LUT 는 \(Self.lutSize)×\(Self.lutSize) PNG 여야 함: \(id)",
            details: nil))
        return
      }
      lock.lock()
      cubes[id] = cube
      currentId = id
      lock.unlock()
    } else {
      lock.lock()
      currentId = cubes[id] == nil ? nil : id  // 원본이면 nil
      lock.unlock()
    }
    result(nil)
  }

  /// 미리보기 프레임에 얼굴 선·필터를 입힌다. 둘 다 없으면 그대로 돌려준다. Flutter 래스터 스레드에서 호출.
  func process(_ buffer: CVPixelBuffer) -> CVPixelBuffer {
    lock.lock()
    let id = enabled ? currentId : nil
    let cube = id.flatMap { cubes[$0] }
    let strengths = enabled ? LikeZzixFaceShape.strengths(base: faceSlim, boosts: boosts) : nil
    lock.unlock()
    let face = updateFace(buffer, on: strengths != nil)
    if cube == nil && face == nil { return buffer }

    var image = CIImage(cvPixelBuffer: buffer)
    if let face, let strengths {
      image = LikeZzixFaceShape.apply(
        face.shape, strengths: strengths, scale: face.presence, to: image)
    }
    if let id, let cube {
      if previewFilterId != id {
        previewFilter = makeFilter(cube)
        previewFilterId = id
      }
      if let filter = previewFilter {
        filter.setValue(image, forKey: kCIInputImageKey)
        image = filter.outputImage ?? image
      }
    }

    let width = CVPixelBufferGetWidth(buffer)
    let height = CVPixelBufferGetHeight(buffer)
    guard let output = dequeueBuffer(width: width, height: height) else { return buffer }
    context.render(
      image, to: output, bounds: CGRect(x: 0, y: 0, width: width, height: height),
      colorSpace: sRGB)
    return output
  }

  /// 얼굴 인식을 돌리고 이번 프레임의 얼굴 선 보정 값을 정한다. 인식은 몇 프레임 늦게 오므로 점을 절반씩
  /// 따라가게 하고, 얼굴이 사라지면 보정이 서서히 빠진다.
  private func updateFace(_ buffer: CVPixelBuffer, on: Bool)
    -> (shape: LikeZzixFaceShape.Shape, presence: Float)?
  {
    if on, let path = faceModelPath, LikeZzixFaceShape.kernel != nil {
      if tracker == nil {
        tracker = LikeZzixFaceTracker(modelPath: path) { [weak self] message in
          self?.reportFailureOnce(stage: "face_detect", message: message)
        }
      }
      tracker?.submit(buffer)
      if let result = tracker?.latest, result.seq != lastSeq {
        lastSeq = result.seq
        targetShape = result.landmarks.flatMap {
          LikeZzixFaceShape.compute($0, width: Float(result.width), height: Float(result.height))
        }
        // 문지르기가 쓸 수 있게 알린다
        lock.lock()
        faceLandmarks = result.landmarks
        faceAspect = Float(result.width) / Float(max(1, result.height))
        lock.unlock()
      }
    } else {
      targetShape = nil
      lock.lock()
      faceLandmarks = nil
      lock.unlock()
    }

    if let target = targetShape {
      if var shown = shownShape, shown.centers.count == target.centers.count {
        let k = Self.smooth
        for i in shown.centers.indices {
          shown.centers[i] += (target.centers[i] - shown.centers[i]) * k
          shown.moves[i] += (target.moves[i] - shown.moves[i]) * k
        }
        shown.radius += (target.radius - shown.radius) * k
        shownShape = shown
      } else {
        shownShape = target
      }
      presence = min(1, presence + Self.fade)
    } else {
      presence = max(0, presence - Self.fade)
      if presence <= 0 { shownShape = nil }
    }
    guard let shown = shownShape, presence > 0 else { return nil }
    return (shown, presence)
  }

  private func dequeueBuffer(width: Int, height: Int) -> CVPixelBuffer? {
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
      reportPreviewFailureOnce("픽셀 버퍼 풀 생성 실패")
      return nil
    }
    var out: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
    return out
  }

  private func makeFilter(_ cube: Data) -> CIFilter? {
    let filter = CIFilter(name: "CIColorCubeWithColorSpace")
    filter?.setValue(Self.cubeDimension, forKey: "inputCubeDimension")
    filter?.setValue(cube, forKey: "inputCubeData")
    filter?.setValue(sRGB, forKey: "inputColorSpace")
    if filter == nil { reportPreviewFailureOnce("CIColorCubeWithColorSpace 없음") }
    return filter
  }

  // MARK: 사진

  private func applyToPhoto(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let path = args["path"] as? String, let ratio = args["ratio"] as? Double,
      let id = args["id"] as? String
    else {
      result(FlutterError(code: "bad_args", message: "path·ratio·id 필요", details: nil))
      return
    }
    lock.lock()
    let cube = cubes[id]
    lock.unlock()
    if cube == nil && id != "original" {
      result(FlutterError(code: "no_lut", message: "불러오지 않은 필터: \(id)", details: nil))
      return
    }
    lock.lock()
    let slim =
      (args["slim"] as? Bool) == true
      ? LikeZzixFaceShape.strengths(base: faceSlim, boosts: boosts) : nil
    lock.unlock()
    photoQueue.async { [self] in
      do {
        let out = try renderPhoto(path: path, ratio: ratio, cube: cube, slim: slim)
        DispatchQueue.main.async { result(out) }
      } catch {
        DispatchQueue.main.async {
          result(
            FlutterError(code: "photo_failed", message: "\(error)", details: nil))
        }
      }
    }
  }

  private struct PhotoError: Error, CustomStringConvertible {
    let description: String
  }

  /// EXIF 회전 반영 → 얼굴 선 → 뷰파인더 비율로 가운데 자르기(Dart PhotoCropper.region 과 같은 계산) → LUT → JPEG.
  /// 얼굴 선은 사진에서 얼굴을 다시 찾는다. 못 찾으면 얼굴 선만 빼고 저장한다.
  private func renderPhoto(path: String, ratio: Double, cube: Data?, slim: [Float]?) throws
    -> String
  {
    let url = URL(fileURLWithPath: path)
    guard var source = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
      throw PhotoError(description: "사진을 읽지 못함")
    }
    let extent = source.extent.integral
    if let slim { source = slimFace(source, extent: extent, strengths: slim) }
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
    let cropped = source.cropped(to: rect)
      .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))

    var output = cropped
    if let cube {
      guard let filter = makeFilter(cube) else { throw PhotoError(description: "필터 생성 실패") }
      filter.setValue(cropped, forKey: kCIInputImageKey)
      guard let filtered = filter.outputImage else { throw PhotoError(description: "필터 결과 없음") }
      output = filtered
    }

    let outURL = url.deletingPathExtension().appendingPathExtension("fx.jpg")
    let quality = kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption
    try context.writeJPEGRepresentation(
      of: output, to: outURL, colorSpace: sRGB, options: [quality: 0.95])
    return outURL.path
  }

  /// 바로 선 사진 [source] 에서 얼굴을 찾아 턱선을 당긴다. 얼굴이 없거나 인식이 실패하면 그대로(실패는 기록).
  private func slimFace(_ source: CIImage, extent: CGRect, strengths: [Float]) -> CIImage {
    guard let path = faceModelPath, LikeZzixFaceShape.kernel != nil else { return source }
    do {
      // 인식은 긴 변 1024 로 줄여서 (얼굴 점은 0~1 이라 원본 크기로 바로 옮길 수 있다)
      let scale = min(1, 1024 / max(extent.width, extent.height))
      let small = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
      guard let image = context.createCGImage(small, from: small.extent) else {
        throw PhotoError(description: "얼굴 인식용 이미지 생성 실패")
      }
      guard let landmarks = try LikeZzixFaceTracker.detectStill(image, modelPath: path),
        let shape = LikeZzixFaceShape.compute(
          landmarks, width: Float(extent.width), height: Float(extent.height),
          originX: Float(extent.minX), originY: Float(extent.minY))
      else { return source }
      return LikeZzixFaceShape.apply(shape, strengths: strengths, scale: 1, to: source)
    } catch {
      reportFailureOnce(stage: "photo_face", message: "\(error)", once: false)
      return source
    }
  }

  // MARK: 도우미

  /// [once] 면 앱 실행 중 한 번만 보낸다 (프레임마다 실패할 수 있는 단계).
  private func reportFailureOnce(stage: String, message: String, once: Bool = true) {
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

  private func reportPreviewFailureOnce(_ message: String) {
    if reportedPreviewError { return }
    reportedPreviewError = true
    DispatchQueue.main.async { [weak self] in
      self?.channel?.invokeMethod("failed", arguments: ["stage": "preview_draw", "message": message])
    }
  }

  /// 512×512 LUT PNG → CIColorCube 데이터 (빨강이 가장 빨리 바뀌고, 그다음 초록, 파랑 순).
  static func cubeData(fromPNG data: Data) -> Data? {
    guard let image = UIImage(data: data)?.cgImage, image.width == lutSize,
      image.height == lutSize
    else { return nil }
    var pixels = [UInt8](repeating: 0, count: lutSize * lutSize * 4)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
      guard
        let ctx = CGContext(
          data: raw.baseAddress, width: lutSize, height: lutSize, bitsPerComponent: 8,
          bytesPerRow: lutSize * 4, space: space,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: lutSize, height: lutSize))
      return true
    }
    guard drawn else { return nil }
    let n = cubeDimension
    var cube = [Float](repeating: 0, count: n * n * n * 4)
    var i = 0
    for b in 0..<n {
      let tileX = (b % 8) * n
      let tileY = (b / 8) * n
      for g in 0..<n {
        for r in 0..<n {
          // CGContext 메모리는 첫 줄이 이미지 맨 위
          let offset = ((tileY + g) * lutSize + tileX + r) * 4
          cube[i] = Float(pixels[offset]) / 255
          cube[i + 1] = Float(pixels[offset + 1]) / 255
          cube[i + 2] = Float(pixels[offset + 2]) / 255
          cube[i + 3] = 1
          i += 4
        }
      }
    }
    return cube.withUnsafeBufferPointer { Data(buffer: $0) }
  }
}
