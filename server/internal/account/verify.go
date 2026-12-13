// Package account handles app member accounts: social login (Google, Apple,
// Kakao), email + password with emailed codes, sessions and ad-free status.
//
// One account per verified email: a social login whose provider-verified email
// matches an existing account is linked to it, and an email sign-up for an
// address that already has an account adds a password to that account only
// after the emailed code proves ownership. See claudedocs 2.6.
package account

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/MicahParks/keyfunc/v3"
	"github.com/golang-jwt/jwt/v5"
)

// ErrInvalidToken means a provider token failed verification.
var ErrInvalidToken = errors.New("invalid provider token")

// Claims is what a provider vouches for. Email is set only when the provider verified it.
type Claims struct {
	Provider string
	Subject  string
	Email    string
	Name     string
}

// Verifier checks one provider's token.
type Verifier interface {
	Verify(ctx context.Context, token string) (Claims, error)
}

const (
	googleCertsURL = "https://www.googleapis.com/oauth2/v3/certs"
	appleKeysURL   = "https://appleid.apple.com/auth/keys"
	appleIssuer    = "https://appleid.apple.com"
)

// jwtVerifier validates RS256 ID tokens (Google, Apple) against a JWKS.
type jwtVerifier struct {
	provider  string
	audiences []string
	issuers   []string
	keyfunc   jwt.Keyfunc
	now       func() time.Time
}

// NewGoogleVerifier accepts ID tokens issued for any of the app's OAuth clients.
func NewGoogleVerifier(ctx context.Context, clientIDs []string) (Verifier, error) {
	k, err := keyfunc.NewDefaultCtx(ctx, []string{googleCertsURL})
	if err != nil {
		return nil, fmt.Errorf("account: google jwks: %w", err)
	}
	return &jwtVerifier{provider: "google", audiences: clientIDs,
		issuers: []string{"accounts.google.com", "https://accounts.google.com"}, keyfunc: k.Keyfunc, now: time.Now}, nil
}

// NewAppleVerifier accepts Sign in with Apple ID tokens for the app bundle id.
func NewAppleVerifier(ctx context.Context, bundleID string) (Verifier, error) {
	k, err := keyfunc.NewDefaultCtx(ctx, []string{appleKeysURL})
	if err != nil {
		return nil, fmt.Errorf("account: apple jwks: %w", err)
	}
	return &jwtVerifier{provider: "apple", audiences: []string{bundleID},
		issuers: []string{appleIssuer}, keyfunc: k.Keyfunc, now: time.Now}, nil
}

// flexBool reads true/"true" (Apple sends email_verified as a string).
type flexBool bool

func (b *flexBool) UnmarshalJSON(data []byte) error {
	s := strings.Trim(string(data), `"`)
	v, _ := strconv.ParseBool(s)
	*b = flexBool(v)
	return nil
}

type idClaims struct {
	Email         string   `json:"email"`
	EmailVerified flexBool `json:"email_verified"`
	Name          string   `json:"name"`
	jwt.RegisteredClaims
}

func (v *jwtVerifier) Verify(_ context.Context, token string) (Claims, error) {
	var c idClaims
	_, err := jwt.ParseWithClaims(token, &c, v.keyfunc,
		jwt.WithValidMethods([]string{"RS256"}),
		jwt.WithExpirationRequired(),
		jwt.WithTimeFunc(v.now),
	)
	if err != nil {
		return Claims{}, fmt.Errorf("%w: %v", ErrInvalidToken, err)
	}
	if !contains(v.issuers, c.Issuer) {
		return Claims{}, fmt.Errorf("%w: issuer %q", ErrInvalidToken, c.Issuer)
	}
	okAud := false
	for _, a := range c.Audience {
		if contains(v.audiences, a) {
			okAud = true
		}
	}
	if !okAud || c.Subject == "" {
		return Claims{}, fmt.Errorf("%w: audience", ErrInvalidToken)
	}
	out := Claims{Provider: v.provider, Subject: c.Subject, Name: c.Name}
	if bool(c.EmailVerified) {
		out.Email = strings.ToLower(strings.TrimSpace(c.Email))
	}
	return out, nil
}

func contains(list []string, s string) bool {
	for _, v := range list {
		if v != "" && v == s {
			return true
		}
	}
	return false
}

// KakaoVerifier checks a Kakao access token with Kakao's API (the token must
// belong to this app) and reads the user's id and verified email.
type KakaoVerifier struct {
	AppID   int64
	BaseURL string // https://kapi.kakao.com (tests override)
	Client  *http.Client
}

func (k *KakaoVerifier) get(ctx context.Context, path, token string, out any) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, k.BaseURL+path, nil)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	res, err := k.Client.Do(req)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	if res.StatusCode == http.StatusUnauthorized || res.StatusCode == http.StatusBadRequest {
		return fmt.Errorf("%w: kakao %d", ErrInvalidToken, res.StatusCode)
	}
	if res.StatusCode != http.StatusOK {
		return fmt.Errorf("account: kakao %s: %d", path, res.StatusCode)
	}
	return json.NewDecoder(res.Body).Decode(out)
}

func (k *KakaoVerifier) Verify(ctx context.Context, token string) (Claims, error) {
	if token == "" {
		return Claims{}, ErrInvalidToken
	}
	var info struct {
		ID    int64 `json:"id"`
		AppID int64 `json:"app_id"`
	}
	if err := k.get(ctx, "/v1/user/access_token_info", token, &info); err != nil {
		return Claims{}, err
	}
	if info.AppID != k.AppID || info.ID == 0 {
		return Claims{}, fmt.Errorf("%w: kakao app %d", ErrInvalidToken, info.AppID)
	}
	var me struct {
		ID      int64 `json:"id"`
		Account struct {
			Email         string `json:"email"`
			IsEmailValid  bool   `json:"is_email_valid"`
			IsEmailVerify bool   `json:"is_email_verified"`
			Profile       struct {
				Nickname string `json:"nickname"`
			} `json:"profile"`
		} `json:"kakao_account"`
	}
	if err := k.get(ctx, "/v2/user/me", token, &me); err != nil {
		return Claims{}, err
	}
	if me.ID != info.ID {
		return Claims{}, fmt.Errorf("%w: kakao id mismatch", ErrInvalidToken)
	}
	out := Claims{Provider: "kakao", Subject: strconv.FormatInt(me.ID, 10), Name: me.Account.Profile.Nickname}
	if me.Account.IsEmailValid && me.Account.IsEmailVerify {
		out.Email = strings.ToLower(strings.TrimSpace(me.Account.Email))
	}
	return out, nil
}
