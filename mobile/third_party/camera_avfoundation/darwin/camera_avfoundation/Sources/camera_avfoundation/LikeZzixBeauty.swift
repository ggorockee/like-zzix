// [LikeZZIX] 뷰티(피부 보정)를 Core Image 로 그린다. 원본 플러그인에는 없는 파일.
//
// Android LikeZzixSkinSmoother.java(작은 평균·분산) + LikeZzixLutProgram.java 의 beauty() 셰이더와 같은 계산이다
// (값·식을 바꾸면 둘 다 바꾼다). 미리보기와 저장 사진이 같은 함수로 그려 결과가 같다.
//
// 1. 작게 줄인 이미지(긴 변 480)에서 주변 평균 m, 밝기 분산 v 를 만든다 (가우시안 범위 = 얼굴 폭 비례).
// 2. 피부 구분 모델 결과(넓게 흐림, R = 얼굴 피부, G = 몸 피부)를 지금 얼굴 자세에 맞춰 옮겨 둔다.
// 3. 커널이 픽셀마다: 피부색·기준 뺨 밝기·경계로 정확한 범위를 정하고 잡티(가이드 필터)·결 되살리기·피부톤을 적용.
//
// Android 셰이더는 sRGB 로 인코딩된 값 그대로 계산하므로, 여기서도 선형 작업 공간을 sRGB 값으로 바꿔 계산한 뒤
// 되돌린다.

import CoreImage
import Foundation

enum LikeZzixBeauty {
  /// 작은 평균·분산 이미지의 긴 변
  static let lowSize: CGFloat = 480
  /// 피부 모델 분류 번호
  static let bodySkin = 2
  static let faceSkin = 3
  /// 피부 영역을 흐리는 반경 = 이미지 폭 × 이 값 (상자 흐림 두 번)
  static let skinBlur: Float = 0.04
  /// 흐린 뒤 곱하는 값 (가운데는 꽉 차게, 가장자리만 부드럽게)
  static let skinGain: Float = 1.4

  // MARK: 피부 영역

  /// 피부 영역 이미지 (바로 선 이미지 크기, 첫 줄이 위). Android LikeZzixFaceTracker.skinMask 와 같은 처리.
  struct SkinMask {
    let image: CIImage
    let width: Int
    let height: Int
  }

  /// 얼굴 피부·몸 피부 확률([w]×[h], 첫 줄이 위)을 넓게 흐려 마스크 이미지로. 크기가 안 맞으면 nil.
  static func skinMask(face: [Float], body: [Float], width w: Int, height h: Int) -> SkinMask? {
    guard w > 0, h > 0, face.count == w * h, body.count == w * h else { return nil }
    var f = face
    var b = body
    let r = max(1, Int((Float(w) * skinBlur).rounded()))
    soften(&f, w, h, r)
    soften(&b, w, h, r)
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    for i in 0..<(w * h) {
      bytes[i * 4] = toByte(f[i] * skinGain)
      bytes[i * 4 + 1] = toByte(b[i] * skinGain)
      bytes[i * 4 + 3] = 255
    }
    // 색 공간 없음 = 값 그대로 (색 관리 안 함)
    let image = CIImage(
      bitmapData: Data(bytes), bytesPerRow: w * 4, size: CGSize(width: w, height: h), format: .RGBA8,
      colorSpace: nil)
    return SkinMask(image: image, width: w, height: h)
  }

  /// 상자 흐림 (가로·세로) 두 번 = 대략 가우시안. 가장자리는 끝 값 반복.
  static func soften(_ a: inout [Float], _ w: Int, _ h: Int, _ r: Int) {
    var tmp = [Float](repeating: 0, count: a.count)
    for _ in 0..<2 {
      boxLine(a, &tmp, w, h, r, horizontal: true)
      boxLine(tmp, &a, w, h, r, horizontal: false)
    }
  }

  private static func boxLine(
    _ src: [Float], _ dst: inout [Float], _ w: Int, _ h: Int, _ r: Int, horizontal: Bool
  ) {
    let lines = horizontal ? h : w
    let len = horizontal ? w : h
    let step = horizontal ? 1 : w
    let scale = 1 / Float(2 * r + 1)
    func clamp(_ i: Int) -> Int { i < 0 ? 0 : (i >= len ? len - 1 : i) }
    for line in 0..<lines {
      let base = horizontal ? line * w : line
      var sum: Float = 0
      for i in -r...r { sum += src[base + clamp(i) * step] }
      for i in 0..<len {
        dst[base + i * step] = sum * scale
        sum += src[base + clamp(i + r + 1) * step] - src[base + clamp(i - r) * step]
      }
    }
  }

