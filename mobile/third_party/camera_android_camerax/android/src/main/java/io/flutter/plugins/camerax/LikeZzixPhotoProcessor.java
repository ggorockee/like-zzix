// [LikeZZIX] 찍은 사진에 미리보기와 같은 색감 필터를 적용한다. 원본 플러그인에는 없는 파일.

package io.flutter.plugins.camerax;

import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.media.ExifInterface;
import android.opengl.EGL14;
import android.opengl.EGLSurface;
import android.opengl.GLES20;
import android.opengl.GLUtils;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.VisibleForTesting;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;

/**
 * JPEG 하나를 읽어 (EXIF 회전 반영 → 뷰파인더 비율로 가운데 자르기 → LUT) 를 GL 한 번에 처리해 새 JPEG 로 쓴다.
 *
 * <p>자르는 영역 계산은 Dart {@code PhotoCropper.region} 과 같다.
 */
final class LikeZzixPhotoProcessor {
  private LikeZzixPhotoProcessor() {}

  /** 새 파일 경로를 반환한다. 실패하면 예외 (호출 쪽이 필터 없이 저장). */
  @NonNull
  static String apply(@NonNull String path, double ratio, @Nullable LikeZzixEffect.Lut lut)
      throws IOException {
    final int orientation =
        new ExifInterface(path)
            .getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL);
    final BitmapFactory.Options options = new BitmapFactory.Options();
    options.inPreferredConfig = Bitmap.Config.ARGB_8888;
    Bitmap source = BitmapFactory.decodeFile(path, options);
    if (source == null) throw new IOException("사진을 읽지 못함: " + path);

    final LikeZzixEglCore egl = new LikeZzixEglCore();
    EGLSurface pbuffer = EGL14.EGL_NO_SURFACE;
    LikeZzixLutProgram program = null;
    final int[] textures = new int[2];
    final int[] framebuffer = new int[1];
    try {
      pbuffer = egl.createPbufferSurface(1, 1);
      egl.makeCurrent(pbuffer);

      // 저사양 기기의 최대 텍스처 크기를 넘으면 줄인다
      final int[] maxSize = new int[1];
      GLES20.glGetIntegerv(GLES20.GL_MAX_TEXTURE_SIZE, maxSize, 0);
      final int limit = maxSize[0] > 0 ? maxSize[0] : 4096;
      if (source.getWidth() > limit || source.getHeight() > limit) {
        final float scale = (float) limit / Math.max(source.getWidth(), source.getHeight());
        final Bitmap scaled =
            Bitmap.createScaledBitmap(
                source,
                Math.max(1, Math.round(source.getWidth() * scale)),
                Math.max(1, Math.round(source.getHeight() * scale)),
                true);
        source.recycle();
        source = scaled;
      }

      final boolean turned = orientation >= ExifInterface.ORIENTATION_TRANSPOSE;
      final int uprightW = turned ? source.getHeight() : source.getWidth();
      final int uprightH = turned ? source.getWidth() : source.getHeight();
      final int[] crop = region(uprightW, uprightH, ratio);
      final int outW = crop[2];
      final int outH = crop[3];
      final float[] matrix = texMatrix(orientation, crop, uprightW, uprightH);

      textures[0] = LikeZzixLutProgram.createTexture(GLES20.GL_TEXTURE_2D);
      GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, source, 0);
      source.recycle();
      source = null;
      LikeZzixLutProgram.checkGl("사진 업로드");

