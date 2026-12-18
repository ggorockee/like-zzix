import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:likezzix/models/preset.dart';
import 'package:likezzix/services/preset_repository.dart';

void main() {
  test('번들 사진: 모두 33점·가이드·사진 포함, sort_order 정렬', () {
    final presets = PresetRepository.parse(
      File(PresetRepository.bundledAsset).readAsStringSync(),
    );
    expect(presets, hasLength(12));
    for (final p in presets) {
      expect(p.landmarks, hasLength(PoseIndex.count), reason: p.id);
      expect(p.title, isNotEmpty);
      expect(p.guide, isNotEmpty, reason: p.id);
      expect(p.referenceAsset, 'assets/presets/reference/${p.id}.jpg');
      expect(File(p.referenceAsset!).existsSync(), isTrue, reason: p.id);
    }
    final orders = presets.map((p) => p.sortOrder).toList();
    expect(orders, [...orders]..sort());
    expect(presets.map((p) => p.id).toSet(), hasLength(presets.length));
  });

  test('랜드마크 수가 33이 아닌 항목은 건너뜀', () {
    final landmarks = List.filled(33, '[0.5,0.5,0.9]').join(',');
    final raw =
        '''
{"items":[
 {"id":"bad","category":"full_body","title":"x","pose":{"landmarks":[[0,0,1]]}},
 {"id":"ok","category":"side","title":"y","aspect_ratio":"4:5","sort_order":1,
  "pose":{"landmarks":[$landmarks]}}
]}''';
    final presets = PresetRepository.parse(raw);
    expect(presets.map((p) => p.id), ['ok']);
    expect(presets.single.aspectRatio, closeTo(0.8, 1e-9));
    expect(presets.single.category, PresetCategory.special);
    expect(presets.single.guide, isEmpty);
  });

  group('관리자에서 사진으로 만든 구도 (composition)', () {
    Map<String, dynamic> doc(Object? composition) => {
      'id': 'cafe-drink',
      'category': 'tab-cafe',
      'title': '카페 음료 컷',
      'aspect_ratio': '1:1',
      'camera': {'pitch_deg': -10},
      'pose': {
        'landmarks': [
          for (var i = 0; i < 33; i++) [0.5, 0.5, 1.0],
        ],
      },
      'composition': composition,
    };

    test('가이드·인물 자리·각도를 읽어 구도로 판정', () {
      final p = Preset.fromJson(
        doc({
          'elements': [
            {'type': 'grid', 'cols': 3, 'rows': 3},
            {
              'type': 'arrow',
              'points': [
                [0.3, 0.48],
                [0.05, 0.48],
              ],
              'label': '시선',
              'role': 'gaze',
            },
          ],
          'subjects': [
            {
              'detect': 'face',
              'anchor': [0.43, 0.48],
              'radius': 0.06,
              'size': [0.1, 0.18],
              'gaze': 'left',
            },
          ],
          'silhouette': [
            [
              [0.4, 0.3],
              [0.6, 0.3],
              [0.6, 0.9],
            ],
          ],
          'scene': 'plain',
          'size_fixed': false,
          'angle': {
            'elevation_min': 6,
            'elevation_max': 14,
            'roll_tolerance': 3,
          },
        }),
      );
      expect(p.isTemplate, isTrue);
      expect(p.template!.subjects, hasLength(1));
      expect(p.template!.elements, hasLength(2));
      expect(p.angle.elevationMin, 6);
      expect(p.angle.elevationMax, 14);
      expect(p.category.id, 'tab-cafe');
      expect(p.hasLandmarks, isTrue);
      // 반전해도 구도가 함께 뒤집힘
      expect(p.flipped.template, isNotNull);
    });

    test('구도 정보가 잘못되면 관절 판정 사진 프리셋으로', () {
      final p = Preset.fromJson(doc({'subjects': []}));
      expect(p.isTemplate, isFalse);
      expect(p.hasLandmarks, isTrue);
      expect(p.angle.elevationMin, closeTo(7, 0.01));
    });

    test('구도 정보가 없으면 지금처럼', () {
      expect(Preset.fromJson(doc(null)).isTemplate, isFalse);
    });
  });
}
