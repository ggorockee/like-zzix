// [LikeZZIX] 뷰티(피부 보정)의 얼굴 위치 계산: 얼굴 폭, 눈·입 제외 영역. 원본 플러그인에는 없는 파일.
// iOS LikeZzixFaceShape.swift 와 같은 계산이다 (값을 바꾸면 둘 다 바꾼다).

package io.flutter.plugins.camerax;

import androidx.annotation.NonNull;

/**
 * MediaPipe 얼굴 점(478개, 바로 선 이미지 기준 0~1) → 셰이더가 쓸 얼굴 값 한 줄(float[SIZE]).
 *
 * <p>좌표는 모두 원본 텍스처의 픽셀 단위라서 화면 회전·거울 반전·자르기와 상관없이 같은 계산이 미리보기와 저장 사진에
 * 적용된다. 미리보기는 프레임마다 이 배열을 그대로 보간해 떨림을 줄인다.
 *
 * <p>피부 구분 모델(LikeZzixFaceTracker)은 대략의 범위만 정하고, 경계는 셰이더가 지금 프레임의 픽셀(피부색·밝기·경계)로
 * 정한다. 모델과 얼굴 점은 몇 프레임 늦게 오므로 경계를 거기에 맡기면 움직일 때 보정이 얼굴을 뒤따라오는 것처럼 보인다.
 *
 * <ul>
 *   <li>얼굴 폭: 보정 범위(주변 평균·결·경계 거리)를 얼굴 크기에 맞춘다.
 *   <li>타원 4개 (얼굴, 왼눈, 오른눈, 입): 눈·입 타원 안은 잡티 보정을 하지 않는다 (속눈썹·입술 결 유지). 얼굴 타원은
 *       테스트·디버그용 범위 확인에 쓴다. 타원 값은 (중심 x, y, 가로축 방향/가로 반지름 x, y) 와 가로/세로 반지름 비율.
 *   <li>얼굴 자세 (중심, 왼쪽 → 오른쪽 벡터): 피부 영역은 몇 프레임에 한 번만 구하므로, 그때의 자세와 지금 자세로 피부
 *       영역을 옮기고 돌리고 키워 얼굴에 붙여 둔다 ({@link #skinMatrix}).
 *   <li>기준 뺨 2개: 이 사람 피부의 밝기. 이보다 많이 어두운 곳(안경테·머리카락·눈썹·콧구멍)은 보정하지 않는다.
 * </ul>
 */
final class LikeZzixFaceShape {
  private LikeZzixFaceShape() {}

  // 배열 배치
  static final int FACE_WIDTH = 0; // 얼굴 폭 (원본 픽셀)
  static final int ELLIPSE_OFFSET = 1; // (cx, cy, ux/a, uy/a) × 4
  static final int RATIO_OFFSET = ELLIPSE_OFFSET + 16; // 17: a/b × 4
  static final int POSE_OFFSET = RATIO_OFFSET + 4; // 21: 중심 x, y, 왼쪽→오른쪽 x, y
  static final int CHEEK_OFFSET = POSE_OFFSET + 4; // 25: 기준 뺨 (x, y) × 2
  static final int SIZE = CHEEK_OFFSET + 4; // 29

  static final int CHIN = 152;
  static final int FOREHEAD = 10;
  static final int FACE_LEFT = 234;
  static final int FACE_RIGHT = 454;
  /** 눈: 바깥·안쪽 끝, 위·아래 눈꺼풀 (왼눈, 오른눈). */
  static final int[][] EYE = {{33, 133, 159, 145}, {263, 362, 386, 374}};
  /** 입: 양 끝, 윗입술 위, 아랫입술 아래. */
  static final int[] MOUTH = {61, 291, 0, 17};
  /** 양쪽 뺨 가운데 (이 사람 피부 밝기 기준). */
  static final int[] CHEEK = {50, 280};

  /** 이보다 작은 얼굴(원본 픽셀 폭)은 보정하지 않는다 (멀리 있는 얼굴은 효과가 안 보이고 떨림만 생김). */
  static final float MIN_FACE_WIDTH = 24f;

  /** 얼굴 점 개수 (MediaPipe Face Landmarker). */
  static final int LANDMARKS = 478;

  // 보정 값 (셰이더 LikeZzixLutProgram 이 쓴다). 사진으로 맞춘 값이다: 바꾸면 iOS 도 같이 바꾼다.

