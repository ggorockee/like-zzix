// [LikeZZIX] 뷰티(피부 보정) + 색감 필터(LUT) 셰이더. 미리보기와 저장 사진이 같은 코드로 그려 결과가 같다. 원본
// 플러그인에는 없는 파일. iOS 셰이더와 같은 계산이다 (바꾸면 둘 다 바꾼다).

package io.flutter.plugins.camerax;

import android.opengl.GLES11Ext;
import android.opengl.GLES20;
import android.opengl.GLUtils;
import androidx.annotation.Nullable;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.FloatBuffer;

/**
 * 입력 텍스처를 화면 전체 사각형에 그리면서 뷰티 보정과 LUT 를 적용한다.
 *
 * <p>뷰티 보정은 피부 구분 모델이 찾은 "얼굴 피부·몸 피부" 대략 범위(넓게 흐림) 안에서, 지금 프레임의 픽셀이 피부색이고
 * 기준 뺨보다 많이 어둡지 않은 곳에만 걸린다. 모델 결과는 몇 프레임 늦으므로 경계는 지금 픽셀로 정해야 움직여도 보정이
 * 얼굴에서 밀리지 않는다. 밝기와 색을 나눠 다룬다 (YCbCr).
 *
 * <ol>
 *   <li>잡티 (밝기, 얼굴 피부): 가이드 필터 y = m + v/(v+eps)·(c - m). 낮은 해상도의 주변 평균 m·분산 v 는
 *       LikeZzixSkinSmoother 가 만든다. 주변보다 어두운 쪽(잡티·그늘진 모공)은 eps 를 작게 잡아도 더 세게 지운다.
 *   <li>결 되살리기: 원본의 아주 가는 밝기 차이(모공)를 돌려줘 플라스틱처럼 뭉개지지 않게 한다.
 *   <li>경계 보호: 가까운 곳과 밝기 차이가 큰 곳(콧볼·쌍꺼풀 선)은 줄인다. 눈·입 타원 안은 잡티 보정을 하지 않는다.
 *   <li>피부톤 (색, 얼굴+목 피부): 붉은 얼룩을 주변 평균 색으로 고르고, 붉은 기를 조금 빼고, 조금 밝힌다. 얼굴과 목에
 *       같이 걸어 얼굴만 떠 보이지 않게 한다.
 * </ol>
 *
 * <p>LUT 는 512×512 PNG: 64단계, 8×8 칸. 칸 번호 = 파랑, 칸 안의 가로 = 빨강, 세로(위에서 아래) = 초록.
 */
final class LikeZzixLutProgram {
  static final String VERTEX =
      "attribute vec4 aPos;\n"
          + "attribute vec4 aUv;\n"
          + "uniform mat4 uTexMatrix;\n"
          + "varying vec2 vUv;\n"
          + "void main() {\n"
          + "  gl_Position = aPos;\n"
          + "  vUv = (uTexMatrix * aUv).xy;\n"
          + "}\n";

  static final String PRECISION =
      "#ifdef GL_FRAGMENT_PRECISION_HIGH\n"
          + "precision highp float;\n"
          + "#else\n"
          + "precision mediump float;\n"
          + "#endif\n";

  /** GLSL 실수 리터럴 (지수 표기 없이). */
  private static String f(float v) {
    return String.format(java.util.Locale.US, "%.6f", v);
  }

