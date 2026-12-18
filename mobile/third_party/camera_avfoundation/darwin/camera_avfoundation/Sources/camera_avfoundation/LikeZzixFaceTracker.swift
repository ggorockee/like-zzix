// [LikeZZIX] MediaPipe Face Landmarker 로 얼굴 점(478개)을 찾는다. 원본 플러그인에는 없는 파일.

import CoreGraphics
import CoreVideo
import Foundation
import MediaPipeTasksVision
import QuartzCore

/// 미리보기용: 래스터 스레드가 프레임을 넘기면 전용 큐에서 얼굴 점을 찾는다. 앞 프레임을 처리하는 동안 들어온
/// 프레임은 넘기지 않는다(버림). 사진용은 `detectStill`.
///
/// CPU 로 실행한다 (Android 와 같은 이유: 얼굴 하나는 CPU 로도 한 프레임 안에 끝나고 GPU 위임은 기기별 문제가 있다).
final class LikeZzixFaceTracker {
  /// 찾은 결과. landmarks 는 (x0, y0, x1, y1, …) 이미지 0~1, 얼굴이 없으면 nil.
  struct Result {
    let landmarks: [Float]?
    let seq: Int
    let width: Int
    let height: Int
  }

  private let queue = DispatchQueue(label: "likezzix.face", qos: .userInitiated)
  private let lock = NSLock()
  private var busy = false
  private var failed = false
  private var latestResult: Result?

  // 큐에서만 쓴다
  private var landmarker: FaceLandmarker?
  private var lastTimestamp = -1
  private var seq = 0

  private let modelPath: String
  private let onFailure: (String) -> Void

  init(modelPath: String, onFailure: @escaping (String) -> Void) {
    self.modelPath = modelPath
    self.onFailure = onFailure
  }

  var latest: Result? {
    lock.lock()
    defer { lock.unlock() }
    return latestResult
  }

  /// 쉬고 있으면 [buffer] 를 넘긴다 (버퍼는 처리가 끝날 때까지 붙잡는다).
  func submit(_ buffer: CVPixelBuffer) {
    lock.lock()
    if busy || failed {
      lock.unlock()
      return
    }
    busy = true
    lock.unlock()
    queue.async { [self] in
      defer {
        lock.lock()
        busy = false
        lock.unlock()
      }
      do {
        if landmarker == nil { landmarker = try Self.create(modelPath, mode: .video) }
        // VIDEO 모드는 시각이 계속 커져야 한다
        let ts = max(Int(CACurrentMediaTime() * 1000), lastTimestamp + 1)
        lastTimestamp = ts
        let result = try landmarker!.detect(
          videoFrame: try MPImage(pixelBuffer: buffer), timestampInMilliseconds: ts)
        seq += 1
        let found = Result(
          landmarks: Self.firstFace(result.faceLandmarks), seq: seq,
          width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        lock.lock()
        latestResult = found
        lock.unlock()
      } catch {
        // 다시 시도해도 같은 오류가 날 가능성이 크다: 얼굴 선 보정을 멈춘다
        lock.lock()
        failed = true
        latestResult = nil
        lock.unlock()
        onFailure("\(error)")
      }
    }
  }

  static func create(_ modelPath: String, mode: VisionRunningMode) throws -> FaceLandmarker {
    let options = FaceLandmarkerOptions(
      baseOptions: BaseOptions(modelAssetPath: modelPath, delegate: .cpu),
      runningMode: mode,
      numFaces: 1,
      minFaceDetectionConfidence: 0.5,
      minFacePresenceConfidence: 0.5,
      minTrackingConfidence: 0.5)
    return try FaceLandmarker(options: options)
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

  // 사진용 (IMAGE 모드). 사진 큐 하나에서만 부른다.
  private static var still: FaceLandmarker?

  /// 바로 선 [image] 에서 얼굴 점을 찾는다. 얼굴이 없으면 nil, 준비 실패는 예외.
  static func detectStill(_ image: CGImage, modelPath: String) throws -> [Float]? {
    if still == nil { still = try create(modelPath, mode: .image) }
    return firstFace(try still!.detect(image: try MPImage(cgImage: image)).faceLandmarks)
  }
}
