// 색감 필터 LUT PNG 생성기. 실행: dart run tool/generate_luts.dart (mobile 폴더에서)
//
// 결과는 assets/luts/<id>.png (512×512, 64단계, 8×8 칸). 칸 번호 = 파랑, 칸 안의 가로 = 빨강,
// 세로(위에서 아래) = 초록. Android 셰이더(LikeZzixLutProgram)와 iOS(LikeZzixEffect.swift)가 같은 배치로 읽는다.
// 디자이너가 만든 LUT 로 바꿀 때도 같은 배치의 512×512 PNG 면 된다 (Photoshop 등의 "lookup.png" 형식).
import 'dart:io';
import 'dart:math' as math;

import 'package:image/image.dart' as img;

typedef _Rgb = (double, double, double);

double _clamp(double v) => v.clamp(0.0, 1.0);

double _luma(double r, double g, double b) => 0.299 * r + 0.587 * g + 0.114 * b;

_Rgb _saturate(_Rgb c, double amount) {
  final (r, g, b) = c;
  final y = _luma(r, g, b);
  return (y + (r - y) * amount, y + (g - y) * amount, y + (b - y) * amount);
}

/// 약한 S 곡선 (amount 0 = 그대로)
double _contrast(double v, double amount) =>
    v + (v * v * (3 - 2 * v) - v) * amount;

/// 맑음: 밝게, 그림자를 살짝 들어 올리고, 하이라이트는 약간 차갑게, 채도 조금 올림
_Rgb _clear(_Rgb c) {
  var (r, g, b) = c;
  double lift(double v) => 1 - math.pow(1 - v, 1.18).toDouble();
  r = lift(r);
  g = lift(g);
  b = lift(b);
  final y = _luma(r, g, b);
  r -= 0.015 * y;
  b += 0.03 * y;
  return _saturate((r, g, b), 1.06);
}

/// 따뜻함: 빨강·노랑 쪽으로, 파랑 줄이고, 대비는 아주 약하게
_Rgb _warm(_Rgb c) {
  var (r, g, b) = c;
  r = r + 0.07 * (1 - r) * math.sqrt(r);
  g = g + 0.025 * (1 - g);
  b = b * 0.9;
  return (_contrast(r, 0.12), _contrast(g, 0.12), _contrast(b, 0.12));
}

/// 흑백: 밝기만 남기고 대비를 조금 올림
_Rgb _mono(_Rgb c) {
  final (r, g, b) = c;
  final y = _contrast(_luma(r, g, b), 0.3);
  return (y, y, y);
}

const _filters = <String, _Rgb Function(_Rgb)>{
  'clear': _clear,
  'warm': _warm,
  'mono': _mono,
};

img.Image _build(_Rgb Function(_Rgb) f) {
  final image = img.Image(width: 512, height: 512);
  for (var bi = 0; bi < 64; bi++) {
    final tx = bi % 8;
    final ty = bi ~/ 8;
    for (var gi = 0; gi < 64; gi++) {
      for (var ri = 0; ri < 64; ri++) {
        final (r, g, b) = f((ri / 63, gi / 63, bi / 63));
        image.setPixelRgb(
          tx * 64 + ri,
          ty * 64 + gi,
          (_clamp(r) * 255).round(),
          (_clamp(g) * 255).round(),
          (_clamp(b) * 255).round(),
        );
      }
    }
  }
  return image;
}

void main() {
  for (final MapEntry(key: id, value: f) in _filters.entries) {
    final file = File('assets/luts/$id.png')..createSync(recursive: true);
    file.writeAsBytesSync(img.encodePng(_build(f)));
    stdout.writeln('${file.path} 생성');
  }
}