  private static String fragment(boolean external) {
    return (external ? "#extension GL_OES_EGL_image_external : require\n" : "")
        + PRECISION
        + "varying vec2 vUv;\n"
        + (external ? "uniform samplerExternalOES uInput;\n" : "uniform sampler2D uInput;\n")
        + "uniform sampler2D uLut;\n"
        + "uniform sampler2D uMean;\n"
        + "uniform sampler2D uVar;\n"
        + "uniform sampler2D uSkin;\n"
        + "uniform float uUseLut;\n"
        + "uniform float uSkinOn;\n"
        + "uniform float uAspect;\n"
        + "uniform vec4 uEllipse[4];\n"
        + "uniform vec4 uRatio;\n"
        + "uniform float uT;\n"
        + "uniform float uFaceWidth;\n"
        + "uniform vec2 uTexel;\n"
        + "uniform vec4 uCheek;\n"
        + "uniform mat2 uSkinMat;\n"
        + "uniform vec2 uSkinOffset;\n"
        + "const vec3 LUMA = vec3(0.299, 0.587, 0.114);\n"
        + "float ell(vec2 p, vec4 e, float ratio) {\n"
        + "  vec2 d = p - e.xy;\n"
        + "  float x = dot(d, e.zw);\n"
        + "  float y = (d.x * e.w - d.y * e.z) * ratio;\n"
        + "  return sqrt(x * x + y * y);\n"
        + "}\n"
        + "float lum(vec2 uv) {\n"
        + "  return dot(texture2D(uInput, uv).rgb, LUMA);\n"
        + "}\n"
        // 가로·세로 4점 평균 밝기 (거리 o, 텍스처 uv 단위)
        + "float around(vec2 uv, vec2 o) {\n"
        + "  return 0.25 * (lum(uv + vec2(o.x, 0.0)) + lum(uv - vec2(o.x, 0.0))\n"
        + "      + lum(uv + vec2(0.0, o.y)) + lum(uv - vec2(0.0, o.y)));\n"
        + "}\n"
        // 피부색 정도 (YCbCr, 주변 평균 색으로 판단해 점·주근깨 위에서도 끊기지 않게)
        + "float skinTone(vec3 m) {\n"
        + "  float cb = -0.1687 * m.r - 0.3313 * m.g + 0.5 * m.b + 0.5;\n"
        + "  float cr = 0.5 * m.r - 0.4187 * m.g - 0.0813 * m.b + 0.5;\n"
        + "  float y = dot(m, LUMA);\n"
        + "  return smoothstep(0.26, 0.31, cb) * (1.0 - smoothstep(0.50, 0.55, cb))\n"
        + "      * smoothstep(0.50, 0.54, cr) * (1.0 - smoothstep(0.68, 0.73, cr))\n"
        + "      * smoothstep(0.10, 0.2, y);\n"
        + "}\n"
        + "vec3 applyLut(vec3 c) {\n"
        + "  float b = c.b * 63.0;\n"
        + "  float b1 = floor(b);\n"
        + "  float b2 = min(b1 + 1.0, 63.0);\n"
        + "  vec2 q1 = vec2(mod(b1, 8.0), floor(b1 / 8.0));\n"
        + "  vec2 q2 = vec2(mod(b2, 8.0), floor(b2 / 8.0));\n"
        + "  vec2 rg = c.rg * 63.0 + 0.5;\n"
        + "  vec3 n1 = texture2D(uLut, (q1 * 64.0 + rg) / 512.0).rgb;\n"
        + "  vec3 n2 = texture2D(uLut, (q2 * 64.0 + rg) / 512.0).rgb;\n"
        + "  return mix(n1, n2, b - b1);\n"
        + "}\n"
        + "vec3 beauty(vec3 c, vec2 uv) {\n"
        // 대략의 범위: 피부 구분 모델 결과를 넓게 흐린 것 (R = 얼굴 피부, A = 몸 피부). 지금 얼굴 위치에 맞춰 읽는다.
        + "  vec2 skin = texture2D(uSkin, uSkinMat * uv + uSkinOffset).ra;\n"
        + "  float faceSkin = skin.x;\n"
        + "  float anySkin = min(1.0, skin.x + skin.y);\n"
        + "  if (anySkin < 0.004) return c;\n"
        + "  vec3 m = texture2D(uMean, uv).rgb;\n"
        + "  vec2 vv = texture2D(uVar, uv).rg;\n"
        + "  float v = vv.r < 0.98 ? vv.r / 32.0 : vv.g / 2.0;\n"
        + "  float yc = dot(c, LUMA);\n"
        + "  float ym = dot(m, LUMA);\n"
        // 정확한 경계는 지금 프레임으로: 피부색 + 기준 뺨보다 많이 어둡지 않은 곳
        + "  float tone = skinTone(m);\n"
        + "  float ref = 0.5 * (dot(texture2D(uMean, uCheek.xy).rgb, LUMA) + dot(texture2D(uMean, uCheek.zw).rgb, LUMA));\n"
        + "  float d = yc - ym;\n"
        // 1. 잡티
        + "  float eps = (d < 0.0 ? " + f(LikeZzixFaceShape.EPS_DARK) + " : " + f(LikeZzixFaceShape.EPS_BRIGHT)
        + ") * (0.3 + 0.7 * uT);\n"
        + "  float w = v / (v + eps);\n"
        // 2. 결 되살리기
        + "  vec2 grain = uTexel * max(1.0, uFaceWidth * " + f(LikeZzixFaceShape.GRAIN_RADIUS) + ");\n"
        + "  float hp = clamp(yc - around(uv, grain), -" + f(LikeZzixFaceShape.GRAIN_CLIP) + ", "
        + f(LikeZzixFaceShape.GRAIN_CLIP) + ");\n"
        + "  float ys = ym + w * d + hp * " + f(LikeZzixFaceShape.GRAIN) + " * (1.0 - w);\n"
        // 3. 경계 보호 + 눈·입 제외
        + "  vec2 eo = uTexel * max(1.0, uFaceWidth * " + f(LikeZzixFaceShape.EDGE_RADIUS) + ");\n"
        + "  float near = around(uv, eo);\n"
        + "  float edge = smoothstep(" + f(LikeZzixFaceShape.EDGE_LO) + ", " + f(LikeZzixFaceShape.EDGE_HI)
        + ", abs(yc - near));\n"
        + "  float dark = smoothstep(0.45, 0.7, (near * 0.8 + yc * 0.2) / max(ref, 0.05));\n"
        + "  vec2 p = vec2(uv.x * uAspect, uv.y);\n"
        + "  float keep = smoothstep(1.0, 1.4, ell(p, uEllipse[1], uRatio.y))\n"
        + "      * smoothstep(1.0, 1.4, ell(p, uEllipse[2], uRatio.z))\n"
        + "      * smoothstep(1.0, 1.3, ell(p, uEllipse[3], uRatio.w));\n"
        + "  float ks = faceSkin * keep * tone * dark * (1.0 - edge) * min(1.0, uT * "
        + f(LikeZzixFaceShape.SMOOTH_GAIN) + ");\n"
        + "  float y = mix(yc, ys, ks);\n"
        // 4. 피부톤
        + "  float kt = anySkin * tone * dark * uT * (1.0 - edge * 0.8);\n"
        + "  float cb = dot(c, vec3(-0.1687, -0.3313, 0.5));\n"
        + "  float cr = dot(c, vec3(0.5, -0.4187, -0.0813));\n"
        + "  float cbm = dot(m, vec3(-0.1687, -0.3313, 0.5));\n"
        + "  float crm = dot(m, vec3(0.5, -0.4187, -0.0813));\n"
        + "  cb = mix(cb, cbm, kt * " + f(LikeZzixFaceShape.EVEN) + ");\n"
        + "  cr = mix(cr, crm, kt * " + f(LikeZzixFaceShape.EVEN) + ");\n"
        + "  cr -= kt * " + f(LikeZzixFaceShape.RED_CUT) + " * max(cr - 0.04, 0.0);\n"
        + "  cb += kt * " + f(LikeZzixFaceShape.COOL) + ";\n"
        + "  y += kt * " + f(LikeZzixFaceShape.BRIGHT) + " * y * (1.0 - y) * 2.0;\n"
        + "  return vec3(y + 1.402 * cr, y - 0.344136 * cb - 0.714136 * cr, y + 1.772 * cb);\n"
        + "}\n"
        + "void main() {\n"
        + "  vec3 c = texture2D(uInput, vUv).rgb;\n"
        + "  if (uSkinOn > 0.5) c = beauty(c, vUv);\n"
        + "  if (uUseLut > 0.5) c = applyLut(clamp(c, 0.0, 1.0));\n"
        + "  gl_FragColor = vec4(clamp(c, 0.0, 1.0), 1.0);\n"
        + "}\n";
  }

