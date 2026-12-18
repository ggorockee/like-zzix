import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:likezzix/models/camera_filter.dart';
import 'package:likezzix/models/beauty.dart';
import 'package:likezzix/services/camera_effect_service.dart';

/// LUT 배치: 칸 번호 = 파랑, 칸 안의 가로 = 빨강, 세로 = 초록 (64단계, 8×8 칸)
img.Pixel _lookup(img.Image lut, int r, int g, int b) =>
    lut.getPixel((b % 8) * 64 + r, (b ~/ 8) * 64 + g);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(CameraEffectService.channelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  group('LUT 에셋', () {
    for (final filter in CameraFilter.values.where((f) => !f.isOriginal)) {
      test('${filter.label}: 512×512, 밝기 순서 유지', () {
        final lut = img.decodePng(File(filter.lutAsset!).readAsBytesSync())!;
        expect((lut.width, lut.height), (512, 512));
        // 검정은 어둡게, 흰색은 밝게 남는다
        final black = _lookup(lut, 0, 0, 0);
        final white = _lookup(lut, 63, 63, 63);
        expect(black.luminanceNormalized, lessThan(0.15));
        expect(white.luminanceNormalized, greaterThan(0.85));
        // 회색 단계가 올라가면 결과도 어두워지지 않는다
        var last = -1.0;
        for (var v = 0; v < 64; v += 7) {
          final y = _lookup(lut, v, v, v).luminanceNormalized.toDouble();
          expect(y, greaterThanOrEqualTo(last));
          last = y;
        }
      });
    }

    test('흑백은 모든 색이 회색', () {
      final lut = img.decodePng(
        File('assets/luts/mono.png').readAsBytesSync(),
      )!;
      for (final (r, g, b) in [
        (63, 0, 0),
        (0, 63, 0),
        (0, 0, 63),
        (40, 20, 5),
      ]) {
        final p = _lookup(lut, r, g, b);
        expect(p.r, p.g);
        expect(p.g, p.b);
      }
    });

    test('따뜻함은 회색을 빨강 쪽으로', () {
      final lut = img.decodePng(
        File('assets/luts/warm.png').readAsBytesSync(),
      )!;
      final p = _lookup(lut, 32, 32, 32);
      expect(p.r, greaterThan(p.b));
    });
  });

  group('CameraEffectService', () {
    late List<MethodCall> calls;
    Object? Function(MethodCall)? reply;

    setUp(() {
      calls = [];
      reply = null;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return reply?.call(call);
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('LUT 바이트는 필터마다 처음 한 번만 보낸다', () async {
      final service = CameraEffectService(supported: true);
      await service.select(CameraFilter.warm);
      await service.select(CameraFilter.original);
      await service.select(CameraFilter.warm);
      final luts = [for (final c in calls) (c.arguments as Map)['lut']];
      expect(luts[0], isA<Uint8List>());
      expect(luts[1], isNull);
      expect(luts[2], isNull);
      expect(
        [for (final c in calls) (c.arguments as Map)['id']],
        ['warm', 'original', 'warm'],
      );
    });

    test('사진 필터가 실패하면 필터 없이 자르고 실패를 알린다', () async {
      final failures = <String>[];
      final service = CameraEffectService(
        supported: true,
        onFailure: failures.add,
      );
      await service.select(CameraFilter.mono);
      reply = (call) => call.method == 'applyToPhoto'
          ? throw PlatformException(code: 'photo_failed')
          : null;

      final dir = Directory.systemTemp.createTempSync('fx');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/a.jpg';
      File(path)
          .writeAsBytesSync(img.encodeJpg(img.Image(width: 40, height: 30)));

      final done = await service.finishPhoto(path, 1, CameraFilter.mono);
      expect(done.filtered, isFalse);
      expect(img.decodeJpg(File(done.path).readAsBytesSync())!.width, 30);
      expect(failures, ['photo']);
    });

    test('필터를 적용하면 네이티브가 준 경로', () async {
      final service = CameraEffectService(supported: true);
      await service.select(CameraFilter.clear);
      reply = (call) => call.method == 'applyToPhoto' ? '/x/a_fx.jpg' : null;
      final done = await service.finishPhoto(
        '/x/a.jpg',
        0.75,
        CameraFilter.clear,
      );
      expect(done, (path: '/x/a_fx.jpg', filtered: true, beautified: false));
      final args = calls.last.arguments as Map;
      expect((args['ratio'], args['id']), (0.75, 'clear'));
    });

    test('끄기 스위치가 꺼져 있으면 네이티브 필터를 쓰지 않는다', () async {
      final service = CameraEffectService(supported: true);
      await service.select(CameraFilter.clear);
      await service.setEnabled(false);
      final dir = Directory.systemTemp.createTempSync('fx');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/b.jpg';
      File(path)
          .writeAsBytesSync(img.encodeJpg(img.Image(width: 30, height: 40)));
      final done = await service.finishPhoto(path, 0.75, CameraFilter.clear);
      expect(done, (path: path, filtered: false, beautified: false));
      expect(calls.where((c) => c.method == 'applyToPhoto'), isEmpty);
    });

    test('뷰티는 세기 하나를 보낸다 (0~1 로 자름)', () async {
      final service = CameraEffectService(supported: true);
      expect(await service.setBeauty(0.4), isTrue);
      expect(calls.last.method, 'setBeauty');
      expect(calls.last.arguments, 0.4);
      await service.setBeauty(1.7);
      expect(calls.last.arguments, 1.0);
    });

    test('뷰티 표시: 처음 50, 0 은 끔', () {
      expect(Beauty.initial, 0.5);
      expect(Beauty.chipLabel(0.5), '뷰티 50');
      expect(Beauty.chipLabel(0.004), '뷰티 끔');
      expect(Beauty.isOff(0), isTrue);
    });

    test('필터가 원본이어도 뷰티가 켜져 있으면 네이티브로 처리한다', () async {
      final service = CameraEffectService(supported: true);
      reply = (call) => call.method == 'applyToPhoto' ? '/x/c_fx.jpg' : null;
      final done = await service.finishPhoto(
        '/x/c.jpg',
        0.75,
        CameraFilter.original,
        beauty: 0.5,
      );
      expect(done, (path: '/x/c_fx.jpg', filtered: false, beautified: true));
      final args = calls.last.arguments as Map;
      expect((args['id'], args['beauty']), ('original', true));
    });

    test('필터도 뷰티도 없으면 네이티브를 부르지 않는다', () async {
      final service = CameraEffectService(supported: true);
      final dir = Directory.systemTemp.createTempSync('fx');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/d.jpg';
      File(path)
          .writeAsBytesSync(img.encodeJpg(img.Image(width: 30, height: 40)));
      await service.finishPhoto(path, 0.75, CameraFilter.original);
      expect(calls.where((c) => c.method == 'applyToPhoto'), isEmpty);
    });

    test('지원하지 않는 플랫폼은 채널을 부르지 않는다', () async {
      final service = CameraEffectService(supported: false);
      expect(await service.select(CameraFilter.warm), isFalse);
      expect(calls, isEmpty);
    });
  });
}
