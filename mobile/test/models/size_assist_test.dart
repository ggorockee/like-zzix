import 'dart:io';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:likezzix/models/coach.dart';
import 'package:likezzix/models/composition_fit.dart';
import 'package:likezzix/models/preset.dart';
import 'package:likezzix/models/subject.dart';
import 'package:likezzix/providers/composition_providers.dart';
import 'package:likezzix/providers/preset_providers.dart';
import 'package:likezzix/services/preset_repository.dart';
import 'package:likezzix/widgets/composition_painter.dart';

const finder = Size(360, 480);
const focal = 480.0;

void main() {
  final presets = PresetRepository.parseTemplates(
    File(PresetRepository.templatesAsset).readAsStringSync(),
  );
  Preset preset(String id) => presets.firstWhere((p) => p.id == id);

  LivePerson faceAt(Target t, double scale) => LivePerson.face(
    Rect.fromCenter(
      center: t.center,
      width: t.size * 0.8 * scale,
      height: t.size * scale,
    ),
  );

  CompositionFit fitAt(List<Target> t, double scale) => CompositionFit.evaluate(
    t,
    [for (final x in t) faceAt(x, scale)],
    focal: focal,
  );

  group('지금 크기로 (목표 크기 배율)', () {
    test('얼굴 자리는 위치·허용 반경은 그대로, 크기 범위만 배율만큼', () {
      final base = Target.of(preset('cmp-center'), finder).single as FaceTarget;
      final half =
          Target.of(preset('cmp-center'), finder, sizeScale: 0.5).single
              as FaceTarget;
      expect(half.center, base.center);
      expect(half.radius, base.radius);
      expect(half.sizeMin, closeTo(base.sizeMin * 0.5, 1e-9));
      expect(half.size, closeTo(base.size * 0.5, 1e-9));
    });

    test('작게 보이던 얼굴을 목표로 삼으면 크기 조건을 통과한다', () {
      final base = Target.of(preset('cmp-center'), finder);
      final before = fitAt(base, 0.5);
      expect(before.action, CoachAction.stepCloser);
      final k = Target.clampScale(base, before.meanScale!, finder);
      final after = CompositionFit.evaluate(
        Target.of(preset('cmp-center'), finder, sizeScale: k),
        [faceAt(base.single, 0.5)],
        focal: focal,
      );
      expect(after.action, CoachAction.hold);
      expect(after.score, greaterThanOrEqualTo(CompositionFit.enterScore));
    });

    test('몸 자리는 머리·발 사이 가운데를 기준으로 줄고, 화면 밖으로 키울 수 없다', () {
      final p = preset('cmp-symmetry');
      final base = Target.of(p, finder).single as BodyTarget;
      final small = Target.of(p, finder, sizeScale: 0.5).single as BodyTarget;
      expect(small.center.dy, closeTo(base.center.dy, 1e-9));
      expect(small.size, closeTo(base.size * 0.5, 1e-9));
      final k = Target.clampScale([base], 3, finder);
      final big = base.scaled(k);
      expect(big.head.dy, greaterThanOrEqualTo(-1e-6));
      expect(big.bottom.dy, lessThanOrEqualTo(finder.height + 1e-6));
    });

    test('얼굴 타이트 크롭·전신은 크기가 곧 구도라 고정', () {
      expect(preset('cmp-tight').template!.sizeFixed, isTrue);
      expect(preset('cmp-full-body').template!.sizeFixed, isTrue);
      expect(preset('cmp-center').template!.sizeFixed, isFalse);
      // 반전해도 유지
      expect(preset('cmp-tight').flipped.template!.sizeFixed, isTrue);
    });

    test('실루엣은 목표 배율만큼 그린다', () {
      final p = preset('cmp-center');
      final t = Target.of(p, finder, sizeScale: 0.6).single;
      expect(
        CompositionPainter.scaleOf(p.template!, t, finder),
        closeTo(0.6, 1e-9),
      );
    });

    test('구도를 바꾸면 배율이 1로 돌아간다', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final p = preset('cmp-center');
      c.read(selectedPresetProvider.notifier).toggle(p);
      final targets = Target.of(p, finder);
      c
          .read(compositionProvider.notifier)
          .update([faceAt(targets.single, 0.5)], targets, focal: focal);
      c.read(sizeScaleProvider.notifier).matchCurrent(p, finder);
      expect(c.read(sizeScaleProvider), closeTo(0.5, 0.02));
      c.read(selectedPresetProvider.notifier).toggle(preset('cmp-thirds'));
      expect(c.read(sizeScaleProvider), 1);
    });
  });

  group('걸음 대신 줌', () {
    final t = Target.of(preset('cmp-center'), finder);

    test('작게 보이면 확대 배율을 안내한다 (범위 안일 때만)', () {
      final f = fitAt(t, 0.5);
      expect(f.zoomTo(zoom: 1, min: 1, max: 3), 2.0);
      // 기기가 2배까지면 걸어서
      expect(f.zoomTo(zoom: 1, min: 1, max: 1.8), isNull);
      final msg = CoachMessage.of(
        angle: null,
        fit: f,
        ready: false,
        zoom: 1,
        zoomTo: 2,
      )!;
      expect(msg.text, contains('2배로 확대'));
    });

    test('크게 보이면 줌을 줄이되 1배 아래(초광각)로는 내려가지 않는다', () {
      final f = fitAt(t, 2);
      expect(f.action, CoachAction.stepBack);
      expect(f.zoomTo(zoom: 2, min: 0.5, max: 3), 1.0);
      expect(f.zoomTo(zoom: 1, min: 0.5, max: 3), isNull);
    });

    test('크기가 맞으면 줌 안내 없음', () {
      expect(fitAt(t, 1).zoomTo(zoom: 1, min: 1, max: 3), isNull);
      expect(
        CoachMessage.of(angle: null, fit: fitAt(t, 0.5), ready: false)!.text,
        contains('앞으로'),
      );
    });
  });
}
