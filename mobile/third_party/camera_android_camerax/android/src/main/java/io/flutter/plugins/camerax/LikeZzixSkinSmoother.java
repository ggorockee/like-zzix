// [LikeZZIX] 피부 보정용 주변 평균·밝기 분산 텍스처를 낮은 해상도에서 만든다. 원본 플러그인에는 없는 파일.

package io.flutter.plugins.camerax;

import android.opengl.GLES11Ext;
import android.opengl.GLES20;

/**
 * 입력 텍스처(카메라 OES 또는 사진 2D)를 입력과 같은 uv 배치로 작게 줄여 가이드 필터 재료를 만든다.
 *
 * <ol>
 *   <li>축소: 긴 변 {@link #LOW_SIZE}, 4점 평균 (계단 무늬 방지)
 *   <li>평균 m: 가로·세로 가우시안
 *   <li>분산 v: d = 축소 밝기 - m 밝기 로 R = min(1, d²×32), G = min(1, d²×2) 를 다시 가로·세로 가우시안. 8비트에
 *       담기 위해 두 범위로 나눴다: R 은 잡티 정도의 작은 차이를 촘촘히, G 는 안경테·눈썹 같은 큰 차이까지. 셰이더는 R 이
 *       꽉 차지 않았으면 R/32, 찼으면 G/2 를 쓴다.
 * </ol>
 *
 * <p>가우시안 범위는 얼굴 폭에 비례(LikeZzixFaceShape.SMOOTH_SIGMA)해서 얼굴이 멀든 가깝든, 미리보기든 큰 사진이든 같은
 * 정도로 매끈해진다. 모든 패스가 작은 텍스처라 미리보기 프레임마다 돌려도 가볍다. GL 스레드에서만 쓴다.
 */
final class LikeZzixSkinSmoother {
  /** 축소 이미지의 긴 변. */
  static final int LOW_SIZE = 480;

  /** 가우시안 탭 9개 (σ = 2 탭). */
  private static final float[] WEIGHTS = gaussian();

  private static final String DOWN =
      "varying vec2 vUv;\n"
          + "uniform vec2 uTexel;\n"
          + "void main() {\n"
          + "  vec3 c = texture2D(uInput, vUv + vec2(-uTexel.x, -uTexel.y)).rgb\n"
          + "      + texture2D(uInput, vUv + vec2(uTexel.x, -uTexel.y)).rgb\n"
          + "      + texture2D(uInput, vUv + vec2(-uTexel.x, uTexel.y)).rgb\n"
          + "      + texture2D(uInput, vUv + vec2(uTexel.x, uTexel.y)).rgb;\n"
          + "  gl_FragColor = vec4(c * 0.25, 1.0);\n"
          + "}\n";

  private static final String BLUR =
      "varying vec2 vUv;\n"
          + "uniform sampler2D uInput;\n"
          + "uniform vec2 uStep;\n"
          + "uniform float uW[5];\n"
          + "void main() {\n"
          + "  vec4 sum = texture2D(uInput, vUv) * uW[0];\n"
          + "  for (int i = 1; i < 5; i++) {\n"
          + "    vec2 o = uStep * float(i);\n"
          + "    sum += (texture2D(uInput, vUv + o) + texture2D(uInput, vUv - o)) * uW[i];\n"
          + "  }\n"
          + "  gl_FragColor = sum;\n"
          + "}\n";

  private static final String VARIANCE =
      "varying vec2 vUv;\n"
          + "uniform sampler2D uInput;\n"
          + "uniform sampler2D uMean;\n"
          + "void main() {\n"
          + "  vec3 w = vec3(0.299, 0.587, 0.114);\n"
          + "  float d = dot(texture2D(uInput, vUv).rgb - texture2D(uMean, vUv).rgb, w);\n"
          + "  gl_FragColor = vec4(min(1.0, d * d * 32.0), min(1.0, d * d * 2.0), 0.0, 1.0);\n"
          + "}\n";