  /** 화면 전체 사각형: (x, y) 와 (u, v). 출력 아래쪽 = v 0. */
  private static final float[] QUAD = {
    -1f, -1f, 0f, 0f,
    1f, -1f, 1f, 0f,
    -1f, 1f, 0f, 1f,
    1f, 1f, 1f, 1f,
  };

  static final FloatBuffer QUAD_BUFFER =
      ByteBuffer.allocateDirect(QUAD.length * 4).order(ByteOrder.nativeOrder()).asFloatBuffer().put(QUAD);

  private final boolean external;
  private final int program;
  private final int aPos;
  private final int aUv;
  private final int uTexMatrix;
  private final int uInput;
  private final int uLut;
  private final int uMean;
  private final int uVar;
  private final int uSkin;
  private final int uUseLut;
  private final int uSkinOn;
  private final int uAspect;
  private final int uEllipse;
  private final int uRatio;
  private final int uT;
  private final int uFaceWidth;
  private final int uTexel;
  private final int uCheek;
  private final int uSkinMat;
  private final int uSkinOffset;

  private int lutTexture = 0;
  @Nullable private LikeZzixEffect.Lut uploadedLut;

  // 뷰티 값 (setBeauty 가 정한다)
  private boolean beautyOn;
  private float aspect = 1f;
  private final float[] ellipses = new float[16];
  private final float[] ratios = new float[4];
  private float strength;
  private float faceWidth;
  private float texelX;
  private float texelY;
  private final float[] skinMatrix = new float[6];
  private final float[] cheeks = new float[4];
  private int meanTexture;
  private int varTexture;
  private int skinTexture;

