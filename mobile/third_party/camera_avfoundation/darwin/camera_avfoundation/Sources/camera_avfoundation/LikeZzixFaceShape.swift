// [LikeZZIX] 뷰티(피부 보정)의 얼굴 위치 계산: 얼굴 폭, 눈·입 제외 영역, 피부 영역을 지금 얼굴에 붙이는 행렬.
// 원본 플러그인에는 없는 파일.
//
// Android LikeZzixFaceShape.java 와 같은 계산·같은 배열 배치다 (값을 바꾸면 둘 다 바꾼다).
// iOS 미리보기 버퍼와 사진(방향 반영)은 이미 바로 서 있어서 바로 선 좌표 → 원본 좌표 계수 k 는 항상 단위다.

import Foundation

enum LikeZzixFaceShape {
  // 배열 배치 (Android 와 같음)
  static let faceWidth = 0  // 얼굴 폭 (원본 픽셀)
  static let ellipseOffset = 1  // (cx, cy, ux/a, uy/a) × 4: 얼굴, 왼눈, 오른눈, 입
  static let ratioOffset = ellipseOffset + 16  // 17: a/b × 4
  static let poseOffset = ratioOffset + 4  // 21: 중심 x, y, 왼쪽→오른쪽 x, y
  static let cheekOffset = poseOffset + 4  // 25: 기준 뺨 (x, y) × 2
  static let size = cheekOffset + 4  // 29

  static let chin = 152
  static let forehead = 10
  static let faceLeft = 234
  static let faceRight = 454
  /// 눈: 바깥·안쪽 끝, 위·아래 눈꺼풀 (왼눈, 오른눈)
  static let eye = [[33, 133, 159, 145], [263, 362, 386, 374]]
  /// 입: 양 끝, 윗입술 위, 아랫입술 아래
  static let mouth = [61, 291, 0, 17]
  /// 양쪽 뺨 가운데 (이 사람 피부 밝기 기준)
  static let cheek = [50, 280]

  /// 이보다 작은 얼굴(원본 픽셀 폭)은 보정하지 않는다
  static let minFaceWidth: Float = 24
  static let landmarks = 478

  // 보정 값 (Android LikeZzixFaceShape 와 같은 값, 사진으로 맞춘 값)
  static let smoothSigma: Float = 0.035
  static let epsDark: Float = 0.006
  static let epsBright: Float = 0.02
  static let grainRadius: Float = 0.004
  static let grain: Float = 0.9
  static let grainClip: Float = 0.025
  static let edgeRadius: Float = 0.008
  static let edgeLo: Float = 0.05
  static let edgeHi: Float = 0.12
  static let smoothGain: Float = 1.2
  static let even: Float = 0.7
  static let redCut: Float = 0.25
  static let cool: Float = 0.004
  static let bright: Float = 0.12

  /// 바로 선 좌표 = 원본 좌표
  static let identity: [Float] = [1, 0, 0, 0, 1, 0]

