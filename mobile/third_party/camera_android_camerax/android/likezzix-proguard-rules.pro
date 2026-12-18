# [LikeZZIX] MediaPipe Tasks: JNI 와 protobuf 가 이름으로 클래스를 찾으므로 지우거나 이름을 바꾸면 안 된다.
-keep class com.google.mediapipe.** { *; }
-keep class com.google.protobuf.** { *; }
-dontwarn com.google.mediapipe.**
-dontwarn com.google.protobuf.**
-dontwarn javax.annotation.**
-dontwarn com.google.auto.value.**
# Flogger(MediaPipe 로그)는 호출한 클래스를 스택에서 이름으로 찾는다. 이름이 바뀌면 Graph 초기화가 실패한다
# ("no caller found on the stack", 2026-12-18 실기기에서 확인).
-keep class com.google.common.flogger.** { *; }
-dontwarn com.google.common.flogger.**
