// [LikeZZIX] 카메라 효과(뷰티·색감 필터) 상태와 앱 채널 "likezzix/camera_effect". 원본 플러그인에는 없는 파일.

package io.flutter.plugins.camerax;

import android.annotation.SuppressLint;
import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.io.IOException;
import java.io.InputStream;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * 앱(Dart)과 주고받는 메서드:
 *
 * <ul>
 *   <li>{@code setEnabled(bool)}: 끄기 스위치. 카메라를 열기 전에 정해야 한다 (미리보기 연결 방식이 바뀜).
 *   <li>{@code setFilter({id, lut})}: 지금 필터. lut 은 512×512 PNG 바이트, 원본이면 null.
 *   <li>{@code setBeauty(double)}: 뷰티 세기 0~1 (피부 보정·피부톤·눈·얼굴 선을 함께). 0 이면 얼굴 인식도 하지
 *       않는다.
 *   <li>{@code applyToPhoto({path, ratio, id, beauty})}: 찍은 사진에 같은 뷰티·필터 + 비율 자르기 → 새 경로. id 가
 *       {@code original} 이면 색은 그대로, beauty 가 true 면 지금 뷰티 세기를 쓴다.
 * </ul>
 *
 * <p>네이티브 → 앱: {@code failed({stage, message})} (지표 기록용).
 */
final class LikeZzixEffect implements MethodChannel.MethodCallHandler {
  private static final String TAG = "LikeZzixEffect";
  static final String CHANNEL = "likezzix/camera_effect";
  static final int LUT_SIZE = 512;

  /** 디코딩한 LUT. 여러 GL 스레드가 읽기만 하므로 recycle 하지 않는다. */
  static final class Lut {
    final String id;
    final Bitmap bitmap;

    Lut(String id, Bitmap bitmap) {
      this.id = id;
      this.bitmap = bitmap;
    }
  }

  /** Flutter 에셋의 얼굴 모델 (MediaPipe Face Landmarker, float16). */
  static final String FACE_MODEL_ASSET = "assets/models/face_landmarker.task";

  /** Flutter 에셋의 피부 구분 모델 (MediaPipe Selfie Multiclass: 0 배경, 1 머리카락, 2 몸 피부, 3 얼굴 피부, 4 옷, 5 안경 등). */
  static final String SKIN_MODEL_ASSET = "assets/models/selfie_multiclass_256x256.tflite";

  private static volatile boolean enabled = true;
  private static volatile float beauty = 0f;
  // 앱 Context 는 엔진보다 오래 살므로 붙잡아도 누수가 아니다
  @SuppressLint("StaticFieldLeak")
  @Nullable private static Context appContext;
  @Nullable private static String faceModelPath;
  @Nullable private static String skinModelPath;
  @Nullable private static ByteBuffer faceModel;
  @Nullable private static ByteBuffer skinModel;
  @Nullable private static volatile Lut current;
  private static final Map<String, Lut> luts = new ConcurrentHashMap<>();
  @Nullable private static MethodChannel channel;
  private static final ExecutorService photoExecutor = Executors.newSingleThreadExecutor();
  private static final Handler main = new Handler(Looper.getMainLooper());

  static boolean isEnabled() {
    return enabled;
  }

  @Nullable
  static Lut currentLut() {
    return current;
  }

  /** 뷰티 세기 0~1 (끄기 스위치가 꺼져 있으면 0). */
  static float beauty() {
    return enabled ? beauty : 0f;
  }

  @NonNull
  static Context context() {
    final Context c = appContext;
    if (c == null) throw new IllegalStateException("플러그인이 붙기 전");
    return c;
  }

  /** 얼굴 모델 바이트 (direct). 처음 부를 때 에셋에서 읽는다. 실패하면 null. */
  @Nullable
  static synchronized ByteBuffer faceModel() {
    if (faceModel == null) faceModel = read(faceModelPath);
    return faceModel == null ? null : faceModel.duplicate();
  }

  /** 피부 구분 모델 바이트 (direct). 처음 부를 때 에셋에서 읽는다. 실패하면 null. */
  @Nullable
  static synchronized ByteBuffer skinModel() {
    if (skinModel == null) skinModel = read(skinModelPath);
    return skinModel == null ? null : skinModel.duplicate();
  }

