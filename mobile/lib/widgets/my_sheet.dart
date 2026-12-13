import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/app_theme.dart';
import '../models/account.dart';
import '../providers/account_providers.dart';
import '../services/social_login.dart';

/// MY(내 정보): 로그인·가입, 내 정보, 광고 없음 상태, 로그아웃·탈퇴.
Future<void> showMySheet(BuildContext context) => showModalBottomSheet<void>(
  context: context,
  backgroundColor: AppTheme.ink,
  isScrollControlled: true,
  builder: (context) => const MySheet(),
);

/// 서버에서 켜졌고 이 빌드에서도 쓸 수 있는 로그인 방법.
final loginMethodsProvider = FutureProvider<Set<LoginMethod>>((ref) async {
  final local = {...SocialLogin.available, LoginMethod.email};
  final api = ref.watch(accountApiProvider);
  if (api == null) return const {};
  try {
    final server = (await api.config()).methods;
    return local.intersection(server);
  } on AccountException {
    return local;
  }
});

/// 이메일 흐름 단계
enum _Step { menu, emailLogin, emailCode, emailBranch }

class MySheet extends ConsumerStatefulWidget {
  const MySheet({super.key});

  @override
  ConsumerState<MySheet> createState() => _MySheetState();
}

class _MySheetState extends ConsumerState<MySheet> {
  _Step _step = _Step.menu;
  bool _busy = false;
  String? _error;
  String? _notice;

  final _email = TextEditingController();
  final _password = TextEditingController();
  final _code = TextEditingController();
  final _name = TextEditingController();
  bool _codeSent = false;
  EmailStatus? _status;

  @override
  void initState() {
    super.initState();
    // 관리자가 등급(스태프)을 바꿨을 수 있으므로 열 때마다 다시 확인
    Future.microtask(() => ref.read(accountProvider.notifier).refresh());
  }

  @override
  void dispose() {
    for (final c in [_email, _password, _code, _name]) {
      c.dispose();
    }
    super.dispose();
  }

