// [LikeZZIX] MediaPipe 로 얼굴 점(478개)과 피부 영역을 찾는다. 원본 플러그인에는 없는 파일.

package io.flutter.plugins.camerax;

import android.graphics.Bitmap;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.SystemClock;
import android.util.Log;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import com.google.mediapipe.framework.image.BitmapImageBuilder;
import com.google.mediapipe.framework.image.ByteBufferExtractor;
import com.google.mediapipe.framework.image.MPImage;
import com.google.mediapipe.tasks.components.containers.NormalizedLandmark;
import com.google.mediapipe.tasks.core.BaseOptions;
import com.google.mediapipe.tasks.core.Delegate;
import com.google.mediapipe.tasks.vision.core.RunningMode;
import com.google.mediapipe.tasks.vision.facelandmarker.FaceLandmarker;
import com.google.mediapipe.tasks.vision.facelandmarker.FaceLandmarkerResult;
import com.google.mediapipe.tasks.vision.imagesegmenter.ImageSegmenter;
import com.google.mediapipe.tasks.vision.imagesegmenter.ImageSegmenterResult;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.FloatBuffer;
import java.util.List;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * 미리보기용 얼굴 인식. GL 스레드가 작은 바로 선 이미지(RGBA)를 넘기면 두 전용 스레드가 따로 처리한다.
 *
 * <ul>
 *   <li>얼굴 점 (Face Landmarker, 수십 ms): 쉬고 있으면 매 프레임. 보정 위치가 얼굴을 바로 따라가게.
 *   <li>피부 영역 (Image Segmenter, 셀피 다중 분류 모델, 기기에 따라 100~200ms): {@link #SKIN_INTERVAL_MS} 마다 한
 *       번. 같은 프레임의 얼굴 점도 같이 구해 돌려주므로, 렌더러가 그때 자세와 지금 자세로 피부 영역을 얼굴에 붙여
 *       움직인다 (LikeZzixFaceShape.skinMatrix). 매 프레임 돌리면 CPU 를 다 써서 미리보기가 끊긴다.
 * </ul>
 *
 * <p>앞 프레임을 처리하는 동안 들어온 프레임은 넘기지 않는다(버림). 피부 영역은 입력과 같은 크기, 픽셀마다 두 바이트
 * (얼굴 피부, 몸 피부 확률 × 255). 사진용은 {@link #detectStill}, {@link #segmentStill}.
 *
 * <p>CPU(XNNPACK)로 실행한다. GPU 위임은 기기에 따라 네이티브 오류로 앱이 종료될 수 있다.
 */
final class LikeZzixFaceTracker {
  private static final String TAG = "LikeZzixFace";

  /** 피부 모델의 분류 번호. */
  static final int BODY_SKIN = 2;
  static final int FACE_SKIN = 3;

  /** 피부 영역을 흐리는 반경 = 이미지 폭 × 이 값 (상자 흐림 두 번). */
  static final float SKIN_BLUR = 0.04f;

  /** 흐린 뒤 곱하는 값 (가운데는 꽉 차게, 가장자리만 부드럽게). */
  static final float SKIN_GAIN = 1.4f;

  /** 피부 영역을 다시 구하는 간격. */
  static final long SKIN_INTERVAL_MS = 400;

  /** 얼굴 점 결과. landmarks 는 (x0, y0, x1, y1, …) 바로 선 이미지 0~1, 얼굴이 없으면 null. */
  static final class Result {
    @Nullable final float[] landmarks;
    final long seq;
    final long elapsedMs;

    Result(@Nullable float[] landmarks, long seq, long elapsedMs) {
      this.landmarks = landmarks;
      this.seq = seq;
      this.elapsedMs = elapsedMs;
    }
  }

  /** 피부 영역 결과. 같은 프레임의 얼굴 점과 함께. 얼굴이 없던 프레임은 결과를 만들지 않는다. */
  static final class SkinResult {
    @NonNull final float[] landmarks;
    @NonNull final ByteBuffer mask;
    final int width;
    final int height;
    final long seq;
    final long elapsedMs;

    SkinResult(
        @NonNull float[] landmarks, @NonNull ByteBuffer mask, int width, int height, long seq, long elapsedMs) {
      this.landmarks = landmarks;
      this.mask = mask;
      this.width = width;
      this.height = height;
      this.seq = seq;
      this.elapsedMs = elapsedMs;
    }
  }

  private final Worker face = new Worker("LikeZzixFace", false);
  private final Worker skin = new Worker("LikeZzixSkin", true);
  private long lastSkinStart = -SKIN_INTERVAL_MS;

  /** GL 스레드. 얼굴 점 스레드가 쉬고 있으면 [w]×[h] RGBA 를 읽어 넣을 버퍼, 아니면 null. */
  @Nullable
  ByteBuffer acquire(int w, int h) {
    return face.acquire(w, h);
  }

  /** GL 스레드. 피부 스레드가 쉬고 있고 간격이 지났으면 버퍼, 아니면 null. */
  @Nullable
  ByteBuffer acquireSkin(int w, int h) {
    if (SystemClock.elapsedRealtime() - lastSkinStart < SKIN_INTERVAL_MS) return null;
    return skin.acquire(w, h);
  }

  /** GL 스레드. {@link #acquire} 로 받은 버퍼를 채운 뒤 호출. */
  void submit(long timestampMs) {
    face.submit(timestampMs);
  }

  /** GL 스레드. {@link #acquireSkin} 으로 받은 버퍼를 채운 뒤 호출. */
  void submitSkin(long timestampMs) {
    lastSkinStart = SystemClock.elapsedRealtime();
    skin.submit(timestampMs);
  }

  @Nullable
  Result latest() {
    return face.latest;
  }

  @Nullable
  SkinResult latestSkin() {
    return skin.latestSkin;
  }

  void release() {
    face.release();
    skin.release();
  }

  /** 전용 스레드 하나. [withSkin] 이면 얼굴 점에 더해 피부 영역도 구한다. */
  private static final class Worker {
    private final HandlerThread thread;
    private final Handler handler;
    private final boolean withSkin;
    private final AtomicBoolean busy = new AtomicBoolean(false);
    private volatile boolean failed;
    @Nullable volatile Result latest;
    @Nullable volatile SkinResult latestSkin;

    // GL 스레드: busy 가 아닐 때만 바꾼다
    @Nullable private ByteBuffer pixels;
    private int width;
    private int height;

    // 전용 스레드에서만 쓴다
    @Nullable private FaceLandmarker landmarker;
    @Nullable private ImageSegmenter segmenter;
    @Nullable private Bitmap bitmap;
    private long lastTimestampMs = -1;
    private long seq;

    Worker(String name, boolean withSkin) {
      this.withSkin = withSkin;
      thread = new HandlerThread(name);
      thread.start();
      handler = new Handler(thread.getLooper());
    }

    @Nullable
    ByteBuffer acquire(int w, int h) {
      if (failed || busy.get()) return null;
      if (pixels == null || width != w || height != h) {
        pixels = ByteBuffer.allocateDirect(w * h * 4).order(ByteOrder.nativeOrder());
        width = w;
        height = h;
      }
      pixels.position(0);
      return pixels;
    }

    void submit(long timestampMs) {
      final ByteBuffer buffer = pixels;
      if (buffer == null) return;
      final int w = width;
      final int h = height;
      busy.set(true);
      if (!handler.post(() -> {
        try {
          run(buffer, w, h, timestampMs);
        } finally {
          busy.set(false);
        }
      })) {
        busy.set(false);
      }
    }

    void release() {
      handler.post(() -> {
        if (landmarker != null) landmarker.close();
        landmarker = null;
        if (segmenter != null) segmenter.close();
        segmenter = null;
        if (bitmap != null) bitmap.recycle();
        bitmap = null;
        thread.quitSafely();
      });
    }

    private void run(ByteBuffer buffer, int w, int h, long timestampMs) {
      try {
        if (landmarker == null) landmarker = create(RunningMode.VIDEO);
        if (withSkin && segmenter == null) segmenter = createSegmenter(RunningMode.VIDEO);
        if (bitmap == null || bitmap.getWidth() != w || bitmap.getHeight() != h) {
          if (bitmap != null) bitmap.recycle();
          bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888);
        }
        buffer.position(0);
        bitmap.copyPixelsFromBuffer(buffer);
        // VIDEO 모드는 시각이 계속 커져야 한다
        final long ts = Math.max(timestampMs, lastTimestampMs + 1);
        lastTimestampMs = ts;
        final long start = SystemClock.elapsedRealtime();
        final MPImage image = new BitmapImageBuilder(bitmap).build();
        final float[] landmarks = firstFace(landmarker.detectForVideo(image, ts));
        if (!withSkin) {
          latest = new Result(landmarks, ++seq, SystemClock.elapsedRealtime() - start);
          return;
        }
        // 얼굴이 없으면 피부 영역도 필요 없다
        if (landmarks == null) return;
        final ByteBuffer mask = skinMask(segmenter.segmentForVideo(image, ts), w, h);
        latestSkin = new SkinResult(landmarks, mask, w, h, ++seq, SystemClock.elapsedRealtime() - start);
      } catch (RuntimeException | LinkageError e) {
        // 다시 시도해도 같은 오류가 날 가능성이 크다: 이 미리보기에서는 뷰티 보정을 멈춘다
        failed = true;
        latest = null;
        latestSkin = null;
        LikeZzixEffect.reportFailure(withSkin ? "skin_segment" : "face_detect", e);
      }
    }
  }

  @NonNull
  private static FaceLandmarker create(RunningMode mode) {
    final ByteBuffer model = LikeZzixEffect.faceModel();
    if (model == null) throw new IllegalStateException("얼굴 모델을 읽지 못함");
    final BaseOptions base =
        BaseOptions.builder().setModelAssetBuffer(model).setDelegate(Delegate.CPU).build();
    final FaceLandmarker.FaceLandmarkerOptions options =
        FaceLandmarker.FaceLandmarkerOptions.builder()
            .setBaseOptions(base)
            .setRunningMode(mode)
            .setNumFaces(1)
            .setMinFaceDetectionConfidence(0.5f)
            .setMinFacePresenceConfidence(0.5f)
            .setMinTrackingConfidence(0.5f)
            .setOutputFaceBlendshapes(false)
            .setOutputFacialTransformationMatrixes(false)
            .build();
    final long start = SystemClock.elapsedRealtime();
    final FaceLandmarker created = FaceLandmarker.createFromOptions(LikeZzixEffect.context(), options);
    Log.i(TAG, "얼굴 인식 준비 " + mode + " " + (SystemClock.elapsedRealtime() - start) + "ms");
    return created;
  }

  @NonNull
  private static ImageSegmenter createSegmenter(RunningMode mode) {
    final ByteBuffer model = LikeZzixEffect.skinModel();
    if (model == null) throw new IllegalStateException("피부 모델을 읽지 못함");
    final BaseOptions base =
        BaseOptions.builder().setModelAssetBuffer(model).setDelegate(Delegate.CPU).build();
    final ImageSegmenter.ImageSegmenterOptions options =
        ImageSegmenter.ImageSegmenterOptions.builder()
            .setBaseOptions(base)
            .setRunningMode(mode)
            .setOutputConfidenceMasks(true)
            .setOutputCategoryMask(false)
            .build();
    final long start = SystemClock.elapsedRealtime();
    final ImageSegmenter created = ImageSegmenter.createFromOptions(LikeZzixEffect.context(), options);
    Log.i(TAG, "피부 구분 준비 " + mode + " " + (SystemClock.elapsedRealtime() - start) + "ms");
    return created;
  }

  /**
   * 얼굴 피부·몸 피부 확률을 넓게 흐려 [w]×[h]×2 바이트로. 셰이더는 이것을 "대략 이 근처가 피부" 로만 쓴다. 결과가
   * 이상하면 예외.
   */
  @NonNull
  static ByteBuffer skinMask(@NonNull ImageSegmenterResult result, int w, int h) {
    final List<MPImage> masks = result.confidenceMasks().orElse(null);
    if (masks == null || masks.size() <= FACE_SKIN) throw new IllegalStateException("피부 구분 결과 없음");
    final MPImage faceMask = masks.get(FACE_SKIN);
    final MPImage bodyMask = masks.get(BODY_SKIN);
    if (faceMask.getWidth() != w || faceMask.getHeight() != h) {
      throw new IllegalStateException("피부 구분 크기 " + faceMask.getWidth() + "x" + faceMask.getHeight());
    }
    final FloatBuffer f = ByteBufferExtractor.extract(faceMask).order(ByteOrder.nativeOrder()).asFloatBuffer();
    final FloatBuffer b = ByteBufferExtractor.extract(bodyMask).order(ByteOrder.nativeOrder()).asFloatBuffer();
    final float[] fa = new float[w * h];
    final float[] ba = new float[w * h];
    f.get(fa);
    b.get(ba);
    final int r = Math.max(1, Math.round(w * SKIN_BLUR));
    soften(fa, w, h, r);
    soften(ba, w, h, r);
    final ByteBuffer out = ByteBuffer.allocateDirect(w * h * 2);
    for (int i = 0; i < w * h; i++) {
      out.put(toByte(fa[i] * SKIN_GAIN));
      out.put(toByte(ba[i] * SKIN_GAIN));
    }
    out.position(0);
    return out;
  }

  /** 상자 흐림 (가로·세로) 두 번 = 대략 가우시안. 가장자리는 끝 값 반복. */
  static void soften(float[] a, int w, int h, int r) {
    final float[] tmp = new float[a.length];
    for (int pass = 0; pass < 2; pass++) {
      boxLine(a, tmp, w, h, r, true);
      boxLine(tmp, a, w, h, r, false);
    }
  }

  private static void boxLine(float[] src, float[] dst, int w, int h, int r, boolean horizontal) {
    final int lines = horizontal ? h : w;
    final int len = horizontal ? w : h;
    final int step = horizontal ? 1 : w;
    final float scale = 1f / (2 * r + 1);
    for (int line = 0; line < lines; line++) {
      final int base = horizontal ? line * w : line;
      float sum = 0f;
      for (int i = -r; i <= r; i++) sum += src[base + clamp(i, len) * step];
      for (int i = 0; i < len; i++) {
        dst[base + i * step] = sum * scale;
        sum += src[base + clamp(i + r + 1, len) * step] - src[base + clamp(i - r, len) * step];
      }
    }
  }

  private static int clamp(int i, int len) {
    return i < 0 ? 0 : (i >= len ? len - 1 : i);
  }

  private static byte toByte(float v) {
    return (byte) Math.round(Math.max(0f, Math.min(1f, v)) * 255f);
  }

  @Nullable
  private static float[] firstFace(@Nullable FaceLandmarkerResult result) {
    if (result == null) return null;
    final List<List<NormalizedLandmark>> faces = result.faceLandmarks();
    if (faces == null || faces.isEmpty()) return null;
    final List<NormalizedLandmark> f = faces.get(0);
    if (f.size() < LikeZzixFaceShape.LANDMARKS) return null;
    final float[] out = new float[LikeZzixFaceShape.LANDMARKS * 2];
    for (int i = 0; i < LikeZzixFaceShape.LANDMARKS; i++) {
      out[i * 2] = f.get(i).x();
      out[i * 2 + 1] = f.get(i).y();
    }
    return out;
  }

  // 사진용 (IMAGE 모드). 사진 처리 스레드 하나에서만 부른다.
  @Nullable private static FaceLandmarker still;
  @Nullable private static ImageSegmenter stillSegmenter;

  /** 바로 선 [upright] 사진에서 얼굴 점을 찾는다. 얼굴이 없으면 null, 준비 실패는 예외. */
  @Nullable
  static float[] detectStill(@NonNull Bitmap upright) {
    if (still == null) still = create(RunningMode.IMAGE);
    return firstFace(still.detect(new BitmapImageBuilder(upright).build()));
  }

  /** 바로 선 [upright] 사진의 피부 영역 ({@link #skinMask} 형식). 준비 실패는 예외. */
  @NonNull
  static ByteBuffer segmentStill(@NonNull Bitmap upright) {
    if (stillSegmenter == null) stillSegmenter = createSegmenter(RunningMode.IMAGE);
    return skinMask(
        stillSegmenter.segment(new BitmapImageBuilder(upright).build()),
        upright.getWidth(),
        upright.getHeight());
  }
}
