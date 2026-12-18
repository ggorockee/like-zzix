package account

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"errors"
	"fmt"
	"math/big"
	"net/mail"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"golang.org/x/crypto/bcrypt"

	"github.com/ggorockee/like-zzix/server/internal/store"
)

// Errors returned to handlers (each maps to a user-facing message).
var (
	ErrProviderDisabled = errors.New("provider disabled")
	ErrEmailDisabled    = errors.New("email login disabled")
	ErrBadEmail         = errors.New("invalid email")
	ErrBadPassword      = errors.New("password must be 8 to 72 bytes")
	ErrResendTooSoon    = errors.New("code was sent recently")
	ErrInvalidCode      = errors.New("invalid or expired code")
	ErrTooManyAttempts  = errors.New("too many wrong codes")
	ErrWrongCredentials = errors.New("wrong email or password")
	ErrLocked           = errors.New("too many failed logins")
	ErrUnauthorized     = errors.New("not logged in")
)

const (
	purposeVerify   = "verify"
	codeTTL         = 10 * time.Minute
	resendAfter     = 60 * time.Second
	maxCodeAttempts = 5
	maxLoginFails   = 10
	loginFailWindow = 15 * time.Minute
)

// Service implements account flows on top of store.Accounts.
type Service struct {
	Store     store.Accounts
	Verifiers map[string]Verifier // by provider; missing = disabled
	Mailer    Mailer              // nil = email sign-up disabled
	// AdminEmails are ad-free like staff (the admin console allowlist).
	AdminEmails map[string]bool
	SessionTTL  time.Duration
	Now         func() time.Time

	mu    sync.Mutex
	fails map[string][]time.Time
}

func (s *Service) now() time.Time {
	if s.Now != nil {
		return s.Now()
	}
	return time.Now()
}

func (s *Service) ttl() time.Duration {
	if s.SessionTTL > 0 {
		return s.SessionTTL
	}
	return 180 * 24 * time.Hour
}

// EmailEnabled reports whether email sign-up can send codes.
func (s *Service) EmailEnabled() bool { return s.Mailer != nil }

// Providers lists enabled social providers.
func (s *Service) Providers() []string {
	var out []string
	for _, p := range []string{store.ProviderGoogle, store.ProviderApple, store.ProviderKakao} {
		if s.Verifiers[p] != nil {
			out = append(out, p)
		}
	}
	return out
}

// Result is a successful login.
type Result struct {
	User  store.User
	Token string
	// Created: a new account was made. Linked: this login was added to an existing account.
	Created, Linked bool
}

// SocialLogin signs in with a provider token, linking by verified email.
func (s *Service) SocialLogin(ctx context.Context, provider, token, name string) (Result, error) {
	v := s.Verifiers[provider]
	if v == nil {
		return Result{}, ErrProviderDisabled
	}
	c, err := v.Verify(ctx, token)
	if err != nil {
		return Result{}, err
	}
	if c.Name == "" {
		c.Name = strings.TrimSpace(name)
	}
	res := Result{}
	u, err := s.Store.GetUserByIdentity(ctx, provider, c.Subject)
	switch {
	case err == nil:
		u, res.Linked, err = s.refresh(ctx, u, c)
		if err != nil {
			return Result{}, err
		}
	case !errors.Is(err, store.ErrNotFound):
		return Result{}, err
	default:
		u, res.Created, res.Linked, err = s.attach(ctx, c)
		if err != nil {
			return Result{}, err
		}
	}
	return s.login(ctx, u, res)
}

// refresh fills what an earlier login could not get. A provider may start giving a
// verified email later (Kakao before the app could request it): when another
// account already has that email, the identity moves there (and the empty
// account it created is removed), otherwise the email and name are filled in.
func (s *Service) refresh(ctx context.Context, u store.User, c Claims) (store.User, bool, error) {
	if u.Email == "" && c.Email != "" {
		other, err := s.Store.GetUserByEmail(ctx, c.Email)
		switch {
		case err == nil && other.ID != u.ID:
			if err := s.Store.MoveIdentity(ctx, c.Provider, c.Subject, other.ID, c.Email); err != nil {
				return store.User{}, false, err
			}
			s.dropIfEmpty(ctx, u)
			return other, true, nil
		case err != nil && !errors.Is(err, store.ErrNotFound):
			return store.User{}, false, err
		}
	}
	if (u.Email == "" && c.Email != "") || (u.DisplayName == "" && c.Name != "") {
		if err := s.Store.FillProfile(ctx, u.ID, c.Email, c.Name); err != nil && !errors.Is(err, store.ErrExists) {
			return store.User{}, false, err
		}
		if fresh, err := s.Store.GetUser(ctx, u.ID); err == nil {
			u = fresh
		}
	}
	return u, false, nil
}

