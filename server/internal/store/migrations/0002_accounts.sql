-- 앱 회원 (2026-12-13). 이메일은 확인된 것만 저장한다 (Google·Apple·카카오가 확인했거나 인증 코드로 확인).
-- 그래서 같은 이메일이면 같은 사람으로 보고 한 계정에 연결한다.
CREATE TABLE users (
    id            bigserial PRIMARY KEY,
    email         text,
    display_name  text        NOT NULL DEFAULT '',
    role          text        NOT NULL DEFAULT 'member' CHECK (role IN ('member', 'staff')),
    password_hash text,
    created_at    timestamptz NOT NULL DEFAULT now(),
    last_login_at timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX users_email_unique ON users (lower(email)) WHERE email IS NOT NULL;

-- 소셜 로그인 연결 (한 계정에 여러 개)
CREATE TABLE user_identities (
    provider   text        NOT NULL CHECK (provider IN ('google', 'apple', 'kakao')),
    subject    text        NOT NULL,
    user_id    bigint      NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    email      text        NOT NULL DEFAULT '',
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (provider, subject)
);

CREATE INDEX user_identities_user ON user_identities (user_id);

-- 앱 로그인 세션 (토큰 원문은 저장하지 않고 SHA-256만)
CREATE TABLE user_sessions (
    token_hash bytea PRIMARY KEY,
    user_id    bigint      NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    expires_at timestamptz NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX user_sessions_user ON user_sessions (user_id);
CREATE INDEX user_sessions_expires ON user_sessions (expires_at);

-- 이메일 인증 코드 (코드 원문은 저장하지 않음)
CREATE TABLE email_codes (
    email      text        NOT NULL,
    purpose    text        NOT NULL CHECK (purpose IN ('verify')),
    code_hash  bytea       NOT NULL,
    attempts   integer     NOT NULL DEFAULT 0,
    expires_at timestamptz NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (email, purpose)
);