  /** 주변 평균 범위(가우시안 시그마) = 얼굴 폭 × 이 값. */
  static final float SMOOTH_SIGMA = 0.035f;
  /** 가이드 필터 eps. 주변보다 어두운 쪽(잡티·그늘진 모공)은 작은 eps 로도 더 세게 지운다. 세기 1 기준. */
  static final float EPS_DARK = 0.006f;
  static final float EPS_BRIGHT = 0.02f;
  /** 결 되살리기: 얼굴 폭 × 이 거리의 아주 가는 밝기 차이(모공)를 GRAIN 만큼 돌려준다 (±GRAIN_CLIP 까지). */
  static final float GRAIN_RADIUS = 0.004f;
  static final float GRAIN = 0.9f;
  static final float GRAIN_CLIP = 0.025f;
  /** 강한 경계 보호: 얼굴 폭 × 이 거리 안에서 밝기 차이가 EDGE_LO~EDGE_HI 이면 보정을 줄인다. */
  static final float EDGE_RADIUS = 0.008f;
  static final float EDGE_LO = 0.05f;
  static final float EDGE_HI = 0.12f;
  /** 잡티 보정 섞는 비율 = min(1, 세기 × SMOOTH_GAIN). */
  static final float SMOOTH_GAIN = 1.2f;
  /** 피부톤: 색 얼룩을 주변 평균 색으로 고르는 비율, 붉은 기 줄이기, 푸른 기 조금, 밝히기. 세기 1 기준. */
  static final float EVEN = 0.7f;
  static final float RED_CUT = 0.25f;
  static final float COOL = 0.004f;
  static final float BRIGHT = 0.12f;

  /**
   * [landmarks] (x0, y0, x1, y1, …; 바로 선 이미지 0~1, 아래로 +y) 로 얼굴 값을 계산해 [out] (SIZE) 에 쓴다.
   *
   * @param k 바로 선 좌표 (a, b) → 원본 정규화 좌표 (s, t): s = k0·a + k1·b + k2, t = k3·a + k4·b + k5
   * @return 얼굴을 쓸 수 있으면 true. 너무 작거나 값이 이상하면 false (보정 안 함).
   */
  static boolean compute(
      @NonNull float[] landmarks, @NonNull float[] k, int rawW, int rawH, @NonNull float[] out) {
    if (landmarks.length < LANDMARKS * 2 || out.length < SIZE) return false;
    final float[] raw = new float[LANDMARKS * 2];
    for (int i = 0; i < LANDMARKS; i++) {
      final float a = landmarks[i * 2];
      final float b = landmarks[i * 2 + 1];
      raw[i * 2] = (k[0] * a + k[1] * b + k[2]) * rawW;
      raw[i * 2 + 1] = (k[3] * a + k[4] * b + k[5]) * rawH;
    }
    final float faceWidth = dist(raw, FACE_LEFT, FACE_RIGHT);
    if (!(faceWidth >= MIN_FACE_WIDTH)) return false; // NaN 도 여기서 걸러진다
    out[FACE_WIDTH] = faceWidth;

    // 얼굴 타원: 가로축 = 귀 쪽 양 끝, 세로 = 이마 위 ~ 턱 끝
    final float fcx = (raw[FOREHEAD * 2] + raw[CHIN * 2]) / 2f;
    final float fcy = (raw[FOREHEAD * 2 + 1] + raw[CHIN * 2 + 1]) / 2f;
    ellipse(out, 0, fcx, fcy, raw, FACE_LEFT, FACE_RIGHT, faceWidth / 2f * 1.04f,
        dist(raw, FOREHEAD, CHIN) / 2f * 1.06f);

    // 눈 (보정 제외)
    for (int e = 0; e < 2; e++) {
      final int[] idx = EYE[e];
      final float cx = (raw[idx[0] * 2] + raw[idx[1] * 2] + raw[idx[2] * 2] + raw[idx[3] * 2]) / 4f;
      final float cy =
          (raw[idx[0] * 2 + 1] + raw[idx[1] * 2 + 1] + raw[idx[2] * 2 + 1] + raw[idx[3] * 2 + 1]) / 4f;
      final float a = dist(raw, idx[0], idx[1]) / 2f * 1.25f;
      ellipse(out, 1 + e, cx, cy, raw, idx[0], idx[1], a, Math.max(dist(raw, idx[2], idx[3]) / 2f * 1.8f, a * 0.4f));
    }

    // 입 (보정 제외)
    final float mcx = (raw[MOUTH[0] * 2] + raw[MOUTH[1] * 2] + raw[MOUTH[2] * 2] + raw[MOUTH[3] * 2]) / 4f;
    final float mcy =
        (raw[MOUTH[0] * 2 + 1] + raw[MOUTH[1] * 2 + 1] + raw[MOUTH[2] * 2 + 1] + raw[MOUTH[3] * 2 + 1])
            / 4f;
    final float ma = dist(raw, MOUTH[0], MOUTH[1]) / 2f * 1.15f;
    ellipse(out, 3, mcx, mcy, raw, MOUTH[0], MOUTH[1], ma,
        Math.max(dist(raw, MOUTH[2], MOUTH[3]) / 2f * 1.25f, ma * 0.35f));

    // 자세
    out[POSE_OFFSET] = fcx;
    out[POSE_OFFSET + 1] = fcy;
    out[POSE_OFFSET + 2] = raw[FACE_RIGHT * 2] - raw[FACE_LEFT * 2];
    out[POSE_OFFSET + 3] = raw[FACE_RIGHT * 2 + 1] - raw[FACE_LEFT * 2 + 1];

    // 기준 뺨
    for (int i = 0; i < 2; i++) {
      out[CHEEK_OFFSET + i * 2] = raw[CHEEK[i] * 2];
      out[CHEEK_OFFSET + i * 2 + 1] = raw[CHEEK[i] * 2 + 1];
    }

    for (int i = 0; i < SIZE; i++) {
      if (Float.isNaN(out[i]) || Float.isInfinite(out[i])) return false;
    }
    return true;
  }