// dropIfEmpty deletes an account that has nothing left: no login method, no
// password and no staff role. Failure only leaves an unused row behind.
func (s *Service) dropIfEmpty(ctx context.Context, u store.User) {
	if u.PasswordHash != "" || u.Role != store.RoleMember {
		return
	}
	if ids, err := s.Store.ListIdentities(ctx, u.ID); err != nil || len(ids) > 0 {
		return
	}
	_ = s.Store.DeleteUser(ctx, u.ID)
}

// attach links the identity to the account with the same verified email, or creates one.
func (s *Service) attach(ctx context.Context, c Claims) (store.User, bool, bool, error) {
	id := store.Identity{Provider: c.Provider, Subject: c.Subject, Email: c.Email}
	for attempt := 0; attempt < 2; attempt++ {
		if c.Email != "" {
			u, err := s.Store.GetUserByEmail(ctx, c.Email)
			if err == nil {
				if err := s.Store.AddIdentity(ctx, u.ID, id); err != nil && !errors.Is(err, store.ErrExists) {
					return store.User{}, false, false, err
				}
				return u, false, true, nil
			}
			if !errors.Is(err, store.ErrNotFound) {
				return store.User{}, false, false, err
			}
		}
		u, err := s.Store.CreateUser(ctx, store.User{Email: c.Email, DisplayName: c.Name}, &id)
		if err == nil {
			return u, true, false, nil
		}
		if !errors.Is(err, store.ErrExists) {
			return store.User{}, false, false, err
		}
		// 동시에 같은 계정이 만들어졌으면 다시 찾는다
		if u, err := s.Store.GetUserByIdentity(ctx, c.Provider, c.Subject); err == nil {
			return u, false, false, nil
		}
	}
	return store.User{}, false, false, store.ErrExists
}

func (s *Service) login(ctx context.Context, u store.User, res Result) (Result, error) {
	raw := make([]byte, 32)
	if _, err := rand.Read(raw); err != nil {
		return Result{}, err
	}
	res.Token = base64.RawURLEncoding.EncodeToString(raw)
	if err := s.Store.CreateUserSession(ctx, hashToken(res.Token),
		store.UserSession{UserID: u.ID, ExpiresAt: s.now().Add(s.ttl())}); err != nil {
		return Result{}, err
	}
	now := s.now()
	_ = s.Store.TouchLogin(ctx, u.ID, now)
	u.LastLoginAt = now
	res.User = u
	return res, nil
}

func hashToken(t string) []byte {
	h := sha256.Sum256([]byte(t))
	return h[:]
}

// NormalizeEmail validates and lowercases an email address.
func NormalizeEmail(email string) (string, error) {
	email = strings.ToLower(strings.TrimSpace(email))
	a, err := mail.ParseAddress(email)
	if err != nil || a.Address != email || len(email) > 254 || !strings.Contains(email[strings.LastIndex(email, "@"):], ".") {
		return "", ErrBadEmail
	}
	return email, nil
}

func codeHash(email, code string) []byte {
	h := sha256.Sum256([]byte(email + ":" + code))
	return h[:]
}

// SendCode emails a 6-digit code that proves the address belongs to the user.
func (s *Service) SendCode(ctx context.Context, email string) error {
	if s.Mailer == nil {
		return ErrEmailDisabled
	}
	email, err := NormalizeEmail(email)
	if err != nil {
		return err
	}
	if c, err := s.Store.GetEmailCode(ctx, email, purposeVerify); err == nil && s.now().Sub(c.CreatedAt) < resendAfter {
		return ErrResendTooSoon
	}
	n, err := rand.Int(rand.Reader, big.NewInt(1_000_000))
	if err != nil {
		return err
	}
	code := fmt.Sprintf("%06d", n.Int64())
	if err := s.Store.PutEmailCode(ctx, store.EmailCode{
		Email: email, Purpose: purposeVerify, CodeHash: codeHash(email, code), ExpiresAt: s.now().Add(codeTTL), CreatedAt: s.now(),
	}); err != nil {
		return err
	}
	body := "라익찍스 인증 코드: " + code + "\n\n" +
		"앱의 이메일 확인 화면에 이 6자리를 입력해 주세요. 10분 동안 쓸 수 있습니다.\n" +
		"직접 요청하지 않았다면 이 메일은 무시해도 됩니다. 코드가 없으면 계정은 만들어지지 않습니다.\n"
	if err := s.Mailer.Send(ctx, email, "[라익찍스] 인증 코드 "+code, body); err != nil {
		_ = s.Store.DeleteEmailCode(ctx, email, purposeVerify)
		return err
	}
	return nil
}