  void _go(_Step step) => setState(() {
    _step = step;
    _error = null;
  });

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on AccountException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on Object catch (e) {
      debugPrint('[MY] 실패: $e');
      if (mounted) setState(() => _error = '로그인하지 못했어요. 잠시 후 다시 시도해 주세요.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _loggedIn(LoginResult? r) {
    if (r == null || !mounted) return;
    setState(() {
      _step = _Step.menu;
      _password.clear();
      _code.clear();
      _notice = r.created
          ? '가입했어요. 반가워요!'
          : r.linked
          ? '같은 이메일의 기존 계정에 연결했어요.'
          : null;
    });
  }

  Future<void> _social(LoginMethod m) => _run(
    () async =>
        _loggedIn(await ref.read(accountProvider.notifier).socialLogin(m)),
  );

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(accountProvider);
    final body = switch (_step) {
      _Step.menu when account.loading && account.me == null => const Padding(
        padding: EdgeInsets.all(48),
        child: Center(child: CircularProgressIndicator()),
      ),
      _Step.menu when account.me != null => _profile(account.me!),
      _Step.menu => _menu(),
      _Step.emailLogin => _emailLogin(),
      _Step.emailCode => _emailCode(),
      _Step.emailBranch => _emailBranch(),
    };
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  if (_step != _Step.menu)
                    IconButton(
                      tooltip: '뒤로',
                      onPressed: _busy
                          ? null
                          : () => _go(
                              _step == _Step.emailBranch
                                  ? _Step.emailCode
                                  : _Step.menu,
                            ),
                      icon: const Icon(Icons.arrow_back),
                    ),
                  Expanded(
                    child: Text(
                      'MY',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_notice != null) _Banner(_notice!, color: AppTheme.mint),
              body,
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: const TextStyle(color: AppTheme.coral)),
              ],
              if (_busy) ...[
                const SizedBox(height: 12),
                const LinearProgressIndicator(),
              ],
            ],
          ),
        ),
      ),
    );
  }

  // ── 로그인 전 ─────────────────────────────────────────────

  Widget _menu() {
    final methods = ref.watch(loginMethodsProvider).value ?? const {};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          '로그인하지 않아도 모든 촬영 기능을 쓸 수 있어요.\n로그인하면 나중에 계정별 혜택을 받을 수 있어요.',
          style: TextStyle(color: AppTheme.whiteMuted),
        ),
        const SizedBox(height: 16),
        for (final m in [
          LoginMethod.apple,
          LoginMethod.google,
          LoginMethod.kakao,
        ])
          if (methods.contains(m))
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _LoginButton(
                method: m,
                onPressed: _busy ? null : () => _social(m),
              ),
            ),
        if (methods.contains(LoginMethod.email))
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _go(_Step.emailLogin),
            icon: const Icon(Icons.mail_outline),
            label: const Text('이메일로 계속하기'),
          ),
        if (methods.isEmpty)
          const Text(
            '지금은 로그인할 수 없어요.',
            style: TextStyle(color: AppTheme.whiteMuted),
          ),
      ],
    );
  }

  Widget _emailLogin() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _field(_email, '이메일', keyboard: TextInputType.emailAddress),
      _field(_password, '비밀번호', obscure: true),
      const SizedBox(height: 8),
      FilledButton(
        onPressed: _busy
            ? null
            : () => _run(
                () async => _loggedIn(
                  await ref
                      .read(accountProvider.notifier)
                      .passwordLogin(_email.text.trim(), _password.text),
                ),
              ),
        child: const Text('로그인'),
      ),
      const SizedBox(height: 8),
      TextButton(
        onPressed: _busy ? null : () => _startCode(),
        child: const Text('처음이에요 · 이메일로 가입'),
      ),
      TextButton(
        onPressed: _busy ? null : () => _startCode(),
        child: const Text('비밀번호 설정 / 찾기'),
      ),
    ],
  );

  void _startCode([String? email]) {
    if (email != null) _email.text = email;
    _codeSent = false;
    _code.clear();
    _go(_Step.emailCode);
  }

  Widget _emailCode() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text(
        '이메일로 6자리 코드를 보내요. 이메일 주인인지 확인한 뒤에 가입하거나 비밀번호를 정할 수 있어요.',
        style: TextStyle(color: AppTheme.whiteMuted),
      ),
      const SizedBox(height: 12),
      _field(
        _email,
        '이메일',
        keyboard: TextInputType.emailAddress,
        enabled: !_codeSent,
      ),
      if (!_codeSent)
        FilledButton(
          onPressed: _busy
              ? null
              : () => _run(() async {
                  await ref
                      .read(accountProvider.notifier)
                      .sendCode(_email.text.trim());
                  if (mounted) setState(() => _codeSent = true);
                }),
          child: const Text('인증 코드 받기'),
        )
      else ...[
        _field(_code, '인증 코드 6자리', keyboard: TextInputType.number),
        FilledButton(
          onPressed: _busy
              ? null
              : () => _run(() async {
                  final st = await ref
                      .read(accountProvider.notifier)
                      .verifyCode(_email.text.trim(), _code.text.trim());
                  if (!mounted) return;
                  setState(() => _status = st);
                  _go(_Step.emailBranch);
                }),
          child: const Text('확인'),
        ),
        TextButton(
          onPressed: _busy ? null : () => setState(() => _codeSent = false),
          child: const Text('코드 다시 받기 · 이메일 바꾸기'),
        ),
        const Text(
          '메일이 안 보이면 스팸함을 확인해 주세요. 코드는 10분 동안 쓸 수 있어요.',
          style: TextStyle(fontSize: 12, color: AppTheme.whiteMuted),
        ),
      ],
    ],
  );

  Widget _emailBranch() {
    final st = _status!;
    final socials = st.providers.map((p) => p.label).join('·');
    final (String title, String desc, String action) = switch (st) {
      EmailStatus(exists: false) => (
        '새 계정 만들기',
        '이 이메일로 처음 가입해요. 비밀번호를 정해 주세요.',
        '가입하기',
      ),
      EmailStatus(hasPassword: true) => (
        '이미 가입된 이메일이에요',
        '새 비밀번호를 정하면 바꾸고 바로 로그인해요.',
        '비밀번호 바꾸고 로그인',
      ),
      _ => (
        '이미 $socials로 가입된 이메일이에요',
        '같은 이메일은 하나의 계정이에요. $socials 버튼으로 로그인하거나, 이 계정에 비밀번호를 추가해 이메일로도 로그인할 수 있어요.',
        '비밀번호 추가하고 로그인',
      ),
    };
    final methods = ref.watch(loginMethodsProvider).value ?? const {};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 6),
        Text(desc, style: const TextStyle(color: AppTheme.whiteMuted)),
        const SizedBox(height: 12),
        if (!st.hasPassword)
          for (final m in st.providers)
            if (methods.contains(m))
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: _LoginButton(
                  method: m,
                  onPressed: _busy ? null : () => _social(m),
                ),
              ),
        if (!st.exists) _field(_name, '이름 또는 별명 (선택)'),
        _field(_password, '비밀번호 (8자 이상)', obscure: true),
        FilledButton(
          onPressed: _busy
              ? null
              : () => _run(
                  () async => _loggedIn(
                    await ref
                        .read(accountProvider.notifier)
                        .completeEmail(
                          _email.text.trim(),
                          _code.text.trim(),
                          _password.text,
                          displayName: _name.text.trim().isEmpty
                              ? null
                              : _name.text.trim(),
                        ),
                  ),
                ),
          child: Text(action),
        ),
      ],
    );
  }

  // ── 로그인 후 ─────────────────────────────────────────────

  Widget _profile(Me me) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          CircleAvatar(
            radius: 26,
            backgroundColor: AppTheme.coral,
            child: Text(
              me.title.characters.first.toUpperCase(),
              style: const TextStyle(fontSize: 22, color: AppTheme.white),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        me.title,
                        style: Theme.of(context).textTheme.titleMedium,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (me.isStaff) ...[
                      const SizedBox(width: 8),
                      const _Tag('스태프', color: AppTheme.amber),
                    ],
                  ],
                ),
                Text(
                  me.email.isEmpty ? '이메일 없음' : me.email,
                  style: const TextStyle(color: AppTheme.whiteMuted),
                ),
              ],
            ),
          ),
        ],
      ),
      const SizedBox(height: 16),
      if (me.adFree)
        _Banner(me.adFreeLabel, color: AppTheme.mint)
      else
        const _Banner('광고가 보이는 일반 회원이에요.', color: AppTheme.whiteFaint),
      const SizedBox(height: 8),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.link, color: AppTheme.whiteMuted),
        title: const Text('로그인 방법'),
        subtitle: Text(
          me.methods.isEmpty ? '-' : me.methods.map((m) => m.label).join(', '),
          style: const TextStyle(color: AppTheme.whiteMuted),
        ),
      ),
      if (!me.hasPassword && me.email.isNotEmpty)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.password, color: AppTheme.whiteMuted),
          title: const Text('이메일 로그인 추가'),
          subtitle: const Text(
            '비밀번호를 정하면 이메일로도 로그인할 수 있어요',
            style: TextStyle(color: AppTheme.whiteMuted),
          ),
          trailing: const Icon(Icons.chevron_right, color: AppTheme.whiteFaint),
          onTap: _busy ? null : () => _startCode(me.email),
        ),
      const SizedBox(height: 8),
      OutlinedButton(
        onPressed: _busy
            ? null
            : () => _run(() async {
                await ref.read(accountProvider.notifier).logout();
                if (mounted) setState(() => _notice = '로그아웃했어요.');
              }),
        child: const Text('로그아웃'),
      ),
      const SizedBox(height: 4),
      TextButton(
        onPressed: _busy ? null : () => _confirmDelete(me),
        child: const Text(
          '회원 탈퇴',
          style: TextStyle(color: AppTheme.whiteMuted),
        ),
      ),
    ],
  );

  Future<void> _confirmDelete(Me me) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('회원 탈퇴'),
        content: const Text(
          '계정과 로그인 연결이 바로 삭제되고 되돌릴 수 없어요. 촬영한 사진은 기기에 그대로 남아요.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('취소'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('탈퇴', style: TextStyle(color: AppTheme.coral)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _run(() async {
      await ref.read(accountProvider.notifier).deleteAccount();
      if (mounted) setState(() => _notice = '탈퇴했어요. 그동안 고마웠어요.');
    });
  }

  Widget _field(
    TextEditingController c,
    String label, {
    bool obscure = false,
    bool enabled = true,
    TextInputType? keyboard,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextField(
      controller: c,
      obscureText: obscure,
      enabled: enabled && !_busy,
      keyboardType: keyboard,
      autocorrect: false,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
      ),
    ),
  );
}