  /** uv 그대로 (출력 uv = 입력 uv). */
  private static final float[] IDENTITY = {
    1f, 0f, 0f, 0f,
    0f, 1f, 0f, 0f,
    0f, 0f, 1f, 0f,
    0f, 0f, 0f, 1f,
  };

  private final boolean external;
  private final Pass down;
  private final Pass blur;
  private final Pass variance;
  private final int downTexel;
  private final int blurStep;
  private final int blurWeights;
  private final int varianceMean;

  private int lowW;
  private int lowH;
  // 0 축소, 1 임시, 2 평균, 3 분산
  private final int[] textures = new int[4];
  private final int[] framebuffers = new int[4];
  private boolean ready;

  LikeZzixSkinSmoother(boolean external) {
    this.external = external;
    down =
        new Pass(
            (external ? "#extension GL_OES_EGL_image_external : require\n" : "")
                + LikeZzixLutProgram.PRECISION
                + (external ? "uniform samplerExternalOES uInput;\n" : "uniform sampler2D uInput;\n")
                + DOWN);
    blur = new Pass(LikeZzixLutProgram.PRECISION + BLUR);
    variance = new Pass(LikeZzixLutProgram.PRECISION + VARIANCE);
    downTexel = GLES20.glGetUniformLocation(down.program, "uTexel");
    blurStep = GLES20.glGetUniformLocation(blur.program, "uStep");
    blurWeights = GLES20.glGetUniformLocation(blur.program, "uW");
    varianceMean = GLES20.glGetUniformLocation(variance.program, "uMean");
  }

  /** 마지막 {@link #run} 이 끝나 평균·분산 텍스처를 쓸 수 있는지. */
  boolean ready() {
    return ready;
  }

  int meanTexture() {
    return textures[2];
  }

  int varTexture() {
    return textures[3];
  }