  LikeZzixLutProgram(boolean external) {
    this.external = external;
    program = link(compile(GLES20.GL_VERTEX_SHADER, VERTEX), compile(GLES20.GL_FRAGMENT_SHADER, fragment(external)));
    aPos = GLES20.glGetAttribLocation(program, "aPos");
    aUv = GLES20.glGetAttribLocation(program, "aUv");
    uTexMatrix = GLES20.glGetUniformLocation(program, "uTexMatrix");
    uInput = GLES20.glGetUniformLocation(program, "uInput");
    uLut = GLES20.glGetUniformLocation(program, "uLut");
    uMean = GLES20.glGetUniformLocation(program, "uMean");
    uVar = GLES20.glGetUniformLocation(program, "uVar");
    uSkin = GLES20.glGetUniformLocation(program, "uSkin");
    uUseLut = GLES20.glGetUniformLocation(program, "uUseLut");
    uSkinOn = GLES20.glGetUniformLocation(program, "uSkinOn");
    uAspect = GLES20.glGetUniformLocation(program, "uAspect");
    uEllipse = GLES20.glGetUniformLocation(program, "uEllipse");
    uRatio = GLES20.glGetUniformLocation(program, "uRatio");
    uT = GLES20.glGetUniformLocation(program, "uT");
    uFaceWidth = GLES20.glGetUniformLocation(program, "uFaceWidth");
    uTexel = GLES20.glGetUniformLocation(program, "uTexel");
    uCheek = GLES20.glGetUniformLocation(program, "uCheek");
    uSkinMat = GLES20.glGetUniformLocation(program, "uSkinMat");
    uSkinOffset = GLES20.glGetUniformLocation(program, "uSkinOffset");
  }

