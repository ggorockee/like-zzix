package httpapi

import (
	"context"
	"encoding/json"
	"regexp"
	"strconv"
	"strings"
	"testing"

	"github.com/ggorockee/like-zzix/server/internal/account"
)

// 토큰 "<subject>|<email>"을 그대로 믿는 가짜 소셜 검증기
type fakeSocial struct{ provider string }

func (f fakeSocial) Verify(_ context.Context, token string) (account.Claims, error) {
	sub, email, ok := strings.Cut(token, "|")
	if !ok {
		return account.Claims{}, account.ErrInvalidToken
	}
	return account.Claims{Provider: f.provider, Subject: sub, Email: email}, nil
}

type capturedMail struct{ code map[string]string }

func (m *capturedMail) Send(_ context.Context, to, subject, _ string) error {
	m.code[to] = regexp.MustCompile(`\d{6}`).FindString(subject)
	return nil
}

func newAccountEnv(t *testing.T) (*adminEnv, *capturedMail) {
	t.Helper()
	mail := &capturedMail{code: map[string]string{}}
	env := newAdminEnv(t)
	svc := &account.Service{
		Store:       env.store,
		Verifiers:   map[string]account.Verifier{"google": fakeSocial{"google"}, "kakao": fakeSocial{"kakao"}},
		Mailer:      mail,
		AdminEmails: map[string]bool{"boss@example.com": true},
	}
	// 같은 저장소로 회원 기능까지 켠 앱을 다시 만든다
	env.app = New(env.holder, Options{Metrics: env.m, Store: env.store, Log: env.log, Admin: env.opt, Accounts: svc})
	return env, mail
}

func TestAccountFlows(t *testing.T) {
	e, mail := newAccountEnv(t)

	if _, body := e.do(t, "GET", "/v1/auth/config", ""); body != `{"email":true,"providers":["google","kakao"]}` {
		t.Fatalf("config: %s", body)
	}

	// Google 가입 → /v1/me (광고 보임)
	res, body := e.do(t, "POST", "/v1/auth/social", `{"provider":"google","token":"g1|a@example.com"}`)
	var login struct {
		Token   string `json:"token"`
		Created bool   `json:"created"`
		Linked  bool   `json:"linked"`
		Me      account.Me
	}
	_ = json.Unmarshal([]byte(body), &login)
	if res.StatusCode != 200 || !login.Created || login.Token == "" || login.Me.AdFree {
		t.Fatalf("google signup: %d %s", res.StatusCode, body)
	}
	auth := []string{"Authorization", "Bearer " + login.Token}
	if res, body := e.do(t, "GET", "/v1/me", "", auth...); res.StatusCode != 200 || !strings.Contains(body, `"providers":["google"]`) {
		t.Fatalf("me: %d %s", res.StatusCode, body)
	}
	if res, body := e.do(t, "GET", "/v1/me", ""); res.StatusCode != 401 || !strings.Contains(body, `"error":"unauthorized"`) {
		t.Fatalf("me without token: %d %s", res.StatusCode, body)
	}

	// 같은 이메일로 일반 가입 시도 → 코드 확인 후 "Google로 가입됨" 분기 → 비밀번호 추가
	if res, _ := e.do(t, "POST", "/v1/auth/email/code", `{"email":"a@example.com"}`); res.StatusCode != 204 {
		t.Fatalf("code: %d", res.StatusCode)
	}
	code := mail.code["a@example.com"]
	if _, body := e.do(t, "POST", "/v1/auth/email/verify", `{"email":"a@example.com","code":"`+code+`"}`); body != `{"exists":true,"providers":["google"],"has_password":false}` {
		t.Fatalf("verify: %s", body)
	}
	res, body = e.do(t, "POST", "/v1/auth/email/complete", `{"email":"a@example.com","code":"`+code+`","password":"password-1"}`)
	if res.StatusCode != 200 || !strings.Contains(body, `"linked":true`) || !strings.Contains(body, `"has_password":true`) {
		t.Fatalf("complete: %d %s", res.StatusCode, body)
	}
	if res, body := e.do(t, "POST", "/v1/auth/email/login", `{"email":"a@example.com","password":"wrong-pass"}`); res.StatusCode != 401 || !strings.Contains(body, "wrong_credentials") {
		t.Fatalf("wrong password: %d %s", res.StatusCode, body)
	}
	if res, _ := e.do(t, "POST", "/v1/auth/email/login", `{"email":"a@example.com","password":"password-1"}`); res.StatusCode != 200 {
		t.Fatalf("password login: %d", res.StatusCode)
	}

	// 관리자: 회원 목록 → 스태프 지정 → 앱에서 광고 없음
	e.login(t, "boss@example.com")
	_, body = e.do(t, "GET", "/admin/v1/users?q=a@example", "")
	if !strings.Contains(body, `"email":"a@example.com"`) || !strings.Contains(body, `"has_password":true`) {
		t.Fatalf("admin users: %s", body)
	}
	if res, _ := e.do(t, "PATCH", "/admin/v1/users/"+strconv.FormatInt(login.Me.ID, 10)+"/role", `{"role":"staff"}`); res.StatusCode != 200 {
		t.Fatalf("set staff: %d", res.StatusCode)
	}
	if res, _ := e.do(t, "PATCH", "/admin/v1/users/999/role", `{"role":"staff"}`); res.StatusCode != 404 {
		t.Fatalf("unknown user: %d", res.StatusCode)
	}
	if res, _ := e.do(t, "PATCH", "/admin/v1/users/1/role", `{"role":"owner"}`); res.StatusCode != 400 {
		t.Fatalf("bad role: %d", res.StatusCode)
	}
	if _, body := e.do(t, "GET", "/v1/me", "", auth...); !strings.Contains(body, `"ad_free":true,"ad_free_reason":"staff"`) {
		t.Fatalf("staff me: %s", body)
	}
	metrics := scrape(t, e.m)
	for _, want := range []string{
		`likezzix_account_logins_total{provider="google",result="created"} 1`,
		`likezzix_account_logins_total{provider="email",result="linked"} 1`,
		`likezzix_account_logins_total{provider="email",result="wrong_password"} 1`,
		`likezzix_account_email_codes_total{result="sent"} 1`,
		`likezzix_users{role="staff"} 1`,
	} {
		if !strings.Contains(metrics, want) {
			t.Fatalf("metrics missing %s", want)
		}
	}

	// 탈퇴 → 토큰 무효
	if res, _ := e.do(t, "DELETE", "/v1/me", "", auth...); res.StatusCode != 204 {
		t.Fatalf("delete: %d", res.StatusCode)
	}
	if res, _ := e.do(t, "GET", "/v1/me", "", auth...); res.StatusCode != 401 {
		t.Fatalf("after delete: %d", res.StatusCode)
	}
	if res, body := e.do(t, "POST", "/v1/auth/social", `{"provider":"apple","token":"x|"}`); res.StatusCode != 404 || !strings.Contains(body, "provider_disabled") {
		t.Fatalf("disabled provider: %d %s", res.StatusCode, body)
	}
}
