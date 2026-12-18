package account

import (
	"context"
	"errors"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/ggorockee/like-zzix/server/internal/store"
)

// 토큰 "<subject>|<email>" 을 그대로 믿는 가짜 검증기 (email이 비면 미확인 이메일)
type fakeVerifier struct{ provider string }

func (f fakeVerifier) Verify(_ context.Context, token string) (Claims, error) {
	sub, email, ok := strings.Cut(token, "|")
	if !ok || sub == "" {
		return Claims{}, ErrInvalidToken
	}
	return Claims{Provider: f.provider, Subject: sub, Email: email}, nil
}

type fakeMailer struct{ sent map[string]string }

var codeRe = regexp.MustCompile(`\d{6}`)

func (m *fakeMailer) Send(_ context.Context, to, subject, _ string) error {
	m.sent[to] = codeRe.FindString(subject)
	return nil
}

type env struct {
	svc  *Service
	mail *fakeMailer
	now  time.Time
}

func newEnv() *env {
	e := &env{mail: &fakeMailer{sent: map[string]string{}}, now: time.Date(2026, 12, 13, 12, 0, 0, 0, time.UTC)}
	e.svc = &Service{
		Store: store.NewMemory(),
		Verifiers: map[string]Verifier{
			"google": fakeVerifier{"google"}, "apple": fakeVerifier{"apple"}, "kakao": fakeVerifier{"kakao"},
		},
		Mailer:      e.mail,
		AdminEmails: map[string]bool{"boss@example.com": true},
		Now:         func() time.Time { return e.now },
	}
	return e
}

func TestSocialLoginCreatesThenReuses(t *testing.T) {
	e := newEnv()
	ctx := context.Background()
	r, err := e.svc.SocialLogin(ctx, "google", "g1|a@example.com", "")
	if err != nil || !r.Created || r.Token == "" || r.User.Email != "a@example.com" {
		t.Fatalf("first: %+v %v", r, err)
	}
	r2, err := e.svc.SocialLogin(ctx, "google", "g1|a@example.com", "")
	if err != nil || r2.Created || r2.Linked || r2.User.ID != r.User.ID {
		t.Fatalf("second: %+v %v", r2, err)
	}
	if _, err := e.svc.SocialLogin(ctx, "naver", "x|", ""); !errors.Is(err, ErrProviderDisabled) {
		t.Fatalf("unknown provider: %v", err)
	}
}

// Google로 가입한 이메일로 일반 가입을 시도하면: 코드 확인 뒤 "Google로 가입됨" 안내 → 비밀번호 추가 → 같은 계정
func TestEmailSignupOnGoogleAccountAddsPassword(t *testing.T) {
	e := newEnv()
	ctx := context.Background()
	g, _ := e.svc.SocialLogin(ctx, "google", "g1|a@example.com", "")

	if err := e.svc.SendCode(ctx, "A@Example.com"); err != nil {
		t.Fatal(err)
	}
	code := e.mail.sent["a@example.com"]
	st, err := e.svc.CheckCode(ctx, "a@example.com", code)
	if err != nil || !st.Exists || st.HasPassword || len(st.Providers) != 1 || st.Providers[0] != "google" {
		t.Fatalf("status: %+v %v", st, err)
	}
	r, err := e.svc.CompleteEmail(ctx, "a@example.com", code, "password-1", "")
	if err != nil || !r.Linked || r.User.ID != g.User.ID {
		t.Fatalf("complete: %+v %v", r, err)
	}
	// 코드는 한 번만
	if _, err := e.svc.CompleteEmail(ctx, "a@example.com", code, "password-2", ""); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("reuse: %v", err)
	}
	l, err := e.svc.PasswordLogin(ctx, "a@example.com", "password-1")
	if err != nil || l.User.ID != g.User.ID {
		t.Fatalf("password login: %+v %v", l, err)
	}
}