func (s *Service) checkCode(ctx context.Context, email, code string) (string, error) {
	email, err := NormalizeEmail(email)
	if err != nil {
		return "", err
	}
	c, err := s.Store.GetEmailCode(ctx, email, purposeVerify)
	if errors.Is(err, store.ErrNotFound) || (err == nil && !s.now().Before(c.ExpiresAt)) {
		return "", ErrInvalidCode
	}
	if err != nil {
		return "", err
	}
	if c.Attempts >= maxCodeAttempts {
		_ = s.Store.DeleteEmailCode(ctx, email, purposeVerify)
		return "", ErrTooManyAttempts
	}
	if subtle.ConstantTimeCompare(c.CodeHash, codeHash(email, strings.TrimSpace(code))) != 1 {
		_ = s.Store.AddCodeAttempt(ctx, email, purposeVerify)
		if c.Attempts+1 >= maxCodeAttempts {
			_ = s.Store.DeleteEmailCode(ctx, email, purposeVerify)
			return "", ErrTooManyAttempts
		}
		return "", ErrInvalidCode
	}
	return email, nil
}

// EmailStatus tells the app which branch to show after the code is verified.
type EmailStatus struct {
	Exists      bool     `json:"exists"`
	Providers   []string `json:"providers"`
	HasPassword bool     `json:"has_password"`
}

// CheckCode verifies the code without using it up and reports the account state.
// Shown only to whoever proved they own the address.
func (s *Service) CheckCode(ctx context.Context, email, code string) (EmailStatus, error) {
	email, err := s.checkCode(ctx, email, code)
	if err != nil {
		return EmailStatus{}, err
	}
	st := EmailStatus{Providers: []string{}}
	u, err := s.Store.GetUserByEmail(ctx, email)
	if errors.Is(err, store.ErrNotFound) {
		return st, nil
	}
	if err != nil {
		return st, err
	}
	st.Exists, st.HasPassword = true, u.PasswordHash != ""
	ids, err := s.Store.ListIdentities(ctx, u.ID)
	if err != nil {
		return st, err
	}
	for _, i := range ids {
		st.Providers = append(st.Providers, i.Provider)
	}
	return st, nil
}

// ValidPassword enforces bcrypt's 72-byte limit and a minimum length.
func ValidPassword(p string) error {
	if utf8.RuneCountInString(p) < 8 || len(p) > 72 {
		return ErrBadPassword
	}
	return nil
}

// CompleteEmail uses the code: creates an account with this password, or sets
// the password on the existing account with this email (add password / reset).
func (s *Service) CompleteEmail(ctx context.Context, email, code, password, name string) (Result, error) {
	if err := ValidPassword(password); err != nil {
		return Result{}, err
	}
	email, err := s.checkCode(ctx, email, code)
	if err != nil {
		return Result{}, err
	}
	hash, err := bcrypt.GenerateFromPassword([]byte(password), bcrypt.DefaultCost)
	if err != nil {
		return Result{}, err
	}
	res := Result{}
	u, err := s.Store.GetUserByEmail(ctx, email)
	switch {
	case err == nil:
		if err := s.Store.SetPassword(ctx, u.ID, string(hash)); err != nil {
			return Result{}, err
		}
		u.PasswordHash = string(hash)
		res.Linked = true
	case errors.Is(err, store.ErrNotFound):
		if name = strings.TrimSpace(name); name == "" {
			name = email[:strings.Index(email, "@")]
		}
		u, err = s.Store.CreateUser(ctx, store.User{Email: email, DisplayName: name, PasswordHash: string(hash)}, nil)
		if err != nil {
			return Result{}, err
		}
		res.Created = true
	default:
		return Result{}, err
	}
	_ = s.Store.DeleteEmailCode(ctx, email, purposeVerify)
	s.clearFails(email)
	return s.login(ctx, u, res)
}

// dummyHash keeps password checks for unknown emails as slow as real ones.
var dummyHash, _ = bcrypt.GenerateFromPassword([]byte("like-zzix-dummy-password"), bcrypt.DefaultCost)