  /** LUT 가 바뀌었으면 다시 올린다. null 이면 원본 색. */
  void setLut(@Nullable LikeZzixEffect.Lut lut) {
    if (lut == uploadedLut) return;
    uploadedLut = lut;
    if (lut == null) return;
    if (lutTexture == 0) lutTexture = createTexture(GLES20.GL_TEXTURE_2D);
    GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, lutTexture);
    GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, lut.bitmap, 0);
    checkGl("LUT 업로드");
  }

  /**
   * 뷰티 보정을 켜거나 끈다.
   *
   * @param face LikeZzixFaceShape.compute 결과 (입력 텍스처 픽셀). null 이면 끈다.
   * @param level 뷰티 세기 0~1
   * @param presence 얼굴이 나타나고 사라질 때의 비율 0~1
   * @param smoother 주변 평균·분산이 준비된 것 (ready). 아니면 끈다.
   * @param skinTexture 피부 영역 텍스처 (바로 선 이미지, R = 얼굴 피부, A = 몸 피부). 0 이면 끈다.
   * @param skinMatrix 입력 uv → 피부 영역 uv (LikeZzixFaceShape.skinMatrix 결과). null 이면 끈다.
   */
  void setBeauty(
      @Nullable float[] face,
      float level,
      float presence,
      @Nullable LikeZzixSkinSmoother smoother,
      int skinTexture,
      @Nullable float[] skinMatrix,
      int inputW,
      int inputH) {
    final float t = level * presence;
    beautyOn =
        face != null
            && t > 0f
            && inputW > 0
            && inputH > 0
            && smoother != null
            && smoother.ready()
            && skinTexture != 0
            && skinMatrix != null;
    if (!beautyOn) return;
    final float h = inputH;
    aspect = (float) inputW / inputH;
    for (int i = 0; i < 4; i++) {
      final int o = LikeZzixFaceShape.ELLIPSE_OFFSET + i * 4;
      ellipses[i * 4] = face[o] / h;
      ellipses[i * 4 + 1] = face[o + 1] / h;
      // 방향/반지름은 픽셀⁻¹ → 높이 단위⁻¹
      ellipses[i * 4 + 2] = face[o + 2] * h;
      ellipses[i * 4 + 3] = face[o + 3] * h;
      ratios[i] = face[LikeZzixFaceShape.RATIO_OFFSET + i];
    }
    strength = t;
    faceWidth = face[LikeZzixFaceShape.FACE_WIDTH];
    texelX = 1f / inputW;
    texelY = 1f / inputH;
    System.arraycopy(skinMatrix, 0, this.skinMatrix, 0, 6);
    for (int i = 0; i < 2; i++) {
      cheeks[i * 2] = face[LikeZzixFaceShape.CHEEK_OFFSET + i * 2] / inputW;
      cheeks[i * 2 + 1] = face[LikeZzixFaceShape.CHEEK_OFFSET + i * 2 + 1] / inputH;
    }
    meanTexture = smoother.meanTexture();
    varTexture = smoother.varTexture();
    this.skinTexture = skinTexture;
  }

  /** [inputTexture] 를 [texMatrix] (출력 uv → 입력 uv) 로 읽어 현재 viewport 전체에 그린다. */
  void draw(int inputTexture, float[] texMatrix) {
    draw(inputTexture, texMatrix, true);
  }

  /** [effects] 가 false 면 뷰티·색감 없이 그대로 그린다 (얼굴 인식용 작은 이미지). */
  void draw(int inputTexture, float[] texMatrix, boolean effects) {
    GLES20.glUseProgram(program);
    GLES20.glActiveTexture(GLES20.GL_TEXTURE0);
    GLES20.glBindTexture(external ? GLES11Ext.GL_TEXTURE_EXTERNAL_OES : GLES20.GL_TEXTURE_2D, inputTexture);
    GLES20.glUniform1i(uInput, 0);
    final boolean useLut = effects && uploadedLut != null && lutTexture != 0;
    final boolean useSkin = effects && beautyOn;
    GLES20.glUniform1f(uSkinOn, useSkin ? 1f : 0f);
    if (useSkin) {
      GLES20.glUniform1f(uAspect, aspect);
      GLES20.glUniform4fv(uEllipse, 4, ellipses, 0);
      GLES20.glUniform4f(uRatio, ratios[0], ratios[1], ratios[2], ratios[3]);
      GLES20.glUniform1f(uT, strength);
      GLES20.glUniform1f(uFaceWidth, faceWidth);
      GLES20.glUniform2f(uTexel, texelX, texelY);
      GLES20.glUniform4f(uCheek, cheeks[0], cheeks[1], cheeks[2], cheeks[3]);
      GLES20.glUniformMatrix2fv(uSkinMat, 1, false, skinMatrix, 0);
      GLES20.glUniform2f(uSkinOffset, skinMatrix[4], skinMatrix[5]);
    }
    GLES20.glActiveTexture(GLES20.GL_TEXTURE1);
    GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, useLut ? lutTexture : 0);
    GLES20.glUniform1i(uLut, 1);
    GLES20.glUniform1f(uUseLut, useLut ? 1f : 0f);
    GLES20.glActiveTexture(GLES20.GL_TEXTURE2);
    GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, useSkin ? meanTexture : 0);
    GLES20.glUniform1i(uMean, 2);
    GLES20.glActiveTexture(GLES20.GL_TEXTURE3);
    GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, useSkin ? varTexture : 0);
    GLES20.glUniform1i(uVar, 3);
    GLES20.glActiveTexture(GLES20.GL_TEXTURE4);
    GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, useSkin ? skinTexture : 0);
    GLES20.glUniform1i(uSkin, 4);
    GLES20.glUniformMatrix4fv(uTexMatrix, 1, false, texMatrix, 0);
    drawQuad(aPos, aUv);
    GLES20.glActiveTexture(GLES20.GL_TEXTURE0);
  }

  void release() {
    if (lutTexture != 0) GLES20.glDeleteTextures(1, new int[] {lutTexture}, 0);
    lutTexture = 0;
    GLES20.glDeleteProgram(program);
  }

  /**
   * 피부 영역([mask]: 바로 선 [w]×[h], 픽셀마다 얼굴 피부·몸 피부 두 바이트)을 [texture] 에 올린다. [texture] 가 0 이면
   * 새로 만든다. 만든(또는 그대로인) 텍스처 번호를 돌려준다.
   */
  static int uploadSkin(int texture, ByteBuffer mask, int w, int h) {
    final int tex = texture != 0 ? texture : createTexture(GLES20.GL_TEXTURE_2D);
    GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, tex);
    GLES20.glPixelStorei(GLES20.GL_UNPACK_ALIGNMENT, 2);
    mask.position(0);
    GLES20.glTexImage2D(
        GLES20.GL_TEXTURE_2D, 0, GLES20.GL_LUMINANCE_ALPHA, w, h, 0,
        GLES20.GL_LUMINANCE_ALPHA, GLES20.GL_UNSIGNED_BYTE, mask);
    GLES20.glPixelStorei(GLES20.GL_UNPACK_ALIGNMENT, 4);
    checkGl("피부 영역 업로드");
    return tex;
  }

  /** 화면 전체 사각형을 그린다 (프로그램·텍스처는 호출 쪽이 준비). */
  static void drawQuad(int aPos, int aUv) {
    QUAD_BUFFER.position(0);
    GLES20.glVertexAttribPointer(aPos, 2, GLES20.GL_FLOAT, false, 16, QUAD_BUFFER);
    GLES20.glEnableVertexAttribArray(aPos);
    QUAD_BUFFER.position(2);
    GLES20.glVertexAttribPointer(aUv, 2, GLES20.GL_FLOAT, false, 16, QUAD_BUFFER);
    GLES20.glEnableVertexAttribArray(aUv);
    GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4);
    GLES20.glDisableVertexAttribArray(aPos);
    GLES20.glDisableVertexAttribArray(aUv);
  }

  static int createTexture(int target) {
    final int[] tex = new int[1];
    GLES20.glGenTextures(1, tex, 0);
    GLES20.glBindTexture(target, tex[0]);
    GLES20.glTexParameteri(target, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR);
    GLES20.glTexParameteri(target, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR);
    GLES20.glTexParameteri(target, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE);
    GLES20.glTexParameteri(target, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE);
    return tex[0];
  }

  static void checkGl(String what) {
    final int error = GLES20.glGetError();
    if (error != GLES20.GL_NO_ERROR) {
      throw new IllegalStateException(what + " GL 오류 0x" + Integer.toHexString(error));
    }
  }

  static int compile(int type, String source) {
    final int shader = GLES20.glCreateShader(type);
    GLES20.glShaderSource(shader, source);
    GLES20.glCompileShader(shader);
    final int[] ok = new int[1];
    GLES20.glGetShaderiv(shader, GLES20.GL_COMPILE_STATUS, ok, 0);
    if (ok[0] == 0) {
      final String log = GLES20.glGetShaderInfoLog(shader);
      GLES20.glDeleteShader(shader);
      throw new IllegalStateException("셰이더 컴파일 실패: " + log);
    }
    return shader;
  }

  static int link(int vertex, int fragment) {
    final int program = GLES20.glCreateProgram();
    GLES20.glAttachShader(program, vertex);
    GLES20.glAttachShader(program, fragment);
    GLES20.glLinkProgram(program);
    GLES20.glDeleteShader(vertex);
    GLES20.glDeleteShader(fragment);
    final int[] ok = new int[1];
    GLES20.glGetProgramiv(program, GLES20.GL_LINK_STATUS, ok, 0);
    if (ok[0] == 0) {
      final String log = GLES20.glGetProgramInfoLog(program);
      GLES20.glDeleteProgram(program);
      throw new IllegalStateException("셰이더 연결 실패: " + log);
    }
    return program;
  }
}
