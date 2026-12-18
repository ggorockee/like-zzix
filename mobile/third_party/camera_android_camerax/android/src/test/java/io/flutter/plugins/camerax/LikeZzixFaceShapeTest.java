// [LikeZZIX] 뷰티 보정 얼굴 값 계산 테스트. 원본 플러그인에는 없는 파일.

package io.flutter.plugins.camerax;

import static org.junit.Assert.assertArrayEquals;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;

import org.junit.Test;

public class LikeZzixFaceShapeTest {
  private static final float EPS = 1e-4f;

  /** 바로 선 1000×1000 이미지의 가운데에 폭 400 인 얼굴. */
  private static float[] face() {
    final float[] lm = new float[LikeZzixFaceShape.LANDMARKS * 2];
    set(lm, LikeZzixFaceShape.FACE_LEFT, 0.3f, 0.5f);
    set(lm, LikeZzixFaceShape.FACE_RIGHT, 0.7f, 0.5f);
    set(lm, LikeZzixFaceShape.CHIN, 0.5f, 0.8f);
    set(lm, LikeZzixFaceShape.FOREHEAD, 0.5f, 0.2f);
    // 왼눈 (33 바깥, 133 안쪽, 159 위, 145 아래), 오른눈 대칭
    set(lm, 33, 0.36f, 0.42f);
    set(lm, 133, 0.44f, 0.42f);
    set(lm, 159, 0.40f, 0.41f);
    set(lm, 145, 0.40f, 0.43f);
    set(lm, 263, 0.64f, 0.42f);
    set(lm, 362, 0.56f, 0.42f);
    set(lm, 386, 0.60f, 0.41f);
    set(lm, 374, 0.60f, 0.43f);
    // 입
    set(lm, 61, 0.44f, 0.66f);
    set(lm, 291, 0.56f, 0.66f);
    set(lm, 0, 0.5f, 0.64f);
    set(lm, 17, 0.5f, 0.69f);
    return lm;
  }

  private static void set(float[] lm, int index, float x, float y) {
    lm[index * 2] = x;
    lm[index * 2 + 1] = y;
  }

  @Test
  public void measuresFaceWidth() {
    final float[] out = new float[LikeZzixFaceShape.SIZE];
    assertTrue(
        LikeZzixFaceShape.compute(face(), LikeZzixFaceShape.rotationCoefficients(0), 1000, 1000, out));
    assertEquals(400f, out[LikeZzixFaceShape.FACE_WIDTH], 0.01f);
  }

  @Test
  public void skipsTinyOrMissingFace() {
    final float[] out = new float[LikeZzixFaceShape.SIZE];
    final float[] k = LikeZzixFaceShape.rotationCoefficients(0);
    // 원본 50 픽셀 이미지면 얼굴 폭 20 < MIN_FACE_WIDTH 라 보정하지 않는다
    assertTrue(!LikeZzixFaceShape.compute(face(), k, 50, 50, out));
    assertTrue(!LikeZzixFaceShape.compute(new float[10], k, 1000, 1000, out));
  }

  @Test
  public void rotatedBufferGivesSameShapeInBufferPixels() {
    // 버퍼(가로 1000, 세로 800)를 시계 방향 90도 돌리면 바로 선 800×1000.
    final float[] k = LikeZzixFaceShape.rotationCoefficients(90);
    final float[] out = new float[LikeZzixFaceShape.SIZE];
    assertTrue(LikeZzixFaceShape.compute(face(), k, 1000, 800, out));
    // 바로 선 좌표 폭 0.4 × 800 = 320
    assertEquals(320f, out[LikeZzixFaceShape.FACE_WIDTH], 0.01f);
    // 바로 선 (a, b) → 버퍼 (b·1000, (1-a)·800). 입 가운데 (0.5, 0.6625) → (662.5, 400)
    final int mouth = LikeZzixFaceShape.ELLIPSE_OFFSET + 3 * 4;
    assertEquals(662.5f, out[mouth], 0.01f);
    assertEquals(400f, out[mouth + 1], 0.01f);
  }

  @Test
  public void rotation90MovesUprightTopLeftToBufferBottomLeft() {
    final float[] k = LikeZzixFaceShape.rotationCoefficients(90);
    // a = 0, b = 0 → s = k2, t = k5
    assertEquals(0f, k[2], EPS);
    assertEquals(1f, k[5], EPS);
    assertArrayEquals(LikeZzixFaceShape.exifCoefficients(6), k, EPS);
    assertArrayEquals(LikeZzixFaceShape.exifCoefficients(3), LikeZzixFaceShape.rotationCoefficients(180), EPS);
    assertArrayEquals(LikeZzixFaceShape.exifCoefficients(8), LikeZzixFaceShape.rotationCoefficients(270), EPS);
    assertArrayEquals(LikeZzixFaceShape.exifCoefficients(1), LikeZzixFaceShape.rotationCoefficients(-360), EPS);
  }

  @Test
  public void photoMatrixMatchesFaceShapeMatrix() {
    final int[] crop = {0, 125, 1000, 750};
    final float[] photo = LikeZzixPhotoProcessor.texMatrix(6, crop, 1000, 1000);
    final float[] shape =
        LikeZzixFaceShape.texMatrix(LikeZzixFaceShape.exifCoefficients(6), 0f, 0.125f, 1f, 0.75f);
    assertArrayEquals(shape, photo, EPS);
  }