// 일반으로 먼저 가입한 뒤 같은 이메일의 카카오·Apple로 로그인하면 같은 계정에 연결
func TestSocialLoginLinksToEmailAccount(t *testing.T) {
	e := newEnv()
	ctx := context.Background()
	_ = e.svc.SendCode(ctx, "b@example.com")
	st, err := e.svc.CheckCode(ctx, "b@example.com", e.mail.sent["b@example.com"])
	if err != nil || st.Exists {
		t.Fatalf("new address: %+v %v", st, err)
	}
	r, err := e.svc.CompleteEmail(ctx, "b@example.com", e.mail.sent["b@example.com"], "password-1", "비")
	if err != nil || !r.Created || r.User.DisplayName != "비" {
		t.Fatalf("signup: %+v %v", r, err)
	}
	k, err := e.svc.SocialLogin(ctx, "kakao", "123|b@example.com", "")
	if err != nil || !k.Linked || k.User.ID != r.User.ID {
		t.Fatalf("kakao link: %+v %v", k, err)
	}
	me, _ := e.svc.Profile(ctx, k.User)
	if len(me.Providers) != 1 || !me.HasPassword {
		t.Fatalf("profile: %+v", me)
	}
	// 이메일을 주지 않은(미확인) 카카오는 별도 계정
	k2, err := e.svc.SocialLogin(ctx, "kakao", "456|", "")
	if err != nil || !k2.Created || k2.User.Email != "" {
		t.Fatalf("kakao without email: %+v %v", k2, err)
	}
}

func TestCodeLimits(t *testing.T) {
	e := newEnv()
	ctx := context.Background()
	if err := e.svc.SendCode(ctx, "not-an-email"); !errors.Is(err, ErrBadEmail) {
		t.Fatalf("bad email: %v", err)
	}
	_ = e.svc.SendCode(ctx, "c@example.com")
	if err := e.svc.SendCode(ctx, "c@example.com"); !errors.Is(err, ErrResendTooSoon) {
		t.Fatalf("resend: %v", err)
	}
	e.now = e.now.Add(61 * time.Second)
	if err := e.svc.SendCode(ctx, "c@example.com"); err != nil {
		t.Fatalf("resend later: %v", err)
	}
	for i := 0; i < 4; i++ {
		if _, err := e.svc.CheckCode(ctx, "c@example.com", "000000x"); !errors.Is(err, ErrInvalidCode) {
			t.Fatalf("wrong %d: %v", i, err)
		}
	}
	if _, err := e.svc.CheckCode(ctx, "c@example.com", "000000x"); !errors.Is(err, ErrTooManyAttempts) {
		t.Fatalf("fifth: %v", err)
	}
	// 코드가 지워져 맞는 코드도 더 이상 안 됨
	if _, err := e.svc.CheckCode(ctx, "c@example.com", e.mail.sent["c@example.com"]); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("after lock: %v", err)
	}
	// 만료
	e.now = e.now.Add(2 * time.Minute)
	_ = e.svc.SendCode(ctx, "c@example.com")
	e.now = e.now.Add(11 * time.Minute)
	if _, err := e.svc.CheckCode(ctx, "c@example.com", e.mail.sent["c@example.com"]); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("expired: %v", err)
	}
	if _, err := e.svc.CompleteEmail(ctx, "c@example.com", "123456", "short", ""); !errors.Is(err, ErrBadPassword) {
		t.Fatalf("short password: %v", err)
	}
}

func TestPasswordLoginLockout(t *testing.T) {
	e := newEnv()
	ctx := context.Background()
	// 비밀번호 없는(Google 전용) 계정도 같은 오류
	_, _ = e.svc.SocialLogin(ctx, "google", "g1|a@example.com", "")
	if _, err := e.svc.PasswordLogin(ctx, "a@example.com", "anything-1"); !errors.Is(err, ErrWrongCredentials) {
		t.Fatalf("no password: %v", err)
	}
	if _, err := e.svc.PasswordLogin(ctx, "nobody@example.com", "anything-1"); !errors.Is(err, ErrWrongCredentials) {
		t.Fatalf("unknown: %v", err)
	}
	for i := 0; i < 9; i++ {
		_, _ = e.svc.PasswordLogin(ctx, "nobody@example.com", "x")
	}
	if _, err := e.svc.PasswordLogin(ctx, "nobody@example.com", "x"); !errors.Is(err, ErrLocked) {
		t.Fatalf("locked: %v", err)
	}
	e.now = e.now.Add(16 * time.Minute)
	if _, err := e.svc.PasswordLogin(ctx, "nobody@example.com", "x"); !errors.Is(err, ErrWrongCredentials) {
		t.Fatalf("unlocked: %v", err)
	}
}

