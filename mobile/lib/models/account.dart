import 'package:flutter/foundation.dart';

/// 로그인 방법 (서버 provider 값).
enum LoginMethod {
  google('google', 'Google'),
  apple('apple', 'Apple'),
  kakao('kakao', '카카오'),
  email('email', '이메일');

  const LoginMethod(this.id, this.label);
  final String id;
  final String label;

  static LoginMethod? byId(String id) {
    for (final m in values) {
      if (m.id == id) return m;
    }
    return null;
  }
}

/// 내 정보 (서버 `GET /v1/me`).
@immutable
class Me {
  const Me({
    required this.id,
    required this.email,
    required this.displayName,
    required this.role,
    required this.providers,
    required this.hasPassword,
    required this.adFree,
    required this.adFreeReason,
  });

  factory Me.fromJson(Map<String, dynamic> j) => Me(
    id: (j['id'] as num).toInt(),
    email: j['email'] as String? ?? '',
    displayName: j['display_name'] as String? ?? '',
    role: j['role'] as String? ?? 'member',
    providers: [
      for (final p in (j['providers'] as List? ?? const []))
        ?LoginMethod.byId(p as String),
    ],
    hasPassword: j['has_password'] as bool? ?? false,
    adFree: j['ad_free'] as bool? ?? false,
    adFreeReason: j['ad_free_reason'] as String? ?? '',
  );

  final int id;
  final String email;
  final String displayName;

  /// member, staff
  final String role;
  final List<LoginMethod> providers;
  final bool hasPassword;

  /// 광고 없이 쓰는 회원 (스태프·관리자, 나중에 유료 회원).
  final bool adFree;
  final String adFreeReason;

  bool get isStaff => role == 'staff';

  /// 화면에 스태프로 보일 회원. 관리자 이메일 회원은 등급이 member여도 스태프로 본다.
  bool get isStaffMember => isStaff || adFreeReason == 'admin';

  String get roleLabel => isStaffMember ? '스태프' : '일반 회원';

  /// 로그인 방법 (소셜 연결 + 비밀번호가 있으면 이메일).
  List<LoginMethod> get methods => [
    ...providers,
    if (hasPassword) LoginMethod.email,
  ];

  String get title => displayName.isNotEmpty
      ? displayName
      : (email.isNotEmpty ? email.split('@').first : '회원');
}

/// 코드 확인 뒤 그 이메일의 계정 상태 (서버 `POST /v1/auth/email/verify`).
@immutable
class EmailStatus {
  const EmailStatus({
    required this.exists,
    required this.providers,
    required this.hasPassword,
  });

  factory EmailStatus.fromJson(Map<String, dynamic> j) => EmailStatus(
    exists: j['exists'] as bool? ?? false,
    providers: [
      for (final p in (j['providers'] as List? ?? const []))
        ?LoginMethod.byId(p as String),
    ],
    hasPassword: j['has_password'] as bool? ?? false,
  );

  final bool exists;
  final List<LoginMethod> providers;
  final bool hasPassword;
}

/// 로그인 결과.
@immutable
class LoginResult {
  const LoginResult({
    required this.token,
    required this.me,
    required this.created,
    required this.linked,
  });

  final String token;
  final Me me;
  final bool created;
  final bool linked;

  /// 로그인 직후 카메라 화면에 잠깐 띄우는 인사말.
  String get greeting {
    final hello = '${me.title}님, 반가워요!';
    if (created) return '가입했어요. $hello';
    if (linked) return '기존 계정에 연결했어요. $hello';
    return hello;
  }
}

/// 서버가 돌려준 오류. [message]는 그대로 화면에 보여 줄 한국어.
class AccountException implements Exception {
  const AccountException(this.code, this.message);

  static const network = AccountException(
    'network',
    '서버에 연결하지 못했어요. 인터넷 연결을 확인해 주세요.',
  );

  final String code;
  final String message;

  bool get unauthorized => code == 'unauthorized';

  @override
  String toString() => 'AccountException($code)';
}