// PasswordLogin signs in with email and password.
func (s *Service) PasswordLogin(ctx context.Context, email, password string) (Result, error) {
	email, err := NormalizeEmail(email)
	if err != nil {
		return Result{}, ErrWrongCredentials
	}
	if s.locked(email) {
		return Result{}, ErrLocked
	}
	u, err := s.Store.GetUserByEmail(ctx, email)
	if err != nil && !errors.Is(err, store.ErrNotFound) {
		return Result{}, err
	}
	hash := dummyHash
	if err == nil && u.PasswordHash != "" {
		hash = []byte(u.PasswordHash)
	}
	if bcrypt.CompareHashAndPassword(hash, []byte(password)) != nil || err != nil || u.PasswordHash == "" {
		s.addFail(email)
		return Result{}, ErrWrongCredentials
	}
	s.clearFails(email)
	return s.login(ctx, u, Result{})
}

func (s *Service) recentFails(email string) []time.Time {
	cut := s.now().Add(-loginFailWindow)
	var keep []time.Time
	for _, t := range s.fails[email] {
		if t.After(cut) {
			keep = append(keep, t)
		}
	}
	return keep
}

func (s *Service) locked(email string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.recentFails(email)) >= maxLoginFails
}

func (s *Service) addFail(email string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.fails == nil {
		s.fails = map[string][]time.Time{}
	}
	s.fails[email] = append(s.recentFails(email), s.now())
}

func (s *Service) clearFails(email string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.fails, email)
}

// Authenticate resolves a bearer token and slides its expiry when half used.
func (s *Service) Authenticate(ctx context.Context, token string) (store.User, error) {
	if token == "" {
		return store.User{}, ErrUnauthorized
	}
	h := hashToken(token)
	sess, err := s.Store.GetUserSession(ctx, h)
	if errors.Is(err, store.ErrNotFound) {
		return store.User{}, ErrUnauthorized
	}
	if err != nil {
		return store.User{}, err
	}
	now := s.now()
	if !now.Before(sess.ExpiresAt) {
		_ = s.Store.DeleteUserSession(ctx, h)
		return store.User{}, ErrUnauthorized
	}
	if sess.ExpiresAt.Sub(now) < s.ttl()/2 {
		_ = s.Store.ExtendUserSession(ctx, h, now.Add(s.ttl()))
	}
	u, err := s.Store.GetUser(ctx, sess.UserID)
	if errors.Is(err, store.ErrNotFound) {
		return store.User{}, ErrUnauthorized
	}
	return u, err
}

// Logout ends one session.
func (s *Service) Logout(ctx context.Context, token string) error {
	return s.Store.DeleteUserSession(ctx, hashToken(token))
}

// Me is the profile the app shows on the MY screen.
type Me struct {
	ID          int64     `json:"id"`
	Email       string    `json:"email"`
	DisplayName string    `json:"display_name"`
	Role        string    `json:"role"`
	CreatedAt   time.Time `json:"created_at"`
	Providers   []string  `json:"providers"`
	HasPassword bool      `json:"has_password"`
	// AdFree: hide ads. Reason: staff (role) or admin (console allowlist);
	// a paid plan can add another reason later without app changes.
	AdFree       bool   `json:"ad_free"`
	AdFreeReason string `json:"ad_free_reason"`
}

// Profile builds Me for u.
func (s *Service) Profile(ctx context.Context, u store.User) (Me, error) {
	m := Me{ID: u.ID, Email: u.Email, DisplayName: u.DisplayName, Role: u.Role, CreatedAt: u.CreatedAt,
		Providers: []string{}, HasPassword: u.PasswordHash != ""}
	ids, err := s.Store.ListIdentities(ctx, u.ID)
	if err != nil {
		return m, err
	}
	for _, i := range ids {
		m.Providers = append(m.Providers, i.Provider)
	}
	switch {
	case u.Role == store.RoleStaff:
		m.AdFree, m.AdFreeReason = true, "staff"
	case u.Email != "" && s.AdminEmails[u.Email]:
		m.AdFree, m.AdFreeReason = true, "admin"
	}
	return m, nil
}

// Delete removes the account, its logins and sessions.
func (s *Service) Delete(ctx context.Context, u store.User) error {
	if u.Email != "" {
		_ = s.Store.DeleteEmailCode(ctx, u.Email, purposeVerify)
	}
	return s.Store.DeleteUser(ctx, u.ID)
}