  /**
   * [inputTexture] ([inputW]×[inputH]) 로 평균·분산을 만든다. [faceWidth] 는 원본 픽셀 얼굴 폭. 끝나면 기본
   * 프레임버퍼로 돌려 두지 않으므로 호출 쪽이 다시 묶는다.
   */
  void run(int inputTexture, int inputW, int inputH, float faceWidth) {
    ready = false;
    final float scale = Math.min(1f, (float) LOW_SIZE / Math.max(inputW, inputH));
    ensureSize(Math.max(1, Math.round(inputW * scale)), Math.max(1, Math.round(inputH * scale)));
    GLES20.glViewport(0, 0, lowW, lowH);

    // 1. 축소: 축소 픽셀 하나가 덮는 원본 영역의 4점 평균
    bind(0);
    down.use();
    GLES20.glActiveTexture(GLES20.GL_TEXTURE0);
    GLES20.glBindTexture(external ? GLES11Ext.GL_TEXTURE_EXTERNAL_OES : GLES20.GL_TEXTURE_2D, inputTexture);
    GLES20.glUniform1i(down.input, 0);
    GLES20.glUniform2f(downTexel, 0.25f / lowW, 0.25f / lowH);
    down.draw();

    // 2. 평균
    final float sigma = Math.max(0.5f, faceWidth * scale * LikeZzixFaceShape.SMOOTH_SIGMA);
    final float step = sigma / 2f; // 탭 간격 (σ = 2 탭)
    blur(0, 2, step);

    // 3. 분산
    bind(3);
    variance.use();
    GLES20.glActiveTexture(GLES20.GL_TEXTURE0);
    GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, textures[0]);
    GLES20.glUniform1i(variance.input, 0);
    GLES20.glActiveTexture(GLES20.GL_TEXTURE1);
    GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, textures[2]);
    GLES20.glUniform1i(varianceMean, 1);
    variance.draw();
    GLES20.glActiveTexture(GLES20.GL_TEXTURE0);
    blur(3, 3, step);

    LikeZzixLutProgram.checkGl("피부 보정 준비");
    ready = true;
  }

  /** textures[from] → 가로 → textures[1] → 세로 → textures[to]. */
  private void blur(int from, int to, float step) {
    blur.use();
    GLES20.glUniform1fv(blurWeights, WEIGHTS.length, WEIGHTS, 0);
    GLES20.glActiveTexture(GLES20.GL_TEXTURE0);
    GLES20.glUniform1i(blur.input, 0);

    bind(1);
    GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, textures[from]);
    GLES20.glUniform2f(blurStep, step / lowW, 0f);
    blur.draw();

    bind(to);
    GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, textures[1]);
    GLES20.glUniform2f(blurStep, 0f, step / lowH);
    blur.draw();
  }

  private void bind(int index) {
    GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, framebuffers[index]);
  }

  private void ensureSize(int w, int h) {
    if (w == lowW && h == lowH && textures[0] != 0) return;
    releaseTargets();
    lowW = w;
    lowH = h;
    GLES20.glGenFramebuffers(4, framebuffers, 0);
    for (int i = 0; i < 4; i++) {
      textures[i] = LikeZzixLutProgram.createTexture(GLES20.GL_TEXTURE_2D);
      GLES20.glTexImage2D(
          GLES20.GL_TEXTURE_2D, 0, GLES20.GL_RGBA, w, h, 0,
          GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, null);
      GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, framebuffers[i]);
      GLES20.glFramebufferTexture2D(
          GLES20.GL_FRAMEBUFFER, GLES20.GL_COLOR_ATTACHMENT0, GLES20.GL_TEXTURE_2D, textures[i], 0);
      final int status = GLES20.glCheckFramebufferStatus(GLES20.GL_FRAMEBUFFER);
      if (status != GLES20.GL_FRAMEBUFFER_COMPLETE) {
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, 0);
        throw new IllegalStateException("피부 보정 프레임버퍼 준비 실패 0x" + Integer.toHexString(status));
      }
    }
    GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, 0);
  }

  private void releaseTargets() {
    if (framebuffers[0] != 0) GLES20.glDeleteFramebuffers(4, framebuffers, 0);
    if (textures[0] != 0) GLES20.glDeleteTextures(4, textures, 0);
    for (int i = 0; i < 4; i++) {
      framebuffers[i] = 0;
      textures[i] = 0;
    }
    lowW = 0;
    lowH = 0;
    ready = false;
  }

  void release() {
    releaseTargets();
    down.release();
    blur.release();
    variance.release();
  }

  private static float[] gaussian() {
    final float[] w = new float[5];
    float sum = 0f;
    for (int i = 0; i < 5; i++) {
      w[i] = (float) Math.exp(-(i * i) / 8.0);
      sum += i == 0 ? w[i] : 2f * w[i];
    }
    for (int i = 0; i < 5; i++) w[i] /= sum;
    return w;
  }

  /** 화면 전체 사각형 하나를 그리는 단순 프로그램 (uv 그대로). */
  private static final class Pass {
    final int program;
    final int aPos;
    final int aUv;
    final int input;
    final int texMatrix;

    Pass(String fragment) {
      program =
          LikeZzixLutProgram.link(
              LikeZzixLutProgram.compile(GLES20.GL_VERTEX_SHADER, LikeZzixLutProgram.VERTEX),
              LikeZzixLutProgram.compile(GLES20.GL_FRAGMENT_SHADER, fragment));
      aPos = GLES20.glGetAttribLocation(program, "aPos");
      aUv = GLES20.glGetAttribLocation(program, "aUv");
      input = GLES20.glGetUniformLocation(program, "uInput");
      texMatrix = GLES20.glGetUniformLocation(program, "uTexMatrix");
    }

    void use() {
      GLES20.glUseProgram(program);
      GLES20.glUniformMatrix4fv(texMatrix, 1, false, IDENTITY, 0);
    }

    void draw() {
      LikeZzixLutProgram.drawQuad(aPos, aUv);
    }

    void release() {
      GLES20.glDeleteProgram(program);
    }
  }
}
