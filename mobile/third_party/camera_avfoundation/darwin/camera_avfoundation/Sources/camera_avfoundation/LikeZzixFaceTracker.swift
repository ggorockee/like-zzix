// [LikeZZIX] MediaPipe 로 얼굴 점(478개)과 피부 영역을 찾는다. 원본 플러그인에는 없는 파일.
// Android LikeZzixFaceTracker.java 와 같은 구조다.

import CoreGraphics
import CoreVideo
import Foundation
import MediaPipeTasksVision
import QuartzCore

/// 미리보기용 얼굴 인식. 래스터 스레드가 작은 바로 선 이미지를 넘기면 두 전용 큐가 따로 처리한다.
/// - 얼굴 점 (Face Landmarker, 수십 ms): 쉬고 있으면 매 프레임. 보정 위치가 얼굴을 바로 따라가게.
/// - 피부 영역 (Image Segmenter, 셀피 다중 분류 모델): `skinInterval` 마다 한 번. 같은 프레임의 얼굴 점도 같이
///   돌려주므로 그때 자세와 지금 자세로 피부 영역을 얼굴에 붙여 움직인다 (LikeZzixFaceShape.skinMatrix).
///   매 프레임 돌리면 CPU 를 다 써서 미리보기가 끊긴다.
/// 앞 프레임을 처리하는 동안 들어온 프레임은 넘기지 않는다(버림). CPU 로 실행한다 (GPU 위임은 기기별 문제가 있다).
final class LikeZzixFaceTracker {
  /// 얼굴 점 결과. landmarks 는 (x0, y0, x1, y1, …) 이미지 0~1, 얼굴이 없으면 nil.
  struct Result {
    let landmarks: [Float]?
    let seq: Int
  }

  /// 피부 영역 결과. 같은 프레임의 얼굴 점과 함께 (얼굴이 없던 프레임은 만들지 않는다).
  struct SkinResult {
    let landmarks: [Float]
    let mask: LikeZzixBeauty.SkinMask
    let seq: Int
    let elapsedMs: Int
  }

  /// 피부 영역을 다시 구하는 간격 (초)
  static let skinInterval: CFTimeInterval = 0.4

  private let face: Worker
  private let skin: Worker
  private var lastSkinStart: CFTimeInterval = -1

  init(faceModelPath: String, skinModelPath: String, onFailure: @escaping (String, String) -> Void) {
    face = Worker(
      label: "likezzix.face", faceModelPath: faceModelPath, skinModelPath: nil,
      onFailure: { onFailure("face_detect", $0) })
    skin = Worker(
      label: "likezzix.skin", faceModelPath: faceModelPath, skinModelPath: skinModelPath,
      onFailure: { onFailure("skin_segment", $0) })
  }

  /// 얼굴 점 큐가 쉬고 있는지 (작은 이미지를 만들 필요가 있는지)
  var wantsFrame: Bool {
    face.idle || (skin.idle && CACurrentMediaTime() - lastSkinStart >= Self.skinInterval)
  }

  /// 작은 바로 선 이미지 [buffer] 를 쉬고 있는 큐에 넘긴다 (버퍼는 처리가 끝날 때까지 붙잡는다).
  func submit(_ buffer: CVPixelBuffer) {
    face.submit(buffer)
    let now = CACurrentMediaTime()
    if now - lastSkinStart >= Self.skinInterval, skin.submit(buffer) { lastSkinStart = now }
  }

  var latest: Result? { face.latest }
  var latestSkin: SkinResult? { skin.latestSkin }

  /// 전용 큐 하나. skinModelPath 가 있으면 얼굴 점에 더해 피부 영역도 구한다.
  private final class Worker {
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var busy = false
    private var failed = false
    private var latestResult: Result?
    private var latestSkinResult: SkinResult?

    // 큐에서만 쓴다
    private var landmarker: FaceLandmarker?
    private var segmenter: ImageSegmenter?
    private var lastTimestamp = -1
    private var seq = 0

    private let faceModelPath: String
    private let skinModelPath: String?
    private let onFailure: (String) -> Void

    init(
      label: String, faceModelPath: String, skinModelPath: String?,
      onFailure: @escaping (String) -> Void
    ) {
      queue = DispatchQueue(label: label, qos: .userInitiated)
      self.faceModelPath = faceModelPath
      self.skinModelPath = skinModelPath
      self.onFailure = onFailure
    }

    var idle: Bool {
      lock.lock()
      defer { lock.unlock() }
      return !busy && !failed
    }

    var latest: Result? {
      lock.lock()
      defer { lock.unlock() }
      return latestResult
    }

    var latestSkin: SkinResult? {
      lock.lock()
      defer { lock.unlock() }
      return latestSkinResult
    }

    /// 쉬고 있으면 넘기고 true
    @discardableResult
    func submit(_ buffer: CVPixelBuffer) -> Bool {
      lock.lock()
      if busy || failed {
        lock.unlock()
        return false
      }
      busy = true
      lock.unlock()
      queue.async { [self] in
        defer {
          lock.lock()
          busy = false
          lock.unlock()
        }
        run(buffer)
      }
      return true
    }

