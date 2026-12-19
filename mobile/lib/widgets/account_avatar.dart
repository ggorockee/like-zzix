import 'package:flutter/material.dart';

import '../core/app_theme.dart';
import '../models/account.dart';

/// 로그인한 회원의 이름 첫 글자가 든 원.
class AccountAvatar extends StatelessWidget {
  const AccountAvatar({super.key, required this.me, required this.size});

  final Me me;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: const BoxDecoration(
      color: AppTheme.coral,
      shape: BoxShape.circle,
    ),
    child: Text(
      me.title.characters.first.toUpperCase(),
      // 원 크기가 고정이라 큰 글씨 설정에서도 넘치지 않게 한다
      textScaler: TextScaler.noScaling,
      style: TextStyle(
        fontSize: size * 0.45,
        height: 1,
        fontWeight: FontWeight.w700,
        color: AppTheme.ink,
      ),
    ),
  );
}

/// 카메라 화면의 MY 버튼. 로그인 전에는 빈 사람 아이콘, 로그인하면 내 프로필과 민트 점.
class MyButton extends StatelessWidget {
  const MyButton({super.key, required this.me, required this.onPressed});

  /// 로그인한 회원. 로그인 전이면 null.
  final Me? me;
  final VoidCallback? onPressed;

  static const dotKey = ValueKey('my-signed-in-dot');

  @override
  Widget build(BuildContext context) {
    final me = this.me;
    return IconButton.filled(
      tooltip: me == null ? 'MY, 로그인 전' : 'MY, ${me.title}님 로그인됨',
      iconSize: 26,
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(
        backgroundColor: AppTheme.scrim,
        foregroundColor: AppTheme.white,
        fixedSize: const Size(56, 56),
      ),
      onPressed: onPressed,
      icon: me == null
          ? const Icon(Icons.account_circle_outlined)
          : Stack(
              clipBehavior: Clip.none,
              children: [
                AccountAvatar(me: me, size: 38),
                Positioned(
                  right: -1,
                  bottom: -1,
                  child: Container(
                    key: dotKey,
                    width: 13,
                    height: 13,
                    decoration: BoxDecoration(
                      color: AppTheme.mint,
                      shape: BoxShape.circle,
                      border: Border.all(color: AppTheme.ink, width: 2),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

/// MY 화면의 회원 구분 배지: 스태프 / 일반 회원.
class RoleBadge extends StatelessWidget {
  const RoleBadge({super.key, required this.me});

  final Me me;

  @override
  Widget build(BuildContext context) {
    final color = me.isStaffMember ? AppTheme.mint : AppTheme.whiteMuted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color),
      ),
      child: Text(
        me.roleLabel,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}
