package store

import (
	"context"
	"time"
)

// Roles of an app user.
const (
	RoleMember = "member"
	RoleStaff  = "staff"
)

// Login providers stored in user_identities.
const (
	ProviderGoogle = "google"
	ProviderApple  = "apple"
	ProviderKakao  = "kakao"
)

// User is an app account. Email is empty or a verified address (lowercase).
type User struct {
	ID           int64     `json:"id"`
	Email        string    `json:"email"`
	DisplayName  string    `json:"display_name"`
	Role         string    `json:"role"`
	PasswordHash string    `json:"-"`
	CreatedAt    time.Time `json:"created_at"`
	LastLoginAt  time.Time `json:"last_login_at"`
}

// Identity links a social login to a user.
type Identity struct {
	Provider string `json:"provider"`
	Subject  string `json:"-"`
	Email    string `json:"email"`
}

// UserSummary is one row of the admin user list.
type UserSummary struct {
	User
	Providers   []string `json:"providers"`
	HasPassword bool     `json:"has_password"`
}

// EmailCode is a pending email verification code (only its hash is stored).
type EmailCode struct {
	Email     string
	Purpose   string
	CodeHash  []byte
	Attempts  int
	ExpiresAt time.Time
	CreatedAt time.Time
}

// UserSession is an app login session.
type UserSession struct {
	UserID    int64
	ExpiresAt time.Time
}

// Accounts is the app account storage, implemented by Postgres and Memory.
type Accounts interface {
	GetUser(ctx context.Context, id int64) (User, error)
	GetUserByEmail(ctx context.Context, email string) (User, error)
	GetUserByIdentity(ctx context.Context, provider, subject string) (User, error)
	// CreateUser inserts a user and, when id is non-nil, its first identity in one transaction.
	// ErrExists when the email is already taken.
	CreateUser(ctx context.Context, u User, id *Identity) (User, error)
	// AddIdentity links a social login; ErrExists when it already belongs to someone.
	AddIdentity(ctx context.Context, userID int64, id Identity) error
	// MoveIdentity attaches an existing login identity to another user and
	// updates the email the provider gave for it.
	MoveIdentity(ctx context.Context, provider, subject string, userID int64, email string) error
	// FillProfile sets the email (only when the user has none) and the display
	// name (only when empty). ErrExists when the email belongs to someone else.
	FillProfile(ctx context.Context, userID int64, email, name string) error
	ListIdentities(ctx context.Context, userID int64) ([]Identity, error)
	SetPassword(ctx context.Context, userID int64, hash string) error
	SetRole(ctx context.Context, userID int64, role string) error
	TouchLogin(ctx context.Context, userID int64, at time.Time) error
	DeleteUser(ctx context.Context, userID int64) error
	// ListUsers returns newest first; query matches email or display name (case-insensitive).
	ListUsers(ctx context.Context, query string, limit int) ([]UserSummary, error)
	CountUsers(ctx context.Context) (map[string]int, error)

	CreateUserSession(ctx context.Context, tokenHash []byte, s UserSession) error
	GetUserSession(ctx context.Context, tokenHash []byte) (UserSession, error)
	ExtendUserSession(ctx context.Context, tokenHash []byte, expires time.Time) error
	DeleteUserSession(ctx context.Context, tokenHash []byte) error
	DeleteExpiredUserSessions(ctx context.Context, now time.Time) (int64, error)

	// PutEmailCode replaces the pending code for (email, purpose).
	PutEmailCode(ctx context.Context, c EmailCode) error
	GetEmailCode(ctx context.Context, email, purpose string) (EmailCode, error)
	// AddCodeAttempt increments the failed attempt count.
	AddCodeAttempt(ctx context.Context, email, purpose string) error
	DeleteEmailCode(ctx context.Context, email, purpose string) error
	DeleteExpiredEmailCodes(ctx context.Context, now time.Time) (int64, error)
}
