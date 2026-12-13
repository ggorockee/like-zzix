package account

import (
	"context"
	"crypto/rand"
	"crypto/rsa"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"
)

func signed(t *testing.T, key *rsa.PrivateKey, claims jwt.MapClaims) string {
	t.Helper()
	s, err := jwt.NewWithClaims(jwt.SigningMethodRS256, claims).SignedString(key)
	if err != nil {
		t.Fatal(err)
	}
	return s
}

func TestJWTVerifier(t *testing.T) {
	key, _ := rsa.GenerateKey(rand.Reader, 2048)
	now := time.Now()
	v := &jwtVerifier{provider: "apple", audiences: []string{"com.woohalabs.likezzix"}, issuers: []string{appleIssuer},
		keyfunc: func(*jwt.Token) (any, error) { return &key.PublicKey, nil }, now: func() time.Time { return now }}
	base := func() jwt.MapClaims {
		return jwt.MapClaims{"iss": appleIssuer, "aud": "com.woohalabs.likezzix", "sub": "001",
			"exp": now.Add(time.Hour).Unix(), "email": "X@privaterelay.appleid.com", "email_verified": "true"}
	}
	c, err := v.Verify(context.Background(), signed(t, key, base()))
	if err != nil || c.Subject != "001" || c.Email != "x@privaterelay.appleid.com" {
		t.Fatalf("valid: %+v %v", c, err)
	}
	unverified := base()
	unverified["email_verified"] = false
	if c, _ := v.Verify(context.Background(), signed(t, key, unverified)); c.Email != "" {
		t.Fatal("unverified email must be dropped")
	}
	for name, mod := range map[string]func(jwt.MapClaims){
		"aud":     func(m jwt.MapClaims) { m["aud"] = "other.app" },
		"iss":     func(m jwt.MapClaims) { m["iss"] = "https://evil" },
		"expired": func(m jwt.MapClaims) { m["exp"] = now.Add(-time.Minute).Unix() },
	} {
		m := base()
		mod(m)
		if _, err := v.Verify(context.Background(), signed(t, key, m)); !errors.Is(err, ErrInvalidToken) {
			t.Fatalf("%s: %v", name, err)
		}
	}
}

func TestKakaoVerifier(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Header.Get("Authorization") == "Bearer bad":
			w.WriteHeader(http.StatusUnauthorized)
		case r.URL.Path == "/v1/user/access_token_info" && r.Header.Get("Authorization") == "Bearer other-app":
			_, _ = w.Write([]byte(`{"id":7,"app_id":999}`))
		case r.URL.Path == "/v1/user/access_token_info":
			_, _ = w.Write([]byte(`{"id":7,"app_id":42}`))
		case r.URL.Path == "/v2/user/me":
			_, _ = w.Write([]byte(`{"id":7,"kakao_account":{"email":"K@x.com","is_email_valid":true,"is_email_verified":true,"profile":{"nickname":"카"}}}`))
		}
	}))
	defer srv.Close()
	k := &KakaoVerifier{AppID: 42, BaseURL: srv.URL, Client: srv.Client()}
	c, err := k.Verify(context.Background(), "good")
	if err != nil || c.Subject != "7" || c.Email != "k@x.com" || c.Name != "카" {
		t.Fatalf("valid: %+v %v", c, err)
	}
	if _, err := k.Verify(context.Background(), "other-app"); !errors.Is(err, ErrInvalidToken) {
		t.Fatalf("other app: %v", err)
	}
	if _, err := k.Verify(context.Background(), "bad"); !errors.Is(err, ErrInvalidToken) {
		t.Fatalf("bad token: %v", err)
	}
}
