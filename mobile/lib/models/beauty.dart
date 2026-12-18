/// 뷰티 보정 세기 0~1 (앱에서는 슬라이더 0~100). 0 이면 끔.
///
/// 지금은 얼굴 안 피부의 잡티·주름만 지운다 (눈·입·눈썹·윤곽은 그대로).
/// 미리보기와 저장 사진에 같은 세기가 적용된다. 계산은 네이티브 `LikeZzixFaceShape`
/// (Android Java · iOS Swift)에 있다.
abstract final class Beauty {
  /// 처음 실행했을 때의 세기
  static const initial = 0.5;

  static double clamp(double value) =>
      value.isNaN ? initial : value.clamp(0, 1);

  /// 화면에 보이는 숫자 0~100
  static int percent(double value) => (clamp(value) * 100).round();

  static bool isOff(double value) => percent(value) == 0;

  /// 설정 줄 칩에 쓰는 짧은 이름
  static String chipLabel(double value) =>
      isOff(value) ? '뷰티 끔' : '뷰티 ${percent(value)}';
}
