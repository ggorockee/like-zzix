// [LikeZZIX] 카메라 색감 필터(LUT). 원본 플러그인에는 없는 파일.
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
/// - applyToPhoto({path, ratio, id}): 찍은 사진에 같은 필터 + 비율 자르기 → 새 경로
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

  // 미리보기 전용 (Flutter 래스터 스레드에서만 쓴다)
  private var previewFilter: CIFilter?
  private var previewFilterId: String?
  private var pool: CVPixelBufferPool?
  private var poolSize = CGSize.zero
  private var reportedPreviewError = false

  private lazy var context = CIContext(options: [.cacheIntermediates: false])
  private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
  private let photoQueue = DispatchQueue(label: "likezzix.effect.photo", qos: .userInitiated)
  private var channel: FlutterMethodChannel?

  func attach(messenger: FlutterBinaryMessenger) {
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

  /// 미리보기 프레임에 필터를 입힌다. 꺼져 있거나 원본이면 그대로 돌려준다. Flutter 래스터 스레드에서 호출.
  func process(_ buffer: CVPixelBuffer) -> CVPixelBuffer {
    lock.lock()
    let id = enabled ? currentId : nil
    let cube = id.flatMap { cubes[$0] }
    lock.unlock()
    guard let id, let cube else { return buffer }

    if previewFilterId != id {
      previewFilter = makeFilter(cube)
      previewFilterId = id
    }
    guard let filter = previewFilter else { return buffer }

    let width = CVPixelBufferGetWidth(buffer)
    let height = CVPixelBufferGetHeight(buffer)
    guard let output = dequeueBuffer(width: width, height: height) else { return buffer }

    filter.setValue(CIImage(cvPixelBuffer: buffer), forKey: kCIInputImageKey)
    guard let image = filter.outputImage else { return buffer }
    context.render(
      image, to: output, bounds: CGRect(x: 0, y: 0, width: width, height: height),
      colorSpace: sRGB)
    return output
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
    guard let cube else {
      result(FlutterError(code: "no_lut", message: "불러오지 않은 필터: \(id)", details: nil))
      return
    }
    photoQueue.async { [self] in
      do {
        let out = try renderPhoto(path: path, ratio: ratio, cube: cube)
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

  /// EXIF 회전 반영 → 뷰파인더 비율로 가운데 자르기(Dart PhotoCropper.region 과 같은 계산) → LUT → JPEG.
  private func renderPhoto(path: String, ratio: Double, cube: Data) throws -> String {
    let url = URL(fileURLWithPath: path)
    guard let source = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
      throw PhotoError(description: "사진을 읽지 못함")
    }
    let extent = source.extent.integral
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

    guard let filter = makeFilter(cube) else { throw PhotoError(description: "필터 생성 실패") }
    filter.setValue(cropped, forKey: kCIInputImageKey)
    guard let output = filter.outputImage else { throw PhotoError(description: "필터 결과 없음") }

    let outURL = url.deletingPathExtension().appendingPathExtension("fx.jpg")
    let quality = kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption
    try context.writeJPEGRepresentation(
      of: output, to: outURL, colorSpace: sRGB, options: [quality: 0.95])
    return outURL.path
  }

  // MARK: 도우미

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