  /// [lm] (x0, y0, x1, y1, …; 바로 선 이미지 0~1, 아래로 +y) → 얼굴 값 [size] (원본 픽셀, 위가 0).
  /// 너무 작거나 값이 이상하면 nil (보정 안 함).
  static func compute(_ lm: [Float], k: [Float] = identity, width: Int, height: Int) -> [Float]? {
    guard lm.count >= landmarks * 2, k.count >= 6, width > 0, height > 0 else { return nil }
    let w = Float(width)
    let h = Float(height)
    var raw = [Float](repeating: 0, count: landmarks * 2)
    for i in 0..<landmarks {
      let a = lm[i * 2]
      let b = lm[i * 2 + 1]
      raw[i * 2] = (k[0] * a + k[1] * b + k[2]) * w
      raw[i * 2 + 1] = (k[3] * a + k[4] * b + k[5]) * h
    }
    func x(_ i: Int) -> Float { raw[i * 2] }
    func y(_ i: Int) -> Float { raw[i * 2 + 1] }
    func dist(_ i: Int, _ j: Int) -> Float { hypotf(x(i) - x(j), y(i) - y(j)) }

    let fw = dist(faceLeft, faceRight)
    guard fw >= minFaceWidth else { return nil }  // NaN 도 여기서 걸러진다
    var out = [Float](repeating: 0, count: size)
    out[faceWidth] = fw

    func ellipse(_ index: Int, _ cx: Float, _ cy: Float, _ from: Int, _ to: Int, _ a: Float, _ b: Float) {
      var ux = x(to) - x(from)
      var uy = y(to) - y(from)
      let len = hypotf(ux, uy)
      if len > 0 {
        ux /= len
        uy /= len
      } else {
        ux = 1
        uy = 0
      }
      let o = ellipseOffset + index * 4
      out[o] = cx
      out[o + 1] = cy
      out[o + 2] = ux / a
      out[o + 3] = uy / a
      out[ratioOffset + index] = a / b
    }

    // 얼굴 타원: 가로축 = 귀 쪽 양 끝, 세로 = 이마 위 ~ 턱 끝
    let fcx = (x(forehead) + x(chin)) / 2
    let fcy = (y(forehead) + y(chin)) / 2
    ellipse(0, fcx, fcy, faceLeft, faceRight, fw / 2 * 1.04, dist(forehead, chin) / 2 * 1.06)

    // 눈 (보정 제외)
    for e in 0..<2 {
      let idx = eye[e]
      let cx = (x(idx[0]) + x(idx[1]) + x(idx[2]) + x(idx[3])) / 4
      let cy = (y(idx[0]) + y(idx[1]) + y(idx[2]) + y(idx[3])) / 4
      let a = dist(idx[0], idx[1]) / 2 * 1.25
      ellipse(1 + e, cx, cy, idx[0], idx[1], a, max(dist(idx[2], idx[3]) / 2 * 1.8, a * 0.4))
    }

    // 입 (보정 제외)
    let mcx = (x(mouth[0]) + x(mouth[1]) + x(mouth[2]) + x(mouth[3])) / 4
    let mcy = (y(mouth[0]) + y(mouth[1]) + y(mouth[2]) + y(mouth[3])) / 4
    let ma = dist(mouth[0], mouth[1]) / 2 * 1.15
    ellipse(3, mcx, mcy, mouth[0], mouth[1], ma, max(dist(mouth[2], mouth[3]) / 2 * 1.25, ma * 0.35))

    // 자세
    out[poseOffset] = fcx
    out[poseOffset + 1] = fcy
    out[poseOffset + 2] = x(faceRight) - x(faceLeft)
    out[poseOffset + 3] = y(faceRight) - y(faceLeft)

    // 기준 뺨
    for i in 0..<2 {
      out[cheekOffset + i * 2] = x(cheek[i])
      out[cheekOffset + i * 2 + 1] = y(cheek[i])
    }

    guard out.allSatisfy({ $0.isFinite }) else { return nil }
    return out
  }

  /// 피부 영역을 읽을 위치: 피부 uv = M·uv + o (uv 는 입력 0~1, 위가 0). 결과 {m00, m10, m01, m11, ox, oy}.
  /// [old] 자세의 프레임에서 구한 피부 영역을 [cur] 자세로 옮기고 돌리고 키운다. 계산할 수 없으면 nil.
  /// (자세한 식은 Android LikeZzixFaceShape.skinMatrix)
  static func skinMatrix(cur: [Float], old: [Float], k: [Float] = identity, width: Int, height: Int)
    -> [Float]?
  {
    let cx = cur[poseOffset], cy = cur[poseOffset + 1]
    let cu = cur[poseOffset + 2], cv = cur[poseOffset + 3]
    let ox = old[poseOffset], oy = old[poseOffset + 1]
    let ou = old[poseOffset + 2], ov = old[poseOffset + 3]
    let n = cu * cu + cv * cv
    let det = k[0] * k[4] - k[1] * k[3]
    guard n > 0, det != 0, width > 0, height > 0 else { return nil }
    let w = Float(width)
    let h = Float(height)
    // R = [[u, -v], [v, u]] → T = R_old·R_cur⁻¹ = [[a, -b], [b, a]]
    let a = (ou * cu + ov * cv) / n
    let b = (ov * cu - ou * cv) / n
    // q' = T·q + t (픽셀)
    let tx = ox - (a * cx - b * cy)
    let ty = oy - (b * cx + a * cy)
    // uv 기준: uv' = (S⁻¹·T·S)·uv + S⁻¹·t
    let p00 = a, p01 = -b * h / w, p10 = b * w / h, p11 = a
    let px = tx / w - k[2], py = ty / h - k[5]
    // 바로 선 = K⁻¹·(uv' - (k2, k5))
    let i00 = k[4] / det, i01 = -k[1] / det, i10 = -k[3] / det, i11 = k[0] / det
    let out: [Float] = [
      i00 * p00 + i01 * p10,
      i10 * p00 + i11 * p10,
      i00 * p01 + i01 * p11,
      i10 * p01 + i11 * p11,
      i00 * px + i01 * py,
      i10 * px + i11 * py,
    ]
    return out.allSatisfy({ $0.isFinite }) ? out : nil
  }
}