  private static func toByte(_ v: Float) -> UInt8 {
    UInt8((max(0, min(1, v)) * 255).rounded())
  }

  // MARK: 그리기

  /// [image] (바로 선 미리보기 버퍼 또는 사진, 작업 공간 선형) 에 뷰티를 입힌다.
  /// - face: LikeZzixFaceShape.compute 결과 (이 이미지 픽셀, 위가 0)
  /// - strength: 세기 × 얼굴 나타남 비율 0~1
  /// - skin: 피부 영역, skinMatrix: LikeZzixFaceShape.skinMatrix 결과
  /// 커널이 없거나 값이 이상하면 nil (호출 쪽은 보정 없이 그린다).
  static func apply(
    to image: CIImage, face: [Float], strength: Float, skin: SkinMask, skinMatrix m: [Float]
  ) -> CIImage? {
    guard strength > 0, face.count >= LikeZzixFaceShape.size, m.count >= 6,
      let kernel = beautyKernel, let variance = varianceKernel
    else { return nil }
    let extent = image.extent.integral
    let w = extent.width
    let h = extent.height
    guard w > 0, h > 0, extent.minX.isFinite else { return nil }

    // 원점 (0, 0) 에서 계산 (사진은 원점이 아닐 수 있다)
    let toOrigin = CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
    let rect = CGRect(x: 0, y: 0, width: w, height: h)
    let srgb = image.transformed(by: toOrigin).cropped(to: rect)
      .applyingFilter("CILinearToSRGBToneCurve")

    // 1. 작은 평균·분산
    let fw = face[LikeZzixFaceShape.faceWidth]
    let scale = min(1, lowSize / max(w, h))
    let low = srgb.applyingFilter(
      "CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
    let lowRect = low.extent.integral
    let sigma = max(0.5, Double(fw) * Double(scale) * Double(LikeZzixFaceShape.smoothSigma))
    func blur(_ x: CIImage) -> CIImage {
      x.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: lowRect)
    }
    let mean = blur(low)
    guard let rawVar = variance.apply(extent: lowRect, arguments: [low, mean]) else { return nil }
    let vari = blur(rawVar)
    let up = CGAffineTransform(scaleX: w / lowRect.width, y: h / lowRect.height)
      .concatenating(CGAffineTransform(translationX: 0, y: 0))
    let meanFull = mean.clampedToExtent().transformed(by: up)
    let varFull = vari.clampedToExtent().transformed(by: up)

    // 2. 피부 영역을 지금 얼굴 자세에 맞춰 이 이미지 좌표로 옮긴다.
    //    이 이미지 CI 좌표 (x, y) → uv (x/w, 1 - y/h) → 피부 uv = M·uv + o → 피부 CI 좌표 (su·W, (1 - sv)·H)
    let sw = CGFloat(skin.width)
    let sh = CGFloat(skin.height)
    let toUv = CGAffineTransform(a: 1 / w, b: 0, c: 0, d: -1 / h, tx: 0, ty: 1)
    let toSkinUv = CGAffineTransform(
      a: CGFloat(m[0]), b: CGFloat(m[1]), c: CGFloat(m[2]), d: CGFloat(m[3]), tx: CGFloat(m[4]),
      ty: CGFloat(m[5]))
    let toSkin = CGAffineTransform(a: sw, b: 0, c: 0, d: -sh, tx: 0, ty: sh)
    let forward = toUv.concatenating(toSkinUv).concatenating(toSkin)
    guard abs(forward.a * forward.d - forward.b * forward.c) > 1e-12 else { return nil }
    let skinPlaced = skin.image.clampedToExtent().transformed(by: forward.inverted())

    // 3. 커널 (좌표는 픽셀, 얼굴 값은 위가 0 이라 커널이 y 를 뒤집어 쓴다)
    func vec(_ o: Int) -> CIVector {
      CIVector(
        x: CGFloat(face[o]), y: CGFloat(face[o + 1]), z: CGFloat(face[o + 2]), w: CGFloat(face[o + 3]))
    }
    let e = LikeZzixFaceShape.ellipseOffset
    let r = LikeZzixFaceShape.ratioOffset
    let c = LikeZzixFaceShape.cheekOffset
    // 기준 뺨은 CI 좌표(아래가 0)로
    let cheek = CIVector(
      x: CGFloat(face[c]), y: h - CGFloat(face[c + 1]), z: CGFloat(face[c + 2]),
      w: h - CGFloat(face[c + 3]))
    let pad = CGFloat(max(1, fw * max(LikeZzixFaceShape.edgeRadius, LikeZzixFaceShape.grainRadius))) + 2
    let args: [Any] = [
      srgb.clampedToExtent(), meanFull, varFull, skinPlaced,
      vec(e + 4), vec(e + 8), vec(e + 12),
      CIVector(
        x: CGFloat(face[r]), y: CGFloat(face[r + 1]), z: CGFloat(face[r + 2]), w: CGFloat(face[r + 3])),
      NSNumber(value: strength), NSNumber(value: fw), cheek, NSNumber(value: Float(h)),
    ]
    guard
      let out = kernel.apply(
        extent: rect,
        roiCallback: { index, dest in
          // 원본은 주변 몇 픽셀, 평균은 기준 뺨까지 읽으므로 전체
          index == 0 ? dest.insetBy(dx: -pad, dy: -pad) : rect
        },
        arguments: args)
    else { return nil }
    return out.cropped(to: rect)
      .applyingFilter("CISRGBToneCurveToLinear")
      .transformed(by: toOrigin.inverted())
  }

