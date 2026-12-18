import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:likezzix/models/preset.dart';
import 'package:likezzix/providers/preset_providers.dart';
import 'package:likezzix/services/preset_repository.dart';
import 'package:likezzix/widgets/composition_card.dart';
import 'package:likezzix/widgets/native_ad_tile.dart';
import 'package:likezzix/widgets/preset_bottom_sheet.dart';

void main() {
  final presets = [
    ...PresetRepository.parseTemplates(
      File(PresetRepository.templatesAsset).readAsStringSync(),
    ),
    ...PresetRepository.parse(
      File(PresetRepository.bundledAsset).readAsStringSync(),
    ),
  ];
  List<Preset> of(PresetCategory c) => [
    for (final p in presets)
      if (p.category == c) p,
  ];

  Future<ProviderContainer> pumpSheet(
    WidgetTester tester, {
    PresetCatalog? catalog,
  }) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      overrides: [
        presetCatalogProvider.overrideWith(
          (ref) async =>
              catalog ?? PresetCatalog(PresetCategory.values, presets),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showPresetBottomSheet(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return container;
  }

  Finder card(String id) => find.byKey(ValueKey(id));

  testWidgets('4개 탭, 카드마다 [도식 | 예시], 광고 플래그 OFF면 광고 없음', (tester) async {
    await pumpSheet(tester);
    for (final c in PresetCategory.values) {
      expect(find.text(c.label), findsOneWidget);
    }
    final cards = find.byType(CompositionCard);
    expect(cards, findsWidgets);
    expect(
      find.descendant(
        of: cards.first,
        matching: find.byType(CompositionDiagram),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: cards.first,
        matching: find.byType(CompositionExample),
      ),
      findsOneWidget,
    );
    expect(find.byType(NativeAdTile), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('탭을 바꾸면 그 카테고리만', (tester) async {
    await pumpSheet(tester);
    for (final c in PresetCategory.values) {
      await tester.tap(find.text(c.label));
      await tester.pumpAndSettle();
      final shown = tester
          .widgetList<CompositionCard>(find.byType(CompositionCard))
          .map((w) => w.preset.id);
      expect(of(c).map((p) => p.id), containsAll(shown));
      expect(shown, isNotEmpty);
    }
  });

  testWidgets('고르면 선택되고 닫힘, 다시 열면 그 탭부터, 다시 고르면 해제', (tester) async {
    final container = await pumpSheet(tester);
    await tester.tap(find.text('특수/2인'));
    await tester.pumpAndSettle();
    await tester.tap(card('cmp-two-height'));
    await tester.pumpAndSettle();
    expect(container.read(selectedPresetProvider)?.id, 'cmp-two-height');
    expect(find.byType(PresetBottomSheet), findsNothing);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(card('cmp-two-height'), findsOneWidget);
    await tester.tap(card('cmp-two-height'));
    await tester.pumpAndSettle();
    expect(container.read(selectedPresetProvider), isNull);
  });

  testWidgets('큰 글자에서도 카드가 넘치지 않음', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpSheet(tester);
    expect(tester.takeException(), isNull);
  });

  group('관리자에서 만든 탭 (서버 categories)', () {
    // 서버 응답 모양: 기본 탭 이름 변경 + 새 탭 2개, 앱 내장 구도 하나를 새 탭으로 옮김
    const tabsJson = [
      {'id': 'full_body', 'name': '인물'},
      {'id': 'cafe', 'name': '배경/여행'},
      {'id': 'look_back', 'name': '포즈/느낌'},
      {'id': 'side', 'name': '특수/2인'},
      {'id': 'tab-cafe', 'name': '카페'},
      {'id': 'tab-beach', 'name': '바다'},
    ];
    final tabs = parseCategories(tabsJson);

    test('기본 탭은 옛 id로도 찾고, 새 탭은 그대로', () {
      expect(tabs.length, 6);
      expect(tabs.first, PresetCategory.basic);
      expect(tabs.first.label, '인물');
      expect(tabs.first.matches('basic'), isTrue);
      expect(tabs[4].id, 'tab-cafe');
      expect(parseCategories(null), PresetCategory.values);
      expect(parseCategories('잘못됨'), PresetCategory.values);
    });

    testWidgets('새 탭이 보이고 그 탭의 구도만, 모르는 탭은 첫 탭에', (tester) async {
      final moved = presets.firstWhere((p) => p.id == 'cmp-center');
      final cafePreset = moved.withContent(
        Preset.fromJson({
          'id': 'cmp-center',
          'category': 'tab-cafe',
          'title': '카페 가운데',
          'pose': {
            'landmarks': [
              for (var i = 0; i < 33; i++) [0.5, 0.5, 1.0],
            ],
          },
        }),
      );
      final orphan = Preset.fromJson({
        'id': 'orphan',
        'category': 'tab-deleted',
        'title': '지운 탭',
        'pose': {
          'landmarks': [
            for (var i = 0; i < 33; i++) [0.5, 0.5, 1.0],
          ],
        },
      });
      // 목록이 길면 아래 카드는 그려지지 않으므로 맨 앞에 둔다
      final list = [
        orphan,
        for (final p in presets)
          if (p.id != 'cmp-center') p,
        cafePreset,
      ];
      await pumpSheet(tester, catalog: PresetCatalog(tabs, list));
      expect(find.text('인물'), findsOneWidget);
      // 탭이 많으면 가로로 밀어서 본다
      await tester.drag(find.text('특수/2인'), const Offset(-400, 0));
      await tester.pumpAndSettle();
      await tester.tap(find.text('카페'));
      await tester.pumpAndSettle();
      final shown = tester
          .widgetList<CompositionCard>(find.byType(CompositionCard))
          .map((w) => w.preset.id)
          .toList();
      expect(shown, ['cmp-center']);

      await tester.drag(find.text('카페'), const Offset(600, 0));
      await tester.pumpAndSettle();
      await tester.tap(find.text('인물'));
      await tester.pumpAndSettle();
      expect(card('orphan'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
