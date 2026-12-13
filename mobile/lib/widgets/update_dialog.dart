import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/app_version.dart';
import '../services/release_note_service.dart';
import '../services/telemetry_service.dart';
import 'release_note_card.dart';

/// 업데이트 안내 (Remote Config 버전 정책 + 안내 카드, 1.1.0+).
///
/// - 강제: 닫을 수 없음. "업데이트 하기"로 스토어에 다녀와도 카드가 남는다.
/// - 선택: "나중에"·닫기를 누르면 같은 최신 버전에 대해 다시 묻지 않는다.
/// - 업데이트 후 첫 실행: "새로워진 점" 한 번. 새 버전 안내를 띄운 실행에서는 띄우지 않는다.
abstract final class UpdatePrompt {
  static const _dismissedKey = 'update_dismissed_version';

  /// 필요하면 카드를 띄운다. 강제 업데이트면 반환되지 않는다(앱 진행 차단).
  /// 업데이트 안내를 띄웠으면 true.
  static Future<bool> showIfNeeded(
    BuildContext context, {
    required UpdatePolicy policy,
    required AppVersion current,
    ReleaseNoteService? notes,
    TelemetryService? telemetry,
    Future<SharedPreferences> Function() prefs = SharedPreferences.getInstance,
    Future<bool> Function(Uri url)? openUrl,
  }) async {
    final requirement = policy.evaluate(current);
    if (requirement == UpdateRequirement.none) return false;
    final forced = requirement == UpdateRequirement.force;
    final store = await prefs();
    final latest = policy.latestVersion.toString();
    if (!forced && store.getString(_dismissedKey) == latest) return false;
    if (!context.mounted) return false;

    final service = notes ?? ReleaseNoteService(currentVersion: current);
    final note = service.beforeUpdate(
      forced ? policy.minVersion : policy.latestVersion,
      forced: forced,
      message: policy.message,
    );
    telemetry?.record(
      forced ? AppEvent.forceUpdateShown : AppEvent.updatePromptShown,
    );
    final open = openUrl ?? _openStore;
    final result = await ReleaseNoteCard.show(
      context,
      note: note,
      type: forced
          ? ReleaseCardType.forceUpdate
          : ReleaseCardType.optionalUpdate,
      onOpenStore: policy.storeUrl.isEmpty
          ? null
          : () async {
              telemetry?.record(AppEvent.updateAccepted);
              return open(Uri.parse(policy.storeUrl));
            },
    );
    if (result != null && result.action != ReleaseCardAction.update) {
      telemetry?.record(AppEvent.updateDismissed);
      await store.setString(_dismissedKey, latest);
    }
    return true;
  }

  /// 업데이트한 뒤 첫 실행에 "새로워진 점"을 한 번 띄운다.
  static Future<void> showWhatsNew(
    BuildContext context, {
    required ReleaseNoteService notes,
    TelemetryService? telemetry,
  }) async {
    final note = await notes.pendingAfterUpdate();
    if (note == null || !context.mounted) return;
    telemetry?.record(AppEvent.whatsNewShown);
    final result = await ReleaseNoteCard.show(
      context,
      note: note,
      type: ReleaseCardType.afterUpdate,
    );
    // 다른 화면 전환으로 사라졌으면 다음 실행에 다시
    if (result != null) await notes.markSeen();
  }

  static Future<bool> _openStore(Uri url) async {
    try {
      return await launchUrl(url, mode: LaunchMode.externalApplication);
    } on Object catch (e) {
      debugPrint('[Update] 스토어 열기 실패: $e');
      return false;
    }
  }
}
