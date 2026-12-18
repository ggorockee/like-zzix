// [LikeZZIX] 카메라 효과(색감 필터) 상태와 앱 채널 "likezzix/camera_effect". 원본 플러그인에는 없는 파일.

package io.flutter.plugins.camerax;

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
 *   <li>{@code applyToPhoto({path, ratio, id})}: 찍은 사진에 같은 필터 + 비율 자르기 → 새 경로.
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

  private static volatile boolean enabled = true;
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

  static void attach(@NonNull BinaryMessenger messenger) {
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
    if (path == null || ratio == null || id == null) {
      result.error("bad_args", "path·ratio·id 필요", null);
      return;
    }
    final Lut lut = luts.get(id);
    if (lut == null) {
      result.error("no_lut", "불러오지 않은 필터: " + id, null);
      return;
    }
    photoExecutor.execute(() -> {
      try {
        final String out = LikeZzixPhotoProcessor.apply(path, ratio, lut);
        main.post(() -> result.success(out));
      } catch (Throwable e) {
        Log.e(TAG, "사진 필터 실패", e);
        main.post(() -> result.error("photo_failed", String.valueOf(e.getMessage()), null));
      }
    });
  }
}
