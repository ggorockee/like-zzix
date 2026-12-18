// [LikeZZIX] 색감 필터(LUT) 셰이더. 미리보기와 저장 사진이 같은 코드로 그려 결과가 같다.
// 원본 플러그인에는 없는 파일.

package io.flutter.plugins.camerax;

import android.opengl.GLES11Ext;
import android.opengl.GLES20;
import android.opengl.GLUtils;
import androidx.annotation.Nullable;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.FloatBuffer;

/**
 * 입력 텍스처를 화면 전체 사각형에 그리면서 LUT 를 적용한다.
 *
 * <p>LUT 는 512×512 PNG: 64단계, 8×8 칸. 칸 번호 = 파랑, 칸 안의 가로 = 빨강, 세로(위에서 아래) = 초록.
 *
 * <p>다음 단계(피부 보정·턱선)는 이 셰이더 앞에 단계를 더하는 구조로 붙인다. 좌표는 입력 텍스처의 정규화 좌표(0~1)라서
 * 얼굴 인식 점(0~1)을 그대로 쓸 수 있다.
 */
final class LikeZzixLutProgram {
  private static final String VERTEX =
      "attribute vec4 aPos;\n"
          + "attribute vec4 aUv;\n"
          + "uniform mat4 uTexMatrix;\n"
          + "varying vec2 vUv;\n"
          + "void main() {\n"
          + "  gl_Position = aPos;\n"
          + "  vUv = (uTexMatrix * aUv).xy;\n"
          + "}\n";

  private static String fragment(boolean external) {
    return (external ? "#extension GL_OES_EGL_image_external : require\n" : "")
        + "#ifdef GL_FRAGMENT_PRECISION_HIGH\n"
        + "precision highp float;\n"
        + "#else\n"
        + "precision mediump float;\n"
        + "#endif\n"
        + "varying vec2 vUv;\n"
        + (external ? "uniform samplerExternalOES uInput;\n" : "uniform sampler2D uInput;\n")
        + "uniform sampler2D uLut;\n"
        + "uniform float uUseLut;\n"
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
        + "void main() {\n"
        + "  vec3 c = texture2D(uInput, vUv).rgb;\n"
        + "  if (uUseLut > 0.5) c = applyLut(clamp(c, 0.0, 1.0));\n"
        + "  gl_FragColor = vec4(c, 1.0);\n"
        + "}\n";
  }

  /** 화면 전체 사각형: (x, y) 와 (u, v). 출력 아래쪽 = v 0. */
  private static final float[] QUAD = {
    -1f, -1f, 0f, 0f,
    1f, -1f, 1f, 0f,
    -1f, 1f, 0f, 1f,
    1f, 1f, 1f, 1f,
  };

  private final boolean external;
  private final int program;
  private final int aPos;
  private final int aUv;
  private final int uTexMatrix;
  private final int uInput;
  private final int uLut;
  private final int uUseLut;
  private final FloatBuffer quad;

  private int lutTexture = 0;
  @Nullable private LikeZzixEffect.Lut uploadedLut;

  LikeZzixLutProgram(boolean external) {
    this.external = external;
    program = link(compile(GLES20.GL_VERTEX_SHADER, VERTEX), compile(GLES20.GL_FRAGMENT_SHADER, fragment(external)));
    aPos = GLES20.glGetAttribLocation(program, "aPos");
    aUv = GLES20.glGetAttribLocation(program, "aUv");
    uTexMatrix = GLES20.glGetUniformLocation(program, "uTexMatrix");
    uInput = GLES20.glGetUniformLocation(program, "uInput");
    uLut = GLES20.glGetUniformLocation(program, "uLut");
    uUseLut = GLES20.glGetUniformLocation(program, "uUseLut");
    quad = ByteBuffer.allocateDirect(QUAD.length * 4).order(ByteOrder.nativeOrder()).asFloatBuffer();
    quad.put(QUAD).position(0);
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

  /** [inputTexture] 를 [texMatrix] (출력 uv → 입력 uv) 로 읽어 현재 viewport 전체에 그린다. */
  void draw(int inputTexture, float[] texMatrix) {
    GLES20.glUseProgram(program);
    GLES20.glActiveTexture(GLES20.GL_TEXTURE0);
    GLES20.glBindTexture(external ? GLES11Ext.GL_TEXTURE_EXTERNAL_OES : GLES20.GL_TEXTURE_2D, inputTexture);
    GLES20.glUniform1i(uInput, 0);
    final boolean useLut = uploadedLut != null && lutTexture != 0;
    GLES20.glActiveTexture(GLES20.GL_TEXTURE1);
    GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, useLut ? lutTexture : 0);
    GLES20.glUniform1i(uLut, 1);
    GLES20.glUniform1f(uUseLut, useLut ? 1f : 0f);
    GLES20.glUniformMatrix4fv(uTexMatrix, 1, false, texMatrix, 0);

    quad.position(0);
    GLES20.glVertexAttribPointer(aPos, 2, GLES20.GL_FLOAT, false, 16, quad);
    GLES20.glEnableVertexAttribArray(aPos);
    quad.position(2);
    GLES20.glVertexAttribPointer(aUv, 2, GLES20.GL_FLOAT, false, 16, quad);
    GLES20.glEnableVertexAttribArray(aUv);
    GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4);
    GLES20.glDisableVertexAttribArray(aPos);
    GLES20.glDisableVertexAttribArray(aUv);
    GLES20.glActiveTexture(GLES20.GL_TEXTURE0);
  }

  void release() {
    if (lutTexture != 0) GLES20.glDeleteTextures(1, new int[] {lutTexture}, 0);
    lutTexture = 0;
    GLES20.glDeleteProgram(program);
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

  private static int compile(int type, String source) {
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

  private static int link(int vertex, int fragment) {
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