func TestSessionsAndAdFree(t *testing.T) {
	e := newEnv()
	e.svc.SessionTTL = 10 * 24 * time.Hour
	ctx := context.Background()
	r, _ := e.svc.SocialLogin(ctx, "apple", "a1|boss@example.com", "사장")
	u, err := e.svc.Authenticate(ctx, r.Token)
	if err != nil || u.ID != r.User.ID {
		t.Fatalf("auth: %v", err)
	}
	me, _ := e.svc.Profile(ctx, u)
	if !me.AdFree || me.AdFreeReason != "admin" || me.DisplayName != "사장" {
		t.Fatalf("admin ad-free: %+v", me)
	}
	m, _ := e.svc.SocialLogin(ctx, "google", "g9|m@example.com", "")
	me, _ = e.svc.Profile(ctx, m.User)
	if me.AdFree {
		t.Fatal("member must see ads")
	}
	_ = e.svc.Store.SetRole(ctx, m.User.ID, store.RoleStaff)
	u, _ = e.svc.Authenticate(ctx, m.Token)
	if me, _ = e.svc.Profile(ctx, u); !me.AdFree || me.AdFreeReason != "staff" {
		t.Fatalf("staff ad-free: %+v", me)
	}

	// 절반 넘게 지나면 연장, 만료되면 거부
	e.now = e.now.Add(6 * 24 * time.Hour)
	if _, err := e.svc.Authenticate(ctx, r.Token); err != nil {
		t.Fatal(err)
	}
	e.now = e.now.Add(9 * 24 * time.Hour)
	if _, err := e.svc.Authenticate(ctx, r.Token); err != nil {
		t.Fatalf("extended session: %v", err)
	}
	e.now = e.now.Add(11 * 24 * time.Hour)
	if _, err := e.svc.Authenticate(ctx, r.Token); !errors.Is(err, ErrUnauthorized) {
		t.Fatalf("expired: %v", err)
	}

	// 로그아웃·탈퇴
	if err := e.svc.Logout(ctx, m.Token); err != nil {
		t.Fatal(err)
	}
	if _, err := e.svc.Authenticate(ctx, m.Token); !errors.Is(err, ErrUnauthorized) {
		t.Fatalf("logout: %v", err)
	}
	if err := e.svc.Delete(ctx, m.User); err != nil {
		t.Fatal(err)
	}
	if again, _ := e.svc.SocialLogin(ctx, "google", "g9|m@example.com", ""); !again.Created {
		t.Fatal("deleted account must be recreated as new")
	}
}

// 이메일 없이 먼저 만들어진 카카오 계정이 나중에 이메일을 받으면:
// 같은 이메일 계정(스태프 등)이 있으면 그쪽으로 옮기고 빈 계정은 지우며, 없으면 이메일을 채운다
func TestKakaoEmailLaterMovesToExistingAccount(t *testing.T) {
	e := newEnv()
	ctx := context.Background()
	g, _ := e.svc.SocialLogin(ctx, "google", "g1|staff@example.com", "")
	if err := e.svc.Store.SetRole(ctx, g.User.ID, store.RoleStaff); err != nil {
		t.Fatal(err)
	}
	old, err := e.svc.SocialLogin(ctx, "kakao", "777|", "")
	if err != nil || !old.Created || old.User.Email != "" {
		t.Fatalf("kakao without email: %+v %v", old, err)
	}
	r, err := e.svc.SocialLogin(ctx, "kakao", "777|staff@example.com", "")
	if err != nil || !r.Linked || r.User.ID != g.User.ID || r.User.Role != store.RoleStaff {
		t.Fatalf("moved: %+v %v", r, err)
	}
	if _, err := e.svc.Store.GetUser(ctx, old.User.ID); !errors.Is(err, store.ErrNotFound) {
		t.Fatalf("empty account should be removed: %v", err)
	}
	again, err := e.svc.SocialLogin(ctx, "kakao", "777|staff@example.com", "")
	if err != nil || again.Linked || again.User.ID != g.User.ID {
		t.Fatalf("again: %+v %v", again, err)
	}
}

func TestKakaoEmailLaterFillsOwnAccount(t *testing.T) {
	e := newEnv()
	ctx := context.Background()
	old, _ := e.svc.SocialLogin(ctx, "kakao", "888|", "")
	r, err := e.svc.SocialLogin(ctx, "kakao", "888|new@example.com", "카카오")
	if err != nil || r.Linked || r.User.ID != old.User.ID || r.User.Email != "new@example.com" || r.User.DisplayName != "카카오" {
		t.Fatalf("filled: %+v %v", r, err)
	}
}
