// [LikeZZIX] 얼굴 선(턱선) 보정 계산과 Core Image 변형 커널. 원본 플러그인에는 없는 파일.
//
// Android LikeZzixFaceShape.java · LikeZzixLutProgram.java 와 같은 계산이다 (값을 바꾸면 둘 다 바꾼다).
// 턱선 양쪽 5개씩, 모두 "코끝과 턱 끝의 가운데"를 향해 당긴다. 출력 픽셀 p 는
// p - Σ f(|p-c|/r)·m / max(1, Σ f) 를 읽는다. f(x) = (1-x²)², 반지름 밖은 0.

import CoreImage
import Foundation
import simd

enum LikeZzixFaceShape {
  static let points = 10
  /// MediaPipe 얼굴 메시 번호: 한쪽 귀 아래 → 턱 끝 쪽, 다른 쪽도 같은 순서.
  static let jaw = [132, 58, 172, 136, 150, 361, 288, 397, 365, 379]
  static let weight: [Float] = [0.5, 0.85, 1, 0.85, 0.5, 0.5, 0.85, 1, 0.85, 0.5]
  static let noseTip = 1
  static let chin = 152
  static let faceLeft = 234
  static let faceRight = 454
  /// 세기 1(강하게)에서 목표점까지 거리의 몇 배를 당기는지
  static let pull: Float = 0.16
  /// 영향 반지름 = 얼굴 폭 × 이 값
  static let radius: Float = 0.24
  /// 이보다 작은 얼굴(픽셀 폭)은 보정하지 않는다
  static let minFaceWidth: Float = 24
  static let landmarks = 478
  /// 문질러서 더할 수 있는 점별 세기의 최대값
  static let maxBoost: Float = 1
  /// 기본 세기 + 문지른 세기의 최대값 (2 = 강하게의 두 배)
  static let maxTotal: Float = 2
  /// 문지른 손가락이 영향을 주는 반지름 = 얼굴 폭 × 이 값
  static let rubRadius: Float = 0.2

  /// 점별 세기 = 기본 + 문지른 세기 (최대 maxTotal). 기본이 0(끔)이면 nil.
  static func strengths(base: Float, boosts: [Float]) -> [Float]? {
    guard base > 0 else { return nil }
    return (0..<points).map { i in
      min(maxTotal, base + max(0, i < boosts.count ? boosts[i] : 0))
    }
  }

  /// 이미지 (a, b) (0~1) 를 문질렀을 때 가까운 턱선 점의 세기를 [step] 만큼(가까울수록 많이) 올린다.
  /// [aspect] 는 이미지 가로/세로 비율. 하나라도 바뀌면 true.
  static func rub(
    _ lm: [Float], aspect: Float, a: Float, b: Float, boosts: inout [Float], step: Float
  ) -> Bool {
    guard lm.count >= landmarks * 2, boosts.count >= points else { return false }
    let faceWidth = hypot(
      (lm[faceLeft * 2] - lm[faceRight * 2]) * aspect, lm[faceLeft * 2 + 1] - lm[faceRight * 2 + 1])
    let r = faceWidth * rubRadius
    guard r > 0 else { return false }
    var changed = false
    for i in 0..<points {
      let dx = (lm[jaw[i] * 2] - a) * aspect
      let dy = lm[jaw[i] * 2 + 1] - b
      let x = (dx * dx + dy * dy) / (r * r)
      if x >= 1 { continue }
      let next = min(maxBoost, boosts[i] + step * (1 - x))
      if next != boosts[i] {
        boosts[i] = next
        changed = true
      }
    }
    return changed
  }

  /// 당김 점 하나: 중심과 이동 (Core Image 좌표, 아래가 원점, 픽셀)
  struct Shape {
    var centers: [SIMD2<Float>]
    var moves: [SIMD2<Float>]
    var radius: Float
  }