  @Nullable
  private static ByteBuffer read(@Nullable String path) {
    final Context c = appContext;
    if (c == null || path == null) return null;
    try (InputStream in = c.getAssets().open(path)) {
      final java.io.ByteArrayOutputStream bytes = new java.io.ByteArrayOutputStream(4 << 20);
      final byte[] chunk = new byte[64 << 10];
      int n;
      while ((n = in.read(chunk)) > 0) bytes.write(chunk, 0, n);
      final ByteBuffer buffer =
          ByteBuffer.allocateDirect(bytes.size()).order(ByteOrder.nativeOrder());
      buffer.put(bytes.toByteArray()).position(0);
      return buffer;
    } catch (IOException e) {
      Log.e(TAG, "모델 읽기 실패: " + path, e);
      return null;
    }
  }

  static void attach(
      @NonNull BinaryMessenger messenger,
      @NonNull Context context,
      @NonNull String facePath,
      @NonNull String skinPath) {
    appContext = context.getApplicationContext();
    faceModelPath = facePath;
    skinModelPath = skinPath;
    channel = new MethodChannel(messenger, CHANNEL);
    channel.setMethodCallHandler(new LikeZzixEffect());
  }

  static void detach() {
    if (channel != null) channel.setMethodCallHandler(null);
    channel = null;
  }

  /** 어느 스레드에서나 호출 가능. 앱이 filter_failed 를 기록한다. */
  static void reportFailure(@NonNull String stage, @NonNull Throwable error) {
    Log.e(TAG, stage + " 실패", error);
    main.post(() -> {
      final MethodChannel c = channel;
      if (c == null) return;
      final Map<String, Object> args = new HashMap<>();
      args.put("stage", stage);
      args.put("message", String.valueOf(error.getMessage()));
      c.invokeMethod("failed", args);
    });
  }

  @Override
  public void onMethodCall(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
    switch (call.method) {
      case "setEnabled":
        enabled = Boolean.TRUE.equals(call.arguments);
        result.success(null);
        break;
      case "setFilter":
        setFilter(call, result);
        break;
      case "setBeauty":
        final Object value = call.arguments;
        beauty = value instanceof Number ? Math.max(0f, Math.min(1f, ((Number) value).floatValue())) : 0f;
        result.success(null);
        break;
      case "applyToPhoto":
        applyToPhoto(call, result);
        break;
      default:
        result.notImplemented();
    }
  }

  private static void setFilter(MethodCall call, MethodChannel.Result result) {
    final String id = call.argument("id");
    final byte[] bytes = call.argument("lut");
    if (id == null) {
      result.error("bad_args", "id 없음", null);
      return;
    }
    if (bytes == null) {
      current = luts.get(id); // 원본이면 null
      result.success(null);
      return;
    }
    final Bitmap bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.length);
    if (bitmap == null || bitmap.getWidth() != LUT_SIZE || bitmap.getHeight() != LUT_SIZE) {
      result.error("bad_lut", "LUT 는 " + LUT_SIZE + "×" + LUT_SIZE + " PNG 여야 함: " + id, null);
      return;
    }
    final Lut lut = new Lut(id, bitmap);
    luts.put(id, lut);
    current = lut;
    result.success(null);
  }

  private static void applyToPhoto(MethodCall call, MethodChannel.Result result) {
    final String path = call.argument("path");
    final Double ratio = call.argument("ratio");
    final String id = call.argument("id");
    final Boolean beautyArg = call.argument("beauty");
    if (path == null || ratio == null || id == null) {
      result.error("bad_args", "path·ratio·id 필요", null);
      return;
    }
    final Lut lut = luts.get(id);
    if (lut == null && !"original".equals(id)) {
      result.error("no_lut", "불러오지 않은 필터: " + id, null);
      return;
    }
    final float level = Boolean.TRUE.equals(beautyArg) ? beauty() : 0f;
    photoExecutor.execute(() -> {
      try {
        final String out = LikeZzixPhotoProcessor.apply(path, ratio, lut, level);
        main.post(() -> result.success(out));
      } catch (Throwable e) {
        Log.e(TAG, "사진 필터 실패", e);
        main.post(() -> result.error("photo_failed", String.valueOf(e.getMessage()), null));
      }
    });
  }
}
