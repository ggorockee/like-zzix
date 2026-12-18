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
import androidx.annotation.Nullable;
import java.nio.ByteBuffer;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;

/**
 * 카메라 → (입력 SurfaceTexture, OES) → 뷰티 + LUT 셰이더 → Flutter SurfaceProducer 의 Surface.
 *
 * <p>출력은 카메라 버퍼의 원래 픽셀 배치(센서 방향, 전면 거울 반전 없음)를 그대로 유지한다. 그래서 Flutter 쪽은
 * {@code surfaceProducerHandlesCropAndRotation=false} 로 보고 기존 Dart 회전 위젯이 돌린다. 화면 배치·구도 가이드
 * 좌표는 효과 없을 때와 같다.
 *
 * <p>뷰티가 켜져 있으면 프레임마다(얼굴 인식이 쉬고 있을 때만) 작은 바로 선 이미지를 따로 그려
 * LikeZzixFaceTracker 에 넘기고, 돌아온 얼굴 값을 부드럽게 따라가며 셰이더에 건다. 피부 영역은 몇 프레임에 한 번
 * 오므로 그 프레임의 얼굴 자세를 같이 받아 두고, 지금 얼굴 자세에 맞춰 옮겨 읽는다 (LikeZzixFaceShape.skinMatrix). 인식은 몇 프레임 늦게 오므로
 * 값을 바로 바꾸지 않고 절반씩 다가가게 해 떨림을 줄인다. 얼굴이 사라지면 보정이 서서히 빠진다. 얼굴이 있는 동안은
 * 프레임마다 LikeZzixSkinSmoother 로 피부 보정 재료(작은 평균·분산 텍스처)를 만든다.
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

  /** 얼굴 인식용 이미지의 긴 변. */
  private static final int FACE_DETECT_SIZE = 480;

  /** 새 얼굴 점으로 다가가는 비율 (프레임마다). */
  private static final float SMOOTH = 0.75f;

  /** 얼굴이 나타나고 사라질 때 보정이 들어오고 빠지는 속도 (프레임마다). */
  private static final float FADE = 0.15f;

  private final int width;
  private final int height;

  /** 버퍼를 시계 방향으로 몇 도 돌려야 바로 서는지. 모르면 -1 (뷰티 보정 안 함). */
  private volatile int rotation = -1;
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

  // 뷰티 (GL 스레드)
  @Nullable private LikeZzixFaceTracker tracker;
  @Nullable private LikeZzixSkinSmoother smoother;
  private int detRotation = -1;
  private int detW;
  private int detH;
  private int detTexture;
  private int detFramebuffer;
  private float[] detMatrix;
  private float[] coefficients;
  private long lastSeq;
  private final float[] target = new float[LikeZzixFaceShape.SIZE];
  private final float[] shown = new float[LikeZzixFaceShape.SIZE];
  private int skinTexture;
  private long lastSkinSeq;
  private final float[] skinPose = new float[LikeZzixFaceShape.SIZE];
  private boolean hasSkin;
  private final float[] skinMatrix = new float[6];
  private boolean hasTarget;
  private boolean hasShown;
  private float presence;
  private long timingSum;
  private long skinTimingSum;
  private int skinTimingCount;
  private long fpsStart;
  private int fpsFrames;
  private int timingCount;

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

  /** CameraX TransformationInfo 의 회전 (버퍼 → 바로 선 화면, 시계 방향). */
  void setRotation(int degrees) {
    rotation = ((degrees % 360) + 360) % 360;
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
      updateFace();
      GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, 0);
      GLES20.glViewport(0, 0, width, height);
      program.draw(inputTexture, FLIP_Y);
      countFrame();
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

  /** 얼굴 인식을 돌리고 셰이더의 뷰티 값을 정한다. */
  private void updateFace() {
    final float level = LikeZzixEffect.beauty();
    final int rot = rotation;
    if (level > 0f && rot >= 0) {
      detect(rot);
      final LikeZzixFaceTracker.Result result = tracker == null ? null : tracker.latest();
      if (result != null && result.seq != lastSeq) {
        lastSeq = result.seq;
        hasTarget =
            result.landmarks != null
                && LikeZzixFaceShape.compute(result.landmarks, coefficients, width, height, target);
        logTiming(result.elapsedMs);
      }
      final LikeZzixFaceTracker.SkinResult skin = tracker == null ? null : tracker.latestSkin();
      if (skin != null && skin.seq != lastSkinSeq) {
        lastSkinSeq = skin.seq;
        if (LikeZzixFaceShape.compute(skin.landmarks, coefficients, width, height, skinPose)) {
          skinTexture = LikeZzixLutProgram.uploadSkin(skinTexture, skin.mask, skin.width, skin.height);
          hasSkin = true;
        }
        logSkinTiming(skin.elapsedMs);
      }
    } else {
      hasTarget = false;
    }

    if (hasTarget) {
      if (!hasShown) {
        System.arraycopy(target, 0, shown, 0, target.length);
        hasShown = true;
      } else {
        for (int i = 0; i < shown.length; i++) shown[i] += (target[i] - shown[i]) * SMOOTH;
      }
    }
    presence = hasTarget ? Math.min(1f, presence + FADE) : Math.max(0f, presence - FADE);
    if (presence <= 0f) hasShown = false;

    final boolean on =
        hasShown
            && hasSkin
            && level > 0f
            && LikeZzixFaceShape.skinMatrix(shown, skinPose, coefficients, width, height, skinMatrix);
    if (on) {
      if (smoother == null) smoother = new LikeZzixSkinSmoother(true);
      smoother.run(inputTexture, width, height, shown[LikeZzixFaceShape.FACE_WIDTH]);
    }
    program.setBeauty(
        on ? shown : null, level, presence, smoother, skinTexture, skinMatrix, width, height);
  }

  /** 얼굴 인식이 쉬고 있으면 작은 바로 선 이미지를 그려 넘긴다. */
  private void detect(int rot) {
    if (tracker == null) tracker = new LikeZzixFaceTracker();
    if (rot != detRotation) setUpDetection(rot);
    final ByteBuffer pixels = tracker.acquire(detW, detH);
    final ByteBuffer skinPixels = tracker.acquireSkin(detW, detH);
    if (pixels == null && skinPixels == null) return;
    GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, detFramebuffer);
    GLES20.glViewport(0, 0, detW, detH);
    program.draw(inputTexture, detMatrix, false);
    final ByteBuffer first = pixels != null ? pixels : skinPixels;
    GLES20.glReadPixels(0, 0, detW, detH, GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, first);
    GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, 0);
    LikeZzixLutProgram.checkGl("얼굴 인식용 프레임 읽기");
    if (pixels != null && skinPixels != null) {
      pixels.position(0);
      skinPixels.position(0);
      skinPixels.put(pixels);
      pixels.position(0);
      skinPixels.position(0);
    }
    final long ts = inputTextureSurface.getTimestamp() / 1_000_000L;
    if (pixels != null) tracker.submit(ts);
    if (skinPixels != null) tracker.submitSkin(ts);
  }

  private void setUpDetection(int rot) {
    releaseDetection();
    final boolean turned = rot % 180 != 0;
    final int uprightW = turned ? height : width;
    final int uprightH = turned ? width : height;
    final float scale = Math.min(1f, (float) FACE_DETECT_SIZE / Math.max(uprightW, uprightH));
    detW = Math.max(1, Math.round(uprightW * scale));
    detH = Math.max(1, Math.round(uprightH * scale));
    coefficients = LikeZzixFaceShape.rotationCoefficients(rot);
    detMatrix = LikeZzixFaceShape.texMatrix(coefficients, 0f, 0f, 1f, 1f);
    detTexture = LikeZzixLutProgram.createTexture(GLES20.GL_TEXTURE_2D);
    GLES20.glTexImage2D(
        GLES20.GL_TEXTURE_2D, 0, GLES20.GL_RGBA, detW, detH, 0,
        GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, null);
    final int[] fb = new int[1];
    GLES20.glGenFramebuffers(1, fb, 0);
    detFramebuffer = fb[0];
    GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, detFramebuffer);
    GLES20.glFramebufferTexture2D(
        GLES20.GL_FRAMEBUFFER, GLES20.GL_COLOR_ATTACHMENT0, GLES20.GL_TEXTURE_2D, detTexture, 0);
    final int status = GLES20.glCheckFramebufferStatus(GLES20.GL_FRAMEBUFFER);
    GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, 0);
    if (status != GLES20.GL_FRAMEBUFFER_COMPLETE) {
      throw new IllegalStateException("얼굴 인식용 프레임버퍼 준비 실패 0x" + Integer.toHexString(status));
    }
    detRotation = rot;
    Log.i(TAG, "얼굴 인식 이미지 " + detW + "x" + detH + " 회전 " + rot);
  }

  private void releaseDetection() {
    if (smoother != null) smoother.release();
    smoother = null;
    if (detFramebuffer != 0) GLES20.glDeleteFramebuffers(1, new int[] {detFramebuffer}, 0);
    if (detTexture != 0) GLES20.glDeleteTextures(1, new int[] {detTexture}, 0);
    if (skinTexture != 0) GLES20.glDeleteTextures(1, new int[] {skinTexture}, 0);
    detFramebuffer = 0;
    detTexture = 0;
    skinTexture = 0;
    hasSkin = false;
    hasTarget = false;
    hasShown = false;
    presence = 0f;
    detRotation = -1;
  }

  /** 얼굴 점 시간 (100번마다 평균을 남긴다). */
  private void logTiming(long elapsedMs) {
    timingSum += elapsedMs;
    if (++timingCount >= 100) {
      Log.i(TAG, "얼굴 점 평균 " + (timingSum / timingCount) + "ms");
      timingSum = 0;
      timingCount = 0;
    }
  }

  /** 피부 영역 시간 (20번마다 평균). */
  private void logSkinTiming(long elapsedMs) {
    skinTimingSum += elapsedMs;
    if (++skinTimingCount >= 20) {
      Log.i(TAG, "피부 영역 평균 " + (skinTimingSum / skinTimingCount) + "ms");
      skinTimingSum = 0;
      skinTimingCount = 0;
    }
  }

  /** 미리보기 초당 프레임 (5초마다 남긴다). */
  private void countFrame() {
    final long now = android.os.SystemClock.elapsedRealtime();
    if (fpsStart == 0) fpsStart = now;
    fpsFrames++;
    if (now - fpsStart >= 5000) {
      Log.i(
          TAG,
          String.format(
              java.util.Locale.US,
              "미리보기 %.1f fps (뷰티 %s)",
              fpsFrames * 1000f / (now - fpsStart),
              LikeZzixEffect.beauty() > 0f ? "켬" : "끔"));
      fpsStart = now;
      fpsFrames = 0;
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
        releaseDetection();
        if (program != null) program.release();
        if (inputTexture != 0) GLES20.glDeleteTextures(1, new int[] {inputTexture}, 0);
      }
    } catch (RuntimeException e) {
      Log.w(TAG, "정리 중 오류", e);
    }
    if (tracker != null) tracker.release();
    tracker = null;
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