      textures[1] = LikeZzixLutProgram.createTexture(GLES20.GL_TEXTURE_2D);
      GLES20.glTexImage2D(
          GLES20.GL_TEXTURE_2D, 0, GLES20.GL_RGBA, outW, outH, 0,
          GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, null);
      GLES20.glGenFramebuffers(1, framebuffer, 0);
      GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, framebuffer[0]);
      GLES20.glFramebufferTexture2D(
          GLES20.GL_FRAMEBUFFER, GLES20.GL_COLOR_ATTACHMENT0, GLES20.GL_TEXTURE_2D, textures[1], 0);
      if (GLES20.glCheckFramebufferStatus(GLES20.GL_FRAMEBUFFER)
          != GLES20.GL_FRAMEBUFFER_COMPLETE) {
        throw new IllegalStateException("프레임버퍼 준비 실패");
      }

      program = new LikeZzixLutProgram(false);
      program.setLut(lut);
      GLES20.glViewport(0, 0, outW, outH);
      program.draw(textures[0], matrix);

      // 프레임버퍼 y=0 줄이 사진 맨 위가 되도록 그렸으므로 그대로 읽으면 된다
      final ByteBuffer pixels =
          ByteBuffer.allocateDirect(outW * outH * 4).order(ByteOrder.nativeOrder());
      GLES20.glReadPixels(0, 0, outW, outH, GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, pixels);
      LikeZzixLutProgram.checkGl("사진 읽기");

      final Bitmap result = Bitmap.createBitmap(outW, outH, Bitmap.Config.ARGB_8888);
      pixels.position(0);
      result.copyPixelsFromBuffer(pixels);
      final String out = path.replaceFirst("(\\.\\w+)?$", "_fx.jpg");
      try (FileOutputStream stream = new FileOutputStream(out)) {
        if (!result.compress(Bitmap.CompressFormat.JPEG, 95, stream)) {
          throw new IOException("JPEG 저장 실패");
        }
      } finally {
        result.recycle();
      }
      return out;
    } finally {
      if (source != null) source.recycle();
      try {
        if (framebuffer[0] != 0) GLES20.glDeleteFramebuffers(1, framebuffer, 0);
        if (textures[0] != 0 || textures[1] != 0) GLES20.glDeleteTextures(2, textures, 0);
        if (program != null) program.release();
      } catch (RuntimeException ignored) {
        // 컨텍스트가 없으면 정리할 것도 없다
      }
      egl.releaseSurface(pbuffer);
      egl.release();
    }
  }

  /** 가운데에서 [ratio](가로/세로) 비율로 자를 영역 {x, y, w, h}. Dart PhotoCropper.region 과 같은 계산. */
  @VisibleForTesting
  static int[] region(int width, int height, double ratio) {
    final double current = (double) width / height;
    if (Math.abs(current - ratio) < 0.01) return new int[] {0, 0, width, height};
    final int w = current > ratio ? (int) Math.round(height * ratio) : width;
    final int h = current > ratio ? height : (int) Math.round(width / ratio);
    return new int[] {(width - w) / 2, (height - h) / 2, w, h};
  }

  /**
   * 출력 uv(맨 위 0) → 원본 비트맵 uv 행렬(열 우선 4×4). 바로 세운 사진에서 자른 뒤, EXIF 회전을 거꾸로 되돌려 원본
   * 픽셀 위치를 찾는다.
   */
  @VisibleForTesting
  static float[] texMatrix(int orientation, int[] crop, int uprightW, int uprightH) {
    // 바로 세운 좌표 (a, b) → 원본 좌표: s = A·a + B·b + C, t = D·a + E·b + F
    final float[] k;
    switch (orientation) {
      case ExifInterface.ORIENTATION_FLIP_HORIZONTAL: k = new float[] {-1, 0, 1, 0, 1, 0}; break;
      case ExifInterface.ORIENTATION_ROTATE_180: k = new float[] {-1, 0, 1, 0, -1, 1}; break;
      case ExifInterface.ORIENTATION_FLIP_VERTICAL: k = new float[] {1, 0, 0, 0, -1, 1}; break;
      case ExifInterface.ORIENTATION_TRANSPOSE: k = new float[] {0, 1, 0, 1, 0, 0}; break;
      case ExifInterface.ORIENTATION_ROTATE_90: k = new float[] {0, 1, 0, -1, 0, 1}; break;
      case ExifInterface.ORIENTATION_TRANSVERSE: k = new float[] {0, -1, 1, -1, 0, 1}; break;
      case ExifInterface.ORIENTATION_ROTATE_270: k = new float[] {0, -1, 1, 1, 0, 0}; break;
      default: k = new float[] {1, 0, 0, 0, 1, 0}; break;
    }
    final float cx = (float) crop[0] / uprightW;
    final float cy = (float) crop[1] / uprightH;
    final float cw = (float) crop[2] / uprightW;
    final float ch = (float) crop[3] / uprightH;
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
