/// 카메라 색감 필터. 미리보기와 저장 사진에 같은 LUT 가 적용된다.
///
/// LUT 이미지는 `tool/generate_luts.dart`로 만든다 (512×512, 64단계).
enum CameraFilter {
  original('original', '원본', null),
  clear('clear', '맑음', 'assets/luts/clear.png'),
  warm('warm', '따뜻함', 'assets/luts/warm.png'),
  mono('mono', '흑백', 'assets/luts/mono.png');

  const CameraFilter(this.id, this.label, this.lutAsset);

  /// 네이티브·저장 값에 쓰는 이름 (바꾸지 않는다)
  final String id;
  final String label;

  /// 원본이면 null
  final String? lutAsset;

  bool get isOriginal => lutAsset == null;

  static CameraFilter fromId(String? id) =>
      values.firstWhere((f) => f.id == id, orElse: () => CameraFilter.original);
}
