package store

import (
	"context"
	"errors"
	"testing"
	"time"
)

func TestMemoryAccounts(t *testing.T) { runAccountsContract(t, NewMemory()) }

// runAccountsContract is shared by Memory and Postgres (store_test.go).
func runAccountsContract(t *testing.T, s Accounts) {
	t.Helper()
	ctx := context.Background()

	google := &Identity{Provider: ProviderGoogle, Subject: "g-1", Email: "A@Example.com"}
	u, err := s.CreateUser(ctx, User{Email: "A@Example.com", DisplayName: "에이"}, google)
	if err != nil || u.ID == 0 || u.Email != "a@example.com" || u.Role != RoleMember {
		t.Fatalf("create: %+v %v", u, err)
	}
	// 같은 이메일(대소문자 무시)·같은 소셜 계정은 중복
	if _, err := s.CreateUser(ctx, User{Email: "a@EXAMPLE.com"}, nil); !errors.Is(err, ErrExists) {
		t.Fatalf("dup email: %v", err)
	}
	if _, err := s.CreateUser(ctx, User{}, google); !errors.Is(err, ErrExists) {
		t.Fatalf("dup identity: %v", err)
	}
	if got, err := s.GetUserByEmail(ctx, "a@example.COM"); err != nil || got.ID != u.ID {
		t.Fatalf("by email: %+v %v", got, err)
	}
	if got, err := s.GetUserByIdentity(ctx, ProviderGoogle, "g-1"); err != nil || got.ID != u.ID {
		t.Fatalf("by identity: %+v %v", got, err)
	}
	if _, err := s.GetUserByIdentity(ctx, ProviderKakao, "g-1"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("other provider: %v", err)
	}

	// 연결 추가·비밀번호·역할
	if err := s.AddIdentity(ctx, u.ID, Identity{Provider: ProviderKakao, Subject: "k-1"}); err != nil {
		t.Fatal(err)
	}
	if err := s.AddIdentity(ctx, u.ID, Identity{Provider: ProviderKakao, Subject: "k-1"}); !errors.Is(err, ErrExists) {
		t.Fatalf("dup add: %v", err)
	}
	ids, _ := s.ListIdentities(ctx, u.ID)
	if len(ids) != 2 || ids[0].Provider != ProviderGoogle {
		t.Fatalf("identities: %+v", ids)
	}
	if err := s.SetPassword(ctx, u.ID, "hash"); err != nil {
		t.Fatal(err)
	}
	if err := s.SetRole(ctx, u.ID, RoleStaff); err != nil {
		t.Fatal(err)
	}
	if got, _ := s.GetUser(ctx, u.ID); got.PasswordHash != "hash" || got.Role != RoleStaff {
		t.Fatalf("updated: %+v", got)
	}
	// 이메일 없는 계정(카카오 이메일 미동의)도 여러 개 가능
	k1, err := s.CreateUser(ctx, User{DisplayName: "카카오1"}, &Identity{Provider: ProviderKakao, Subject: "k-2"})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.CreateUser(ctx, User{}, &Identity{Provider: ProviderKakao, Subject: "k-3"}); err != nil {
		t.Fatal(err)
	}
	list, _ := s.ListUsers(ctx, "example", 10)
	if len(list) != 1 || !list[0].HasPassword || len(list[0].Providers) != 2 {
		t.Fatalf("list: %+v", list)
	}
	if all, _ := s.ListUsers(ctx, "", 2); len(all) != 2 {
		t.Fatalf("limit: %d", len(all))
	}
	if n, _ := s.CountUsers(ctx); n[RoleStaff] != 1 || n[RoleMember] != 2 {
		t.Fatalf("count: %v", n)
	}

	// 세션
	now := time.Now()
	if err := s.CreateUserSession(ctx, []byte("t1"), UserSession{UserID: u.ID, ExpiresAt: now.Add(time.Hour)}); err != nil {
		t.Fatal(err)
	}
	if err := s.CreateUserSession(ctx, []byte("t2"), UserSession{UserID: k1.ID, ExpiresAt: now.Add(-time.Hour)}); err != nil {
		t.Fatal(err)
	}
	if n, _ := s.DeleteExpiredUserSessions(ctx, now); n != 1 {
		t.Fatalf("expired: %d", n)
	}
	if err := s.ExtendUserSession(ctx, []byte("t1"), now.Add(2*time.Hour)); err != nil {
		t.Fatal(err)
	}
	if got, err := s.GetUserSession(ctx, []byte("t1")); err != nil || got.UserID != u.ID || got.ExpiresAt.Before(now.Add(90*time.Minute)) {
		t.Fatalf("session: %+v %v", got, err)
	}

	// 이메일 코드: 덮어쓰면 시도 횟수 초기화
	code := EmailCode{Email: "New@x.com", Purpose: "verify", CodeHash: []byte("h"), ExpiresAt: now.Add(time.Minute)}
	if err := s.PutEmailCode(ctx, code); err != nil {
		t.Fatal(err)
	}
	_ = s.AddCodeAttempt(ctx, "new@x.com", "verify")
	if got, _ := s.GetEmailCode(ctx, "NEW@x.com", "verify"); got.Attempts != 1 || string(got.CodeHash) != "h" {
		t.Fatalf("code: %+v", got)
	}
	_ = s.PutEmailCode(ctx, code)
	if got, _ := s.GetEmailCode(ctx, "new@x.com", "verify"); got.Attempts != 0 {
		t.Fatalf("reset attempts: %+v", got)
	}
	if n, _ := s.DeleteExpiredEmailCodes(ctx, now.Add(2*time.Minute)); n != 1 {
		t.Fatalf("expired codes: %d", n)
	}

	// 탈퇴: 연결·세션도 함께 삭제
	if err := s.DeleteUser(ctx, u.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := s.GetUserSession(ctx, []byte("t1")); !errors.Is(err, ErrNotFound) {
		t.Fatalf("session after delete: %v", err)
	}
	if _, err := s.GetUserByIdentity(ctx, ProviderKakao, "k-1"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("identity after delete: %v", err)
	}
}
