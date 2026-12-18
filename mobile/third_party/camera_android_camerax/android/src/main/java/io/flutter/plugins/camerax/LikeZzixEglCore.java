// [LikeZZIX] 카메라 효과(색감 필터)용 EGL 도우미. 원본 플러그인에는 없는 파일.

package io.flutter.plugins.camerax;

import android.opengl.EGL14;
import android.opengl.EGLConfig;
import android.opengl.EGLContext;
import android.opengl.EGLDisplay;
import android.opengl.EGLSurface;
import android.view.Surface;
import androidx.annotation.NonNull;

/** OpenGL ES 2.0 컨텍스트 하나와 그 위의 출력 Surface 를 관리한다. 만든 스레드에서만 쓴다. */
final class LikeZzixEglCore {
  private EGLDisplay display;
  private EGLContext context;
  private final EGLConfig config;

  LikeZzixEglCore() {
    display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY);
    if (display == EGL14.EGL_NO_DISPLAY) throw new IllegalStateException("eglGetDisplay 실패");
    final int[] version = new int[2];
    if (!EGL14.eglInitialize(display, version, 0, version, 1)) {
      throw new IllegalStateException("eglInitialize 실패");
    }
    final int[] attribs = {
      EGL14.EGL_RED_SIZE, 8,
      EGL14.EGL_GREEN_SIZE, 8,
      EGL14.EGL_BLUE_SIZE, 8,
      EGL14.EGL_ALPHA_SIZE, 8,
      EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
      EGL14.EGL_SURFACE_TYPE, EGL14.EGL_WINDOW_BIT | EGL14.EGL_PBUFFER_BIT,
      EGL14.EGL_NONE
    };
    final EGLConfig[] configs = new EGLConfig[1];
    final int[] count = new int[1];
    if (!EGL14.eglChooseConfig(display, attribs, 0, configs, 0, 1, count, 0) || count[0] == 0) {
      throw new IllegalStateException("eglChooseConfig 실패");
    }
    config = configs[0];
    final int[] ctxAttribs = {EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE};
    context = EGL14.eglCreateContext(display, config, EGL14.EGL_NO_CONTEXT, ctxAttribs, 0);
    if (context == EGL14.EGL_NO_CONTEXT) throw new IllegalStateException("eglCreateContext 실패");
  }

  @NonNull
  EGLSurface createWindowSurface(@NonNull Surface surface) {
    final int[] attribs = {EGL14.EGL_NONE};
    final EGLSurface s = EGL14.eglCreateWindowSurface(display, config, surface, attribs, 0);
    if (s == null || s == EGL14.EGL_NO_SURFACE) {
      throw new IllegalStateException("eglCreateWindowSurface 실패: " + EGL14.eglGetError());
    }
    return s;
  }

  @NonNull
  EGLSurface createPbufferSurface(int width, int height) {
    final int[] attribs = {EGL14.EGL_WIDTH, width, EGL14.EGL_HEIGHT, height, EGL14.EGL_NONE};
    final EGLSurface s = EGL14.eglCreatePbufferSurface(display, config, attribs, 0);
    if (s == null || s == EGL14.EGL_NO_SURFACE) {
      throw new IllegalStateException("eglCreatePbufferSurface 실패: " + EGL14.eglGetError());
    }
    return s;
  }

  void makeCurrent(@NonNull EGLSurface surface) {
    if (!EGL14.eglMakeCurrent(display, surface, surface, context)) {
      throw new IllegalStateException("eglMakeCurrent 실패: " + EGL14.eglGetError());
    }
  }

  /** 화면 쪽이 버퍼를 늦게 가져가도 기다리지 않도록 swap 간격 0. */
  void setSwapIntervalZero() {
    EGL14.eglSwapInterval(display, 0);
  }

  boolean swapBuffers(@NonNull EGLSurface surface) {
    return EGL14.eglSwapBuffers(display, surface);
  }

  void releaseSurface(@NonNull EGLSurface surface) {
    if (surface != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(display, surface);
  }

  void release() {
    if (display == EGL14.EGL_NO_DISPLAY) return;
    EGL14.eglMakeCurrent(
        display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT);
    EGL14.eglDestroyContext(display, context);
    EGL14.eglReleaseThread();
    // eglTerminate 는 하지 않는다: 같은 기본 디스플레이를 Flutter 엔진도 쓴다
    display = EGL14.EGL_NO_DISPLAY;
    context = EGL14.EGL_NO_CONTEXT;
  }
}