  /**
   * 셰이더가 피부 영역 텍스처를 읽을 위치: 피부 uv = M·uv + o (uv 는 입력 텍스처 0~1). [out] 은 {m00, m10, m01, m11, ox,
   * oy} (mat2 열 우선 + 이동).
   *
   * <p>피부 영역은 [old] 자세의 프레임에서 구한 바로 선 이미지다. 지금 픽셀 q(입력 픽셀)를 얼굴 기준 위치로 바꾼 뒤
   * [old] 자세로 되돌려 그 프레임의 픽셀 q' = c_old + T·(q - c_cur), T = R_old·R_cur⁻¹ (R 은 "왼쪽 → 오른쪽" 벡터로 만든
   * 회전·크기) 을 찾고, 바로 선 좌표 (a, b) = K⁻¹·(q'/크기 - (k2, k5)) 로 바꾼다. [cur] 과 [old] 가 같으면 T 는 단위
   * 행렬이다.
   *
   * @return 계산할 수 없으면 (얼굴 폭 0, 회전 행렬이 특이) false
   */
  static boolean skinMatrix(
      @NonNull float[] cur, @NonNull float[] old, @NonNull float[] k, int w, int h, @NonNull float[] out) {
    final float cx = cur[POSE_OFFSET], cy = cur[POSE_OFFSET + 1];
    final float cu = cur[POSE_OFFSET + 2], cv = cur[POSE_OFFSET + 3];
    final float ox = old[POSE_OFFSET], oy = old[POSE_OFFSET + 1];
    final float ou = old[POSE_OFFSET + 2], ov = old[POSE_OFFSET + 3];
    final float n = cu * cu + cv * cv;
    final float det = k[0] * k[4] - k[1] * k[3];
    if (!(n > 0f) || det == 0f || w <= 0 || h <= 0) return false;
    // R = [[u, -v], [v, u]] → T = R_old·R_cur⁻¹ = [[a, -b], [b, a]]
    final float a = (ou * cu + ov * cv) / n;
    final float b = (ov * cu - ou * cv) / n;
    // q' = T·q + t (픽셀)
    final float tx = ox - (a * cx - b * cy);
    final float ty = oy - (b * cx + a * cy);
    // uv 기준: q = S·uv, uv' = S⁻¹·q' → uv' = (S⁻¹·T·S)·uv + S⁻¹·t
    final float p00 = a, p01 = -b * h / w, p10 = b * w / h, p11 = a;
    final float px = tx / w - k[2], py = ty / h - k[5];
    // 바로 선 = K⁻¹·(uv' - (k2, k5)), K⁻¹ = [[k4, -k1], [-k3, k0]] / det
    final float i00 = k[4] / det, i01 = -k[1] / det, i10 = -k[3] / det, i11 = k[0] / det;
    out[0] = i00 * p00 + i01 * p10; // m00
    out[1] = i10 * p00 + i11 * p10; // m10
    out[2] = i00 * p01 + i01 * p11; // m01
    out[3] = i10 * p01 + i11 * p11; // m11
    out[4] = i00 * px + i01 * py;
    out[5] = i10 * px + i11 * py;
    return true;
  }