  // MARK: 커널

  static let metalSource = """
    #include <metal_stdlib>
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    constant float3 LUMA = float3(0.299, 0.587, 0.114);

    static float lumAt(coreimage::sampler s, float2 p) {
      return dot(s.sample(s.transform(p)).rgb, LUMA);
    }

    // 가로·세로 4점 평균 밝기 (거리 o 픽셀)
    static float around(coreimage::sampler s, float2 p, float o) {
      return 0.25 * (lumAt(s, p + float2(o, 0.0)) + lumAt(s, p - float2(o, 0.0))
          + lumAt(s, p + float2(0.0, o)) + lumAt(s, p - float2(0.0, o)));
    }

    // 타원 거리 (e = 중심, 가로축 방향/가로 반지름; ratio = 가로/세로 반지름)
    static float ell(float2 p, float4 e, float ratio) {
      float2 d = p - e.xy;
      float x = dot(d, e.zw);
      float y = (d.x * e.w - d.y * e.z) * ratio;
      return sqrt(x * x + y * y);
    }

    // 피부색 정도 (YCbCr, 주변 평균 색으로 판단)
    static float skinTone(float3 m) {
      float cb = -0.1687 * m.r - 0.3313 * m.g + 0.5 * m.b + 0.5;
      float cr = 0.5 * m.r - 0.4187 * m.g - 0.0813 * m.b + 0.5;
      float y = dot(m, LUMA);
      return smoothstep(0.26, 0.31, cb) * (1.0 - smoothstep(0.50, 0.55, cb))
          * smoothstep(0.50, 0.54, cr) * (1.0 - smoothstep(0.68, 0.73, cr))
          * smoothstep(0.10, 0.2, y);
    }

    extern "C" {

    [[stitchable]] float4 likezzixVariance(coreimage::sample_t c, coreimage::sample_t m) {
      float d = dot(c.rgb - m.rgb, LUMA);
      return float4(min(1.0, d * d * 32.0), min(1.0, d * d * 2.0), 0.0, 1.0);
    }

    [[stitchable]] float4 likezzixBeauty(
        coreimage::sampler src, coreimage::sampler meanS, coreimage::sampler varS,
        coreimage::sampler skinS, float4 e1, float4 e2, float4 e3, float4 ratio, float t,
        float faceWidth, float4 cheek, float height, coreimage::destination dest) {
      float2 p = dest.coord();
      float4 c4 = src.sample(src.transform(p));
      float3 c = c4.rgb;
      // 대략의 범위 (R = 얼굴 피부, G = 몸 피부)
      float2 skin = skinS.sample(skinS.transform(p)).rg;
      float faceSkin = skin.x;
      float anySkin = min(1.0, skin.x + skin.y);
      if (anySkin < 0.004) return c4;
      float3 m = meanS.sample(meanS.transform(p)).rgb;
      float2 vv = varS.sample(varS.transform(p)).rg;
      float v = vv.r < 0.98 ? vv.r / 32.0 : vv.g / 2.0;
      float yc = dot(c, LUMA);
      float ym = dot(m, LUMA);
      // 정확한 경계는 지금 프레임으로: 피부색 + 기준 뺨보다 많이 어둡지 않은 곳
      float tone = skinTone(m);
      float ref = 0.5 * (dot(meanS.sample(meanS.transform(cheek.xy)).rgb, LUMA)
          + dot(meanS.sample(meanS.transform(cheek.zw)).rgb, LUMA));
      float d = yc - ym;
      // 1. 잡티
      float eps = (d < 0.0 ? \(f(LikeZzixFaceShape.epsDark)) : \(f(LikeZzixFaceShape.epsBright))) * (0.3 + 0.7 * t);
      float w = v / (v + eps);
      // 2. 결 되살리기
      float grain = max(1.0, faceWidth * \(f(LikeZzixFaceShape.grainRadius)));
      float hp = clamp(yc - around(src, p, grain), -\(f(LikeZzixFaceShape.grainClip)), \(f(LikeZzixFaceShape.grainClip)));
      float ys = ym + w * d + hp * \(f(LikeZzixFaceShape.grain)) * (1.0 - w);
      // 3. 경계 보호 + 눈·입 제외 (얼굴 값은 위가 0)
      float eo = max(1.0, faceWidth * \(f(LikeZzixFaceShape.edgeRadius)));
      float near = around(src, p, eo);
      float edge = smoothstep(\(f(LikeZzixFaceShape.edgeLo)), \(f(LikeZzixFaceShape.edgeHi)), abs(yc - near));
      float dark = smoothstep(0.45, 0.7, (near * 0.8 + yc * 0.2) / max(ref, 0.05));
      float2 q = float2(p.x, height - p.y);
      float keep = smoothstep(1.0, 1.4, ell(q, e1, ratio.y))
          * smoothstep(1.0, 1.4, ell(q, e2, ratio.z))
          * smoothstep(1.0, 1.3, ell(q, e3, ratio.w));
      float ks = faceSkin * keep * tone * dark * (1.0 - edge) * min(1.0, t * \(f(LikeZzixFaceShape.smoothGain)));
      float y = mix(yc, ys, ks);
      // 4. 피부톤
      float kt = anySkin * tone * dark * t * (1.0 - edge * 0.8);
      float cb = dot(c, float3(-0.1687, -0.3313, 0.5));
      float cr = dot(c, float3(0.5, -0.4187, -0.0813));
      float cbm = dot(m, float3(-0.1687, -0.3313, 0.5));
      float crm = dot(m, float3(0.5, -0.4187, -0.0813));
      cb = mix(cb, cbm, kt * \(f(LikeZzixFaceShape.even)));
      cr = mix(cr, crm, kt * \(f(LikeZzixFaceShape.even)));
      cr -= kt * \(f(LikeZzixFaceShape.redCut)) * max(cr - 0.04, 0.0);
      cb += kt * \(f(LikeZzixFaceShape.cool));
      y += kt * \(f(LikeZzixFaceShape.bright)) * y * (1.0 - y) * 2.0;
      float3 rgb = float3(y + 1.402 * cr, y - 0.344136 * cb - 0.714136 * cr, y + 1.772 * cb);
      return float4(clamp(rgb, 0.0, 1.0), c4.a);
    }

    }
    """

  /// 실수 리터럴 (지수 표기 없이)
  private static func f(_ v: Float) -> String { String(format: "%.6f", v) }

  private static let kernels: [CIKernel] = {
    do {
      return try CIKernel.kernels(withMetalString: metalSource)
    } catch {
      NSLog("[LikeZzixBeauty] 커널 만들기 실패: \(error)")
      return []
    }
  }()

  static let beautyKernel: CIKernel? = kernels.first { $0.name == "likezzixBeauty" }
  static let varianceKernel: CIColorKernel? =
    kernels.first { $0.name == "likezzixVariance" } as? CIColorKernel

  /// 커널을 만들 수 있는지 (실패 기록용)
  static var available: Bool { beautyKernel != nil && varianceKernel != nil }
}
