import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/app_version.dart';
import '../models/release_note.dart';

/// 업데이트 안내 내용과 "언제 보여줄지"를 정한다. 화면은 다루지 않는다.
/// 세 앱 공통 표준: infra `claudedocs/2-앱-운영/2.2-업데이트-안내-카드-표준.md`
class ReleaseNoteService {
  ReleaseNoteService({
    required this.currentVersion,
    this.remoteSource = '',
    this.afterUpdateEnabled = true,
    Future<String> Function()? loadBundled,
  }) : _loadBundled = loadBundled ?? (() => rootBundle.loadString(assetPath));

  static const String assetPath = 'assets/release_notes.json';
  static const String seenVersionKey = 'release_note_seen_version';

  final AppVersion currentVersion;

  /// Remote Config `release_note` (JSON). 비면 앱에 든 안내·기본 문구
  final String remoteSource;

  /// Remote Config `release_note_enabled`
  final bool afterUpdateEnabled;
  final Future<String> Function() _loadBundled;

  /// 앱 시작 때 다른 값을 저장하기 **전에** 호출한다.
  /// 저장값이 하나도 없으면 새로 설치한 것으로 보고 이 버전을 본 것으로 기록한다
  /// (1.0.0 사용자는 광고 횟수·업데이트 건너뜀 등 값이 남아 있어 "새로워진 점"을 본다).
  static Future<void> recordFirstInstall(AppVersion current) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getKeys().isEmpty) {
      await prefs.setString(seenVersionKey, current.toString());
    }
  }

  /// 업데이트한 뒤 보여줄 안내. 없으면 null.
  /// `release_note_enabled`가 꺼져 있으면 띄우지 않고 본 것으로 기록하지도 않는다.
  Future<ReleaseNote?> pendingAfterUpdate() async {
    // 버전을 못 읽었으면(초기화 실패) 비교할 수 없다
    if (!afterUpdateEnabled || currentVersion == AppVersion.zero) return null;
    final prefs = await SharedPreferences.getInstance();
    final seen = prefs.getString(seenVersionKey);
    if (seen != null && !(AppVersion.parse(seen) < currentVersion)) return null;
    final version = currentVersion.toString();
    return remoteNote(version) ?? await bundledNote(version);
  }

  Future<void> markSeen() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(seenVersionKey, currentVersion.toString());
  }

  ReleaseNote? remoteNote(String version) =>
      _matching(ReleaseNote.tryParse(remoteSource), version);

  Future<ReleaseNote?> bundledNote(String version) async {
    try {
      return _matching(ReleaseNote.tryParse(await _loadBundled()), version);
    } on Object catch (e) {
      debugPrint('[ReleaseNote] 앱에 든 안내를 읽지 못함: $e');
      return null;
    }
  }

  /// 업데이트하기 전 안내. 새 버전용 원격 안내가 없으면 한 장짜리 기본 안내.
  ReleaseNote beforeUpdate(
    AppVersion latest, {
    required bool forced,
    String message = '',
  }) =>
      remoteNote(latest.toString()) ??
      ReleaseNote(
        version: latest.toString(),
        pages: [
          ReleaseNotePage(
            title: forced ? '업데이트가 필요해요' : '새 버전이 있어요',
            body: message.isNotEmpty
                ? message
                : forced
                ? '더 안정적인 촬영을 위해 최신 버전으로 업데이트해 주세요.'
                : '새 버전($latest)이 나왔어요. 지금 업데이트해 보세요.',
            icon: 'update',
          ),
        ],
      );

  static ReleaseNote? _matching(ReleaseNote? note, String version) =>
      note != null && note.version == version && note.pages.isNotEmpty
      ? note
      : null;
}
