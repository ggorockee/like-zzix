import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:likezzix/models/app_version.dart';
import 'package:likezzix/models/release_note.dart';
import 'package:likezzix/services/release_note_service.dart';
import 'package:likezzix/widgets/release_note_card.dart';
import 'package:likezzix/widgets/update_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final bundled = File(ReleaseNoteService.assetPath).readAsStringSync();
  final appVersion = AppVersion.parse(
    RegExp(
      r'^version:\s*(\S+)',
      multiLine: true,
    ).firstMatch(File('pubspec.yaml').readAsStringSync())!.group(1)!,
  );

  ReleaseNoteService service(String current, {String remote = ''}) =>
      ReleaseNoteService(
        currentVersion: AppVersion.parse(current),
        remoteSource: remote,
        loadBundled: () async => bundled,
      );

  test('앱에 든 안내는 앱 버전과 같고 1~3장, 그림은 실제 파일', () {
    final note = ReleaseNote.tryParse(bundled)!;
    expect(note.version, appVersion.toString());
    expect(note.pages.length, inInclusiveRange(1, ReleaseNote.maxPages));
    for (final p in note.pages) {
      if (p.image case final image? when image.startsWith('assets/')) {
        expect(File(image).existsSync(), isTrue, reason: image);
      }
    }
  });

  test('형식: 제목 없는 장은 버리고 3장까지, 그림은 assets/·https만', () {
    final note = ReleaseNote.tryParse(
      jsonEncode({
        'version': '1.2.0',
        'pages': [
          {'title': 'a', 'image': 'http://x'},
          {'body': '제목 없음'},
          {'title': 'b', 'image': 'assets/x.png'},
          {'title': 'c'},
          {'title': 'd'},
        ],
      }),
    )!;
    expect(note.pages.map((p) => p.title), ['a', 'b', 'c']);
    expect(note.pages.first.image, isNull);
    expect(note.pages[1].image, 'assets/x.png');
    expect(ReleaseNote.tryParse('not json'), isNull);
  });

  group('새로워진 점', () {
    test('새 설치는 띄우지 않음, 이전 사용자는 한 번', () async {
      SharedPreferences.setMockInitialValues({});
      await ReleaseNoteService.recordFirstInstall(appVersion);
      expect(await service(appVersion.toString()).pendingAfterUpdate(), isNull);

      SharedPreferences.setMockInitialValues({'ad_save_count': 2});
      await ReleaseNoteService.recordFirstInstall(appVersion);
      final s = service(appVersion.toString());
      expect(await s.pendingAfterUpdate(), isNotNull);
      await s.markSeen();
      expect(await s.pendingAfterUpdate(), isNull);
    });

    test('Remote Config 안내가 버전이 맞으면 우선, 끄면 없음', () async {
      SharedPreferences.setMockInitialValues({'x': 1});
      final remote = jsonEncode({
        'version': appVersion.toString(),
        'pages': [
          {'title': '원격'},
        ],
      });
      final note = await service(
        appVersion.toString(),
        remote: remote,
      ).pendingAfterUpdate();
      expect(note!.pages.single.title, '원격');
      final off = ReleaseNoteService(
        currentVersion: appVersion,
        afterUpdateEnabled: false,
        loadBundled: () async => bundled,
      );
      expect(await off.pendingAfterUpdate(), isNull);
    });
  });

  testWidgets('업데이트 전 카드: 기본 문구, 업데이트 하기 → 스토어', (tester) async {
    SharedPreferences.setMockInitialValues({});
    Uri? opened;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => UpdatePrompt.showIfNeeded(
              context,
              policy: UpdatePolicy(
                minVersion: AppVersion.zero,
                latestVersion: AppVersion.parse('9.0.0'),
                storeUrl: 'https://example.com/store',
              ),
              current: AppVersion.parse('1.1.0'),
              openUrl: (u) async {
                opened = u;
                return true;
              },
            ),
            child: const Text('start'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('start'));
    await tester.pumpAndSettle();
    expect(find.text('새 버전 v9.0.0'), findsOneWidget);
    await tester.tap(find.text('업데이트 하기'));
    await tester.pumpAndSettle();
    expect(opened.toString(), 'https://example.com/store');
    expect(find.byType(ReleaseNoteCard), findsNothing);
  });
}