  /** 타원 거리 (셰이더 ell 과 같은 식). */
  private static float ell(float[] out, int index, float x, float y) {
    final int o = LikeZzixFaceShape.ELLIPSE_OFFSET + index * 4;
    final float dx = x - out[o];
    final float dy = y - out[o + 1];
    final float u = dx * out[o + 2] + dy * out[o + 3];
    final float v = (dx * out[o + 3] - dy * out[o + 2]) * out[LikeZzixFaceShape.RATIO_OFFSET + index];
    return (float) Math.sqrt(u * u + v * v);
  }

  @Test
  public void skinAreaCoversCheeksButNotEyesOrMouth() {
    final float[] out = new float[LikeZzixFaceShape.SIZE];
    assertTrue(
        LikeZzixFaceShape.compute(face(), LikeZzixFaceShape.rotationCoefficients(0), 1000, 1000, out));
    // 얼굴 타원: 가로 반지름 ≈ 208, 세로 ≈ 318, 가운데 (500, 500)
    assertTrue("볼은 얼굴 안", ell(out, 0, 380f, 560f) < 0.8f);
    assertTrue("이마도 얼굴 안", ell(out, 0, 500f, 260f) < 1f);
    assertTrue("배경은 밖", ell(out, 0, 150f, 500f) > 1f);
    assertTrue("턱 아래 목은 밖", ell(out, 0, 500f, 850f) > 1f);
    // 눈 타원: 눈 가운데는 안, 볼은 밖
    assertTrue(ell(out, 1, 400f, 420f) < 0.1f);
    assertTrue(ell(out, 2, 600f, 420f) < 0.1f);
    assertTrue("눈 밑 볼은 보정", ell(out, 1, 400f, 500f) > 1.4f);
    // 입 타원
    assertTrue(ell(out, 3, 500f, 665f) < 0.5f);
    assertTrue("입 옆 볼은 보정", ell(out, 3, 380f, 665f) > 1.3f);
  }

  /**
   * 셰이더의 "입력 텍스처 uv → 바로 선 uv" (LikeZzixLutProgram.setBeauty 의 K⁻¹ 계산과 같은 식). 모든 회전·EXIF 에서
   * 바로 선 → 입력 → 바로 선 이 제자리로 돌아와야 피부 영역이 얼굴 위에 정확히 겹친다.
   */
  @Test
  public void uprightInverseRoundTrips() {
    final float[][] all = new float[12][];
    for (int i = 0; i < 4; i++) all[i] = LikeZzixFaceShape.rotationCoefficients(i * 90);
    for (int i = 1; i <= 8; i++) all[3 + i] = LikeZzixFaceShape.exifCoefficients(i);
    for (float[] k : all) {
      final float det = k[0] * k[4] - k[1] * k[3];
      final float a = 0.3f;
      final float b = 0.8f;
      final float s = k[0] * a + k[1] * b + k[2];
      final float t = k[3] * a + k[4] * b + k[5];
      final float ds = s - k[2];
      final float dt = t - k[5];
      assertEquals(a, (k[4] * ds - k[1] * dt) / det, EPS);
      assertEquals(b, (-k[3] * ds + k[0] * dt) / det, EPS);
    }
  }

  /** 바로 선 좌표 전체를 (da, db) 만큼 옮긴 얼굴. */
  private static float[] moved(float da, float db) {
    final float[] lm = face();
    for (int i = 0; i < LikeZzixFaceShape.LANDMARKS; i++) {
      if (lm[i * 2] == 0f && lm[i * 2 + 1] == 0f) continue; // 설정하지 않은 점
      lm[i * 2] += da;
      lm[i * 2 + 1] += db;
    }
    return lm;
  }

  /** 피부 영역 읽는 위치: M·uv + o (skinMatrix 결과). */
  private static float[] apply(float[] m, float u, float v) {
    return new float[] {m[0] * u + m[2] * v + m[4], m[1] * u + m[3] * v + m[5]};
  }

  @Test
  public void skinMaskFollowsMovedFace() {
    // 버퍼 1000×800, 시계 방향 90도 회전 (휴대폰 세로)
    final float[] k = LikeZzixFaceShape.rotationCoefficients(90);
    final float[] old = new float[LikeZzixFaceShape.SIZE];
    final float[] cur = new float[LikeZzixFaceShape.SIZE];
    assertTrue(LikeZzixFaceShape.compute(face(), k, 1000, 800, old));
    assertTrue(LikeZzixFaceShape.compute(moved(0.1f, -0.05f), k, 1000, 800, cur));
    final float[] m = new float[6];

    // 자세가 같으면: 입 가운데(입력 픽셀) → 바로 선 입 가운데 (0.5, 0.6625)
    assertTrue(LikeZzixFaceShape.skinMatrix(old, old, k, 1000, 800, m));
    final int mouth = LikeZzixFaceShape.ELLIPSE_OFFSET + 3 * 4;
    float[] at = apply(m, old[mouth] / 1000f, old[mouth + 1] / 800f);
    assertEquals(0.5f, at[0], 1e-3f);
    assertEquals(0.6625f, at[1], 1e-3f);

    // 얼굴이 옮겨 가도 지금 입 위치는 그때 프레임의 입 위치를 읽는다
    assertTrue(LikeZzixFaceShape.skinMatrix(cur, old, k, 1000, 800, m));
    at = apply(m, cur[mouth] / 1000f, cur[mouth + 1] / 800f);
    assertEquals(0.5f, at[0], 1e-3f);
    assertEquals(0.6625f, at[1], 1e-3f);
  }
}