class _LoginButton extends StatelessWidget {
  const _LoginButton({required this.method, required this.onPressed});

  final LoginMethod method;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    // 각 회사 안내에 맞춘 색: Apple 흰 바탕 검정 글자, 카카오 노랑, Google 흰 바탕
    final (Color bg, Color fg, IconData icon) = switch (method) {
      LoginMethod.apple => (AppTheme.white, AppTheme.ink, Icons.apple),
      LoginMethod.kakao => (
        AppTheme.kakaoYellow,
        AppTheme.kakaoLabel,
        Icons.chat_bubble,
      ),
      _ => (AppTheme.white, AppTheme.ink, Icons.g_mobiledata),
    };
    return FilledButton.icon(
      style: FilledButton.styleFrom(
        backgroundColor: bg,
        foregroundColor: fg,
        minimumSize: const Size.fromHeight(48),
      ),
      onPressed: onPressed,
      icon: Icon(icon),
      label: Text('${method.label}로 계속하기'),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner(this.text, {required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 8),
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.16),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: color.withValues(alpha: 0.5)),
    ),
    child: Text(text),
  );
}

class _Tag extends StatelessWidget {
  const _Tag(this.text, {required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(8),
    ),
    child: Text(
      text,
      style: const TextStyle(fontSize: 12, color: AppTheme.ink),
    ),
  );
}
