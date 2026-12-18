// [LikeZZIX] 카메라 미리보기를 GL 로 한 번 거쳐 Flutter 화면에 넘긴다. 원본 플러그인에는 없는 파일.

package io.flutter.plugins.camerax;

import android.graphics.SurfaceTexture;
import android.opengl.EGL14;
import android.opengl.EGLSurface;
import android.opengl.GLES11Ext;
import android.opengl.GLES20;
import android.os.Handler;
import android.os.HandlerThread;
import android.util.Log;
import android.view.Surface;
import androidx.annotation.NonNull;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;

/**
 * 카메라 → (입력 SurfaceTexture, OES) → LUT 셰이더 → Flutter SurfaceProducer 의 Surface.
 *
 * <p>출력은 카메라 버퍼의 원래 픽셀 배치(센서 방향, 전면 거울 반전 없음)를 그대로 유지한다. 그래서 Flutter 쪽은
 * {@code surfaceProducerHandlesCropAndRotation=false} 로 보고 기존 Dart 회전 위젯이 돌린다. 화면 배치·구도 가이드
 * 좌표는 효과 없을 때와 같다.
 *
 * <p>미리보기 하나(SurfaceRequest 하나)마다 전용 스레드와 EGL 컨텍스트를 만든다.
 */
final class LikeZzixPreviewRenderer {
  private static final String TAG = "LikeZzixPreview";

  /** 출력 uv(아래가 0) → 입력 텍스처 uv(메모리 첫 줄이 0): 세로만 뒤집는다. */
  private static final float[] FLIP_Y = {
    1f, 0f, 0f, 0f,
    0f, -1f, 0f, 0f,
    0f, 0f, 1f, 0f,
    0f, 1f, 0f, 1f,
  };

  private final int width;
  private final int height;
  private final HandlerThread thread;
  private final Handler handler;

  // 아래는 모두 GL 스레드에서만 쓴다
  private LikeZzixEglCore egl;
  private EGLSurface idleSurface = EGL14.EGL_NO_SURFACE;
  private EGLSurface outputEgl = EGL14.EGL_NO_SURFACE;
  private Surface output;
  private LikeZzixLutProgram program;
  private int inputTexture;
  private SurfaceTexture inputTextureSurface;
  private Surface input;
  private boolean released;
  private boolean reportedDrawError;

  private LikeZzixPreviewRenderer(int width, int height) {
    this.width = width;
    this.height = height;
    thread = new HandlerThread("LikeZzixPreviewGL");
    thread.start();
    handler = new Handler(thread.getLooper());
  }

  /** 렌더러를 만들고 GL 준비가 끝날 때까지 기다린다. 실패하면 예외(호출 쪽이 효과 없이 연결). */
  @NonNull
  static LikeZzixPreviewRenderer create(int width, int height, @NonNull Surface output) {
    final LikeZzixPreviewRenderer r = new LikeZzixPreviewRenderer(width, height);
    final AtomicReference<RuntimeException> error = new AtomicReference<>();
    if (!r.runBlocking(() -> {
      try {
        r.setUp(output);
      } catch (RuntimeException e) {
        error.set(e);
        r.tearDown();
      }
    })) {
      r.thread.quitSafely();
      throw new IllegalStateException("GL 준비 시간 초과");
    }
    if (error.get() != null) {
      r.thread.quitSafely();
      throw error.get();
    }
    return r;
  }

  /** 카메라가 프레임을 쓸 Surface. */
  @NonNull
  Surface inputSurface() {
    return input;
  }

  /** Flutter 가 출력 Surface 를 치울 때: 그리기를 멈추고 놓는다 (카메라 프레임은 계속 비운다). */
  void detachOutput() {
    runBlocking(this::releaseOutput);
  }

  /** 카메라가 입력 Surface 를 다 쓴 뒤 호출. 모든 자원을 놓고 스레드를 끝낸다. */
  void release() {
    handler.post(() -> {
      tearDown();
      thread.quitSafely();
    });
  }

  private void setUp(Surface out) {
    egl = new LikeZzixEglCore();
    idleSurface = egl.createPbufferSurface(1, 1);
    output = out;
    outputEgl = egl.createWindowSurface(out);
    egl.makeCurrent(outputEgl);
    egl.setSwapIntervalZero();
    program = new LikeZzixLutProgram(true);
    inputTexture = LikeZzixLutProgram.createTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES);
    inputTextureSurface = new SurfaceTexture(inputTexture);
    inputTextureSurface.setDefaultBufferSize(width, height);
    inputTextureSurface.setOnFrameAvailableListener(st -> drawFrame(), handler);
    input = new Surface(inputTextureSurface);
    LikeZzixLutProgram.checkGl("미리보기 준비");
  }

  private void drawFrame() {
    if (released || egl == null) return;
    try {
      final boolean hasOutput = outputEgl != EGL14.EGL_NO_SURFACE;
      egl.makeCurrent(hasOutput ? outputEgl : idleSurface);
      // 출력이 없어도 프레임은 비워야 카메라가 멈추지 않는다
      inputTextureSurface.updateTexImage();
      if (!hasOutput) return;
      program.setLut(LikeZzixEffect.currentLut());
      GLES20.glViewport(0, 0, width, height);
      program.draw(inputTexture, FLIP_Y);
      if (!egl.swapBuffers(outputEgl)) {
        // 출력 Surface 가 사라졌다: Flutter 가 다시 요청할 때까지 그리지 않는다
        Log.w(TAG, "swap 실패 0x" + Integer.toHexString(EGL14.eglGetError()));
        releaseOutput();
      }
    } catch (RuntimeException e) {
      Log.e(TAG, "미리보기 그리기 실패", e);
      if (!reportedDrawError) {
        reportedDrawError = true;
        LikeZzixEffect.reportFailure("preview_draw", e);
      }
    }
  }

  private void releaseOutput() {
    if (egl != null && outputEgl != EGL14.EGL_NO_SURFACE) {
      egl.makeCurrent(idleSurface);
      egl.releaseSurface(outputEgl);
    }
    outputEgl = EGL14.EGL_NO_SURFACE;
    if (output != null) output.release();
    output = null;
  }

  private void tearDown() {
    if (released) return;
    released = true;
    try {
      if (egl != null) {
        releaseOutput();
        egl.makeCurrent(idleSurface);
        if (program != null) program.release();
        if (inputTexture != 0) GLES20.glDeleteTextures(1, new int[] {inputTexture}, 0);
      }
    } catch (RuntimeException e) {
      Log.w(TAG, "정리 중 오류", e);
    }
    if (inputTextureSurface != null) {
      inputTextureSurface.setOnFrameAvailableListener(null);
      inputTextureSurface.release();
    }
    if (input != null) input.release();
    if (egl != null) {
      egl.releaseSurface(idleSurface);
      egl.release();
    }
    egl = null;
  }

  /**
   * GL 스레드에서 실행하고 끝날 때까지 기다린다. 화면 쪽 스레드가 서로를 기다리며 멈추지 않도록 1초까지만 기다린다.
   */
  private boolean runBlocking(Runnable task) {
    if (Thread.currentThread() == thread) {
      task.run();
      return true;
    }
    final CountDownLatch done = new CountDownLatch(1);
    handler.post(() -> {
      try {
        task.run();
      } finally {
        done.countDown();
      }
    });
    try {
      return done.await(1, TimeUnit.SECONDS);
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      return false;
    }
  }
}