    private func run(_ buffer: CVPixelBuffer) {
      do {
        if landmarker == nil {
          landmarker = try LikeZzixFaceTracker.createLandmarker(faceModelPath, mode: .video)
        }
        if let skinModelPath, segmenter == nil {
          segmenter = try LikeZzixFaceTracker.createSegmenter(skinModelPath, mode: .video)
        }
        // VIDEO 모드는 시각이 계속 커져야 한다
        let ts = max(Int(CACurrentMediaTime() * 1000), lastTimestamp + 1)
        lastTimestamp = ts
        let start = CACurrentMediaTime()
        let image = try MPImage(pixelBuffer: buffer)
        let landmarks = LikeZzixFaceTracker.firstFace(
          try landmarker!.detect(videoFrame: image, timestampInMilliseconds: ts).faceLandmarks)
        seq += 1
        guard let segmenter else {
          let result = Result(landmarks: landmarks, seq: seq)
          lock.lock()
          latestResult = result
          lock.unlock()
          return
        }
        // 얼굴이 없으면 피부 영역도 필요 없다
        guard let landmarks else { return }
        let mask = try LikeZzixFaceTracker.skinMask(
          segmenter.segment(videoFrame: image, timestampInMilliseconds: ts),
          width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let result = SkinResult(
          landmarks: landmarks, mask: mask, seq: seq,
          elapsedMs: Int((CACurrentMediaTime() - start) * 1000))
        lock.lock()
        latestSkinResult = result
        lock.unlock()
      } catch {
        // 다시 시도해도 같은 오류가 날 가능성이 크다: 이 미리보기에서는 뷰티 보정을 멈춘다
        lock.lock()
        failed = true
        latestResult = nil
        latestSkinResult = nil
        lock.unlock()
        onFailure("\(error)")
      }
    }
  }

  struct TrackerError: Error, CustomStringConvertible {
    let description: String
  }

  static func createLandmarker(_ modelPath: String, mode: VisionRunningMode) throws -> FaceLandmarker {
    let options = FaceLandmarkerOptions(
      baseOptions: BaseOptions(modelAssetPath: modelPath, delegate: .cpu),
      runningMode: mode,
      numFaces: 1,
      minFaceDetectionConfidence: 0.5,
      minFacePresenceConfidence: 0.5,
      minTrackingConfidence: 0.5)
    return try FaceLandmarker(options: options)
  }

  static func createSegmenter(_ modelPath: String, mode: VisionRunningMode) throws -> ImageSegmenter {
    let options = ImageSegmenterOptions(
      baseOptions: BaseOptions(modelAssetPath: modelPath, delegate: .cpu),
      runningMode: mode,
      outputConfidenceMasks: true,
      outputCategoryMask: false)
    return try ImageSegmenter(options: options)
  }

  static func firstFace(_ faces: [[NormalizedLandmark]]) -> [Float]? {
    guard let face = faces.first, face.count >= LikeZzixFaceShape.landmarks else { return nil }
    var out = [Float](repeating: 0, count: LikeZzixFaceShape.landmarks * 2)
    for i in 0..<LikeZzixFaceShape.landmarks {
      out[i * 2] = face[i].x
      out[i * 2 + 1] = face[i].y
    }
    return out
  }

  /// 피부 구분 결과 → 넓게 흐린 피부 영역. 결과가 이상하면 예외.
  static func skinMask(_ result: ImageSegmenterResult, width: Int, height: Int) throws
    -> LikeZzixBeauty.SkinMask
  {
    guard let masks = result.confidenceMasks, masks.count > LikeZzixBeauty.faceSkin else {
      throw TrackerError(description: "피부 구분 결과 없음")
    }
    let faceMask = masks[LikeZzixBeauty.faceSkin]
    let bodyMask = masks[LikeZzixBeauty.bodySkin]
    guard faceMask.width == width, faceMask.height == height,
      bodyMask.width == width, bodyMask.height == height
    else {
      throw TrackerError(description: "피부 구분 크기 \(faceMask.width)x\(faceMask.height)")
    }
    guard
      let mask = LikeZzixBeauty.skinMask(
        face: faceMask.float32Elements, body: bodyMask.float32Elements, width: width, height: height)
    else { throw TrackerError(description: "피부 영역 만들기 실패") }
    return mask
  }

  // 사진용 (IMAGE 모드). 사진 큐 하나에서만 부른다.
  private static var stillLandmarker: FaceLandmarker?
  private static var stillSegmenter: ImageSegmenter?

  /// 바로 선 [image] 에서 얼굴 점을 찾는다. 얼굴이 없으면 nil, 준비 실패는 예외.
  static func detectStill(_ image: CGImage, modelPath: String) throws -> [Float]? {
    if stillLandmarker == nil { stillLandmarker = try createLandmarker(modelPath, mode: .image) }
    return firstFace(try stillLandmarker!.detect(image: try MPImage(cgImage: image)).faceLandmarks)
  }

  /// 바로 선 [image] 의 피부 영역. 준비 실패는 예외.
  static func segmentStill(_ image: CGImage, modelPath: String) throws -> LikeZzixBeauty.SkinMask {
    if stillSegmenter == nil { stillSegmenter = try createSegmenter(modelPath, mode: .image) }
    return try skinMask(
      stillSegmenter!.segment(image: try MPImage(cgImage: image)), width: image.width,
      height: image.height)
  }
}
