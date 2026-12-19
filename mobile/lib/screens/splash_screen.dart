import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/app_theme.dart';
import '../providers/ad_providers.dart';
import '../providers/api_providers.dart';
import '../providers/app_version_provider.dart';
import '../providers/preset_providers.dart';
import '../services/app_initializer.dart';
import '../services/release_note_service.dart';
import '../services/telemetry_service.dart';
import '../widgets/update_dialog.dart';
import '../widgets/logo_mark.dart';

/// 로딩 화면: 네이티브 스플래시와 같은 배경·로고 위치에서 이어받아 로고가 통통 튄다.
/// 앱 초기화가 끝나고 최소 표시 시간이 지나면 카메라 화면으로 이동.
class SplashScreen extends ConsumerStatefulWidget {
  const SplashScreen({super.key});

  /// 애니메이션이 한두 번은 보이도록 하는 최소 표시 시간
  static const minimumDuration = Duration(milliseconds: 1600);

  /// 초기화가 느려도(오프라인 등) 이 시간 뒤에는 넘어간다. 초기화는 뒤에서 계속됨.
  static const maximumWait = Duration(seconds: 4);

  /// 네이티브 스플래시 이미지(768px @4x)와 같은 크기
  static const logoSize = 192.0;

  @override
  ConsumerState<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends ConsumerState<SplashScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _bounce = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 760),
  )..repeat();

  @override
  void initState() {
    super.initState();
    unawaited(_proceed());
  }

  Future<void> _proceed() async {
    AppBootstrap? bootstrap;
    await Future.wait([
      Future<void>.delayed(SplashScreen.minimumDuration),
      ref
          .read(appInitProvider.future)
          .timeout(SplashScreen.maximumWait)
          .then<void>(
            (b) => bootstrap = b,
            onError: (Object e) => debugPrint('[Splash] 초기화 대기 종료: $e'),
          ),
    ]);
    if (!mounted) return;

    // 프리셋 목록을 미리 받아 둔다 (서버 → 실패 시 번들).
    unawaited(ref.read(presetsProvider.future).then((_) {}, onError: (_) {}));

    final telemetry = ref.read(telemetryProvider);
    if (bootstrap case final b?) {
      final notes = ReleaseNoteService(
        currentVersion: b.currentVersion,
        remoteSource: b.releaseNoteSource,
        afterUpdateEnabled: b.releaseNoteEnabled,
      );
      // 강제 업데이트면 여기서 멈춘다. 카드는 한 번에 하나: 새 버전 안내를 띄웠으면
      // "새로워진 점"은 다음 실행으로
      final prompted = await UpdatePrompt.showIfNeeded(
        context,
        policy: b.updatePolicy,
        current: b.currentVersion,
        notes: notes,
        telemetry: telemetry,
      );
      if (!prompted && mounted) {
        await UpdatePrompt.showWhatsNew(
          context,
          notes: notes,
          telemetry: telemetry,
        );
      }
    }
    telemetry?.record(AppEvent.appOpen);
    if (mounted) context.go('/');
  }

  @override
  void dispose() {
    _bounce.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final version = ref.watch(appVersionProvider).value;
    return Scaffold(
      backgroundColor: AppTheme.coral,
      body: Stack(
        children: [
          Center(child: BouncingLogo(animation: _bounce)),
          Align(
            alignment: const Alignment(0, 0.42),
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: const Duration(milliseconds: 600),
              builder: (context, t, child) => Opacity(
                opacity: t,
                child: Transform.translate(
                  offset: Offset(0, 12 * (1 - t)),
                  child: child,
                ),
              ),
              child: const Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '라익찍스',
                    style: TextStyle(
                      color: AppTheme.white,
                      fontSize: 30,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1,
                    ),
                  ),
                  SizedBox(height: 6),
                  Text(
                    '딱 이대로 찍어주는 완벽 구도 카메라',
                    // 코랄 위 작은 글자는 흰색 대비가 부족해 ink 사용
                    style: TextStyle(color: AppTheme.ink, fontSize: 14),
                  ),
                ],
              ),
            ),
          ),
          if (version != null)
            SafeArea(
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 24),
                  child: Text(
                    '버전 $version',
                    style: const TextStyle(color: AppTheme.ink, fontSize: 13),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 바닥에 닿을 때 찌그러지고(squash) 올라갈 때 늘어나는(stretch) 통통 튀는 로고.
class BouncingLogo extends StatelessWidget {
  const BouncingLogo({
    super.key,
    required this.animation,
    this.size = SplashScreen.logoSize,
    this.jumpHeight = 70,
  });

  final Animation<double> animation;
  final double size;
  final double jumpHeight;

  /// t(0~1) → 높이(0~1). 포물선이라 꼭대기에서 느려지고 바닥에서 빨라짐.
  static double heightAt(double t) => 1 - math.pow(2 * t - 1, 2).toDouble();

  /// 바닥 근처에서 찌그러짐 정도 (0~1)
  static double squashAt(double t) {
    final h = heightAt(t);
    return h < 0.15 ? (0.15 - h) / 0.15 : 0;
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: animation,
      builder: (context, child) {
        final t = animation.value;
        final h = heightAt(t);
        final squash = squashAt(t);
        final stretch = h > 0.15 && h < 0.7 ? 0.05 : 0.0;
        return SizedBox(
          width: size,
          height: size,
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              // 그림자: 높이 올라갈수록 작고 옅게
              Positioned(
                bottom: size * 0.12 - 10,
                child: Container(
                  width: size * 0.55 * (1 - 0.45 * h),
                  height: 12,
                  decoration: BoxDecoration(
                    color: AppTheme.ink.withValues(alpha: 0.2 * (1 - 0.6 * h)),
                    borderRadius: const BorderRadius.all(
                      Radius.elliptical(100, 12),
                    ),
                  ),
                ),
              ),
              Transform.translate(
                offset: Offset(0, -jumpHeight * h),
                child: Transform(
                  alignment: Alignment.bottomCenter,
                  transform: Matrix4.diagonal3Values(
                    1 + 0.14 * squash - stretch,
                    1 - 0.18 * squash + stretch,
                    1,
                  ),
                  child: child,
                ),
              ),
            ],
          ),
        );
      },
      child: const LogoMark(
        size: SplashScreen.logoSize,
        background: LogoBackground.none,
      ),
    );
  }
}