  /** 타원 [index]: 중심, 가로축 방향(점 from → to), 가로 반지름 a, 세로 반지름 b. */
  private static void ellipse(
      float[] out, int index, float cx, float cy, float[] raw, int from, int to, float a, float b) {
    float ux = raw[to * 2] - raw[from * 2];
    float uy = raw[to * 2 + 1] - raw[from * 2 + 1];
    final float len = (float) Math.hypot(ux, uy);
    if (len > 0f) {
      ux /= len;
      uy /= len;
    } else {
      ux = 1f;
      uy = 0f;
    }
    final int o = ELLIPSE_OFFSET + index * 4;
    out[o] = cx;
    out[o + 1] = cy;
    out[o + 2] = ux / a;
    out[o + 3] = uy / a;
    out[RATIO_OFFSET + index] = a / b;
  }

  private static float dist(float[] raw, int i, int j) {
    return (float) Math.hypot(raw[i * 2] - raw[j * 2], raw[i * 2 + 1] - raw[j * 2 + 1]);
  }

  /**
   * 원본 버퍼를 시계 방향으로 [degrees] 돌리면 바로 선다고 할 때 바로 선 좌표 → 원본 좌표 계수. (EXIF 회전 90·180·270
   * 과 같다.)
   */
  @NonNull
  static float[] rotationCoefficients(int degrees) {
    switch (((degrees % 360) + 360) % 360) {
      case 90: return new float[] {0, 1, 0, -1, 0, 1};
      case 180: return new float[] {-1, 0, 1, 0, -1, 1};
      case 270: return new float[] {0, -1, 1, 1, 0, 0};
      default: return new float[] {1, 0, 0, 0, 1, 0};
    }
  }

  /** EXIF 방향 값(1~8)의 바로 선 좌표 → 원본 좌표 계수. */
  @NonNull
  static float[] exifCoefficients(int orientation) {
    switch (orientation) {
      case 2: return new float[] {-1, 0, 1, 0, 1, 0}; // FLIP_HORIZONTAL
      case 3: return new float[] {-1, 0, 1, 0, -1, 1}; // ROTATE_180
      case 4: return new float[] {1, 0, 0, 0, -1, 1}; // FLIP_VERTICAL
      case 5: return new float[] {0, 1, 0, 1, 0, 0}; // TRANSPOSE
      case 6: return new float[] {0, 1, 0, -1, 0, 1}; // ROTATE_90
      case 7: return new float[] {0, -1, 1, -1, 0, 1}; // TRANSVERSE
      case 8: return new float[] {0, -1, 1, 1, 0, 0}; // ROTATE_270
      default: return new float[] {1, 0, 0, 0, 1, 0};
    }
  }

  /**
   * 출력 uv → 원본 uv 행렬(열 우선 4×4). 출력 u 를 바로 선 a, 출력 v 를 바로 선 b 로 놓으므로 glReadPixels 로 읽은 첫
   * 줄(v = 0)이 바로 선 이미지 맨 위가 된다. (cx, cy, cw, ch) 는 바로 선 이미지에서 자를 영역(0~1).
   */
  @NonNull
  static float[] texMatrix(@NonNull float[] k, float cx, float cy, float cw, float ch) {
    final float[] m = new float[16];
    m[0] = k[0] * cw;
    m[1] = k[3] * cw;
    m[4] = k[1] * ch;
    m[5] = k[4] * ch;
    m[10] = 1f;
    m[12] = k[0] * cx + k[1] * cy + k[2];
    m[13] = k[3] * cx + k[4] * cy + k[5];
    m[15] = 1f;
    return m;
  }
}