  /// [landmarks] (x0, y0, x1, y1, …; 이미지 0~1, 아래로 +y) → 세기 1 기준 당김 점.
  /// 이미지는 [width]×[height] 픽셀, Core Image 범위의 왼쪽 아래가 ([originX], [originY]).
  /// 얼굴이 너무 작거나 값이 이상하면 nil.
  static func compute(
    _ lm: [Float], width: Float, height: Float, originX: Float = 0, originY: Float = 0
  ) -> Shape? {
    guard lm.count >= landmarks * 2 else { return nil }
    // 위가 원점인 픽셀 좌표
    func point(_ i: Int) -> SIMD2<Float> { SIMD2(lm[i * 2] * width, lm[i * 2 + 1] * height) }
    let faceWidth = simd_distance(point(faceLeft), point(faceRight))
    guard faceWidth >= minFaceWidth else { return nil }  // NaN 도 여기서 걸러진다
    let target = (point(noseTip) + point(chin)) / 2
    var centers: [SIMD2<Float>] = []
    var moves: [SIMD2<Float>] = []
    for i in 0..<points {
      let c = point(jaw[i])
      let m = (target - c) * (pull * weight[i])
      // Core Image 는 아래가 원점: y 를 뒤집는다
      centers.append(SIMD2(originX + c.x, originY + height - c.y))
      moves.append(SIMD2(m.x, -m.y))
    }
    return Shape(centers: centers, moves: moves, radius: faceWidth * radius)
  }

  // MARK: Core Image 커널

  private static let kernelName = "likezzixSlim"

  /// 당김 점마다 같은 계산을 펼쳐 쓴다 (커널 인자로 배열을 넘길 수 없어서 점마다 vec4 하나).
  private static func body(vec: String) -> String {
    var lines = ""
    for i in 0..<points {
      lines += """
        { \(vec)2 d = p - a\(i).xy; float x = dot(d, d) / rr;
          if (x < 1.0) { float f = (1.0 - x) * (1.0 - x); sum += f * a\(i).zw; total += f; } }

        """
    }
    return lines + "  return p - sum / max(total, 1.0);\n"
  }

  static var metalSource: String {
    let args = (0..<points).map { "float4 a\($0)" }.joined(separator: ", ")
    return """
      #include <metal_stdlib>
      #include <CoreImage/CoreImage.h>
      using namespace metal;
      extern "C" {
      [[stitchable]] float2 \(kernelName)(\(args), float r, coreimage::destination dest) {
        float2 p = dest.coord();
        float2 sum = float2(0.0);
        float total = 0.0;
        float rr = r * r;
      \(body(vec: "float"))}
      }
      """
  }

  /// iOS 12 부터 폐기 예정인 Core Image Kernel Language. Metal 문자열 커널을 못 쓰는 기기용 예비.
  static var ciklSource: String {
    let args = (0..<points).map { "vec4 a\($0)" }.joined(separator: ", ")
    return """
      kernel vec2 \(kernelName)(\(args), float r) {
        vec2 p = destCoord();
        vec2 sum = vec2(0.0);
        float total = 0.0;
        float rr = r * r;
      \(body(vec: "vec"))}
      """
  }

  /// 변형 커널. 만들 수 없으면 nil (얼굴 선 보정 없이 동작).
  static let kernel: CIWarpKernel? = {
    if let kernels = try? CIKernel.kernels(withMetalString: metalSource),
      let warp = kernels.first(where: { $0.name == kernelName }) as? CIWarpKernel
    {
      return warp
    }
    NSLog("[LikeZzixFace] Metal 문자열 커널을 못 만들어 CIKL 로 대신함")
    return CIWarpKernel(source: ciklSource)
  }()

  /// [image] 에 [shape] 를 점별 [strengths] × [scale] 세기로 적용한다. 커널이 없으면 그대로.
  static func apply(_ shape: Shape, strengths: [Float], scale: Float, to image: CIImage) -> CIImage {
    guard scale > 0, strengths.count >= points, shape.radius > 0, let kernel else { return image }
    var args: [Any] = []
    var maxMove: Float = 0
    for i in 0..<points {
      let m = shape.moves[i] * (strengths[i] * scale)
      maxMove = max(maxMove, abs(m.x), abs(m.y))
      args.append(
        CIVector(
          x: CGFloat(shape.centers[i].x), y: CGFloat(shape.centers[i].y), z: CGFloat(m.x),
          w: CGFloat(m.y)))
    }
    args.append(shape.radius)
    let extent = image.extent
    let pad = CGFloat(maxMove) + 2
    let warped = kernel.apply(
      extent: extent,
      roiCallback: { _, rect in rect.insetBy(dx: -pad, dy: -pad) },
      image: image.clampedToExtent(),
      arguments: args)
    return warped?.cropped(to: extent) ?? image
  }
}
