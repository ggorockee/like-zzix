package store

import (
	"context"
	"errors"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

const userCols = `id, coalesce(email, ''), display_name, role, coalesce(password_hash, ''), created_at, last_login_at`

// userColsU is userCols for queries that alias users as u.
const userColsU = `u.id, coalesce(u.email, ''), u.display_name, u.role, coalesce(u.password_hash, ''), u.created_at, u.last_login_at`

func scanUser(row pgx.Row) (User, error) {
	var u User
	err := row.Scan(&u.ID, &u.Email, &u.DisplayName, &u.Role, &u.PasswordHash, &u.CreatedAt, &u.LastLoginAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return u, ErrNotFound
	}
	return u, err
}

func isUnique(err error) bool {
	var pgErr *pgconn.PgError
	return errors.As(err, &pgErr) && pgErr.Code == "23505"
}

func nullable(s string) any {
	if s == "" {
		return nil
	}
	return s
}

func (p *Postgres) GetUser(ctx context.Context, id int64) (User, error) {
	return scanUser(p.pool.QueryRow(ctx, `SELECT `+userCols+` FROM users WHERE id = $1`, id))
}

func (p *Postgres) GetUserByEmail(ctx context.Context, email string) (User, error) {
	return scanUser(p.pool.QueryRow(ctx, `SELECT `+userCols+` FROM users WHERE lower(email) = lower($1)`, email))
}

func (p *Postgres) GetUserByIdentity(ctx context.Context, provider, subject string) (User, error) {
	return scanUser(p.pool.QueryRow(ctx, `SELECT `+userColsU+` FROM users u
		JOIN user_identities i ON i.user_id = u.id WHERE i.provider = $1 AND i.subject = $2`, provider, subject))
}

func (p *Postgres) CreateUser(ctx context.Context, u User, id *Identity) (User, error) {
	tx, err := p.pool.Begin(ctx)
	if err != nil {
		return User{}, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	role := u.Role
	if role == "" {
		role = RoleMember
	}
	out, err := scanUser(tx.QueryRow(ctx,
		`INSERT INTO users (email, display_name, role, password_hash) VALUES ($1, $2, $3, $4) RETURNING `+userCols,
		nullable(strings.ToLower(u.Email)), u.DisplayName, role, nullable(u.PasswordHash)))
	if isUnique(err) {
		return User{}, ErrExists
	}
	if err != nil {
		return User{}, err
	}
	if id != nil {
		_, err = tx.Exec(ctx, `INSERT INTO user_identities (provider, subject, user_id, email) VALUES ($1, $2, $3, $4)`,
			id.Provider, id.Subject, out.ID, strings.ToLower(id.Email))
		if isUnique(err) {
			return User{}, ErrExists
		}
		if err != nil {
			return User{}, err
		}
	}
	return out, tx.Commit(ctx)
}

func (p *Postgres) AddIdentity(ctx context.Context, userID int64, id Identity) error {
	_, err := p.pool.Exec(ctx, `INSERT INTO user_identities (provider, subject, user_id, email) VALUES ($1, $2, $3, $4)`,
		id.Provider, id.Subject, userID, strings.ToLower(id.Email))
	if isUnique(err) {
		return ErrExists
	}
	return err
}

func (p *Postgres) MoveIdentity(ctx context.Context, provider, subject string, userID int64, email string) error {
	return expectOne(p.pool.Exec(ctx, `UPDATE user_identities SET user_id = $3, email = $4 WHERE provider = $1 AND subject = $2`,
		provider, subject, userID, strings.ToLower(email)))
}

func (p *Postgres) FillProfile(ctx context.Context, userID int64, email, name string) error {
	_, err := p.pool.Exec(ctx, `UPDATE users SET
		email = CASE WHEN email IS NULL AND $2 <> '' THEN $2 ELSE email END,
		display_name = CASE WHEN display_name = '' THEN $3 ELSE display_name END
		WHERE id = $1`, userID, strings.ToLower(email), name)
	if isUnique(err) {
		return ErrExists
	}
	return err
}

func (p *Postgres) ListIdentities(ctx context.Context, userID int64) ([]Identity, error) {
	rows, err := p.pool.Query(ctx,
		`SELECT provider, subject, email FROM user_identities WHERE user_id = $1 ORDER BY created_at`, userID)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (Identity, error) {
		var i Identity
		return i, r.Scan(&i.Provider, &i.Subject, &i.Email)
	})
}

func (p *Postgres) SetPassword(ctx context.Context, userID int64, hash string) error {
	return expectOne(p.pool.Exec(ctx, `UPDATE users SET password_hash = $2 WHERE id = $1`, userID, nullable(hash)))
}

func (p *Postgres) SetRole(ctx context.Context, userID int64, role string) error {
	return expectOne(p.pool.Exec(ctx, `UPDATE users SET role = $2 WHERE id = $1`, userID, role))
}

func (p *Postgres) TouchLogin(ctx context.Context, userID int64, at time.Time) error {
	return expectOne(p.pool.Exec(ctx, `UPDATE users SET last_login_at = $2 WHERE id = $1`, userID, at))
}

func (p *Postgres) DeleteUser(ctx context.Context, userID int64) error {
	return expectOne(p.pool.Exec(ctx, `DELETE FROM users WHERE id = $1`, userID))
}

func (p *Postgres) ListUsers(ctx context.Context, query string, limit int) ([]UserSummary, error) {
	rows, err := p.pool.Query(ctx, `SELECT `+userColsU+`,
		coalesce(array_agg(i.provider ORDER BY i.provider) FILTER (WHERE i.provider IS NOT NULL), '{}')
		FROM users u LEFT JOIN user_identities i ON i.user_id = u.id
		WHERE $1 = '' OR u.email ILIKE '%' || $1 || '%' OR u.display_name ILIKE '%' || $1 || '%'
		GROUP BY u.id ORDER BY u.created_at DESC, u.id DESC LIMIT $2`, query, limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (UserSummary, error) {
		var s UserSummary
		err := r.Scan(&s.ID, &s.Email, &s.DisplayName, &s.Role, &s.PasswordHash, &s.CreatedAt, &s.LastLoginAt, &s.Providers)
		s.HasPassword = s.PasswordHash != ""
		return s, err
	})
}

func (p *Postgres) CountUsers(ctx context.Context) (map[string]int, error) {
	out := map[string]int{RoleMember: 0, RoleStaff: 0}
	rows, err := p.pool.Query(ctx, `SELECT role, count(*) FROM users GROUP BY role`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var role string
		var n int
		if err := rows.Scan(&role, &n); err != nil {
			return nil, err
		}
		out[role] = n
	}
	return out, rows.Err()
}

func (p *Postgres) CreateUserSession(ctx context.Context, tokenHash []byte, s UserSession) error {
	_, err := p.pool.Exec(ctx, `INSERT INTO user_sessions (token_hash, user_id, expires_at) VALUES ($1, $2, $3)`,
		tokenHash, s.UserID, s.ExpiresAt)
	return err
}

func (p *Postgres) GetUserSession(ctx context.Context, tokenHash []byte) (UserSession, error) {
	var s UserSession
	err := p.pool.QueryRow(ctx, `SELECT user_id, expires_at FROM user_sessions WHERE token_hash = $1`, tokenHash).
		Scan(&s.UserID, &s.ExpiresAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return s, ErrNotFound
	}
	return s, err
}

func (p *Postgres) ExtendUserSession(ctx context.Context, tokenHash []byte, expires time.Time) error {
	_, err := p.pool.Exec(ctx, `UPDATE user_sessions SET expires_at = $2 WHERE token_hash = $1`, tokenHash, expires)
	return err
}

func (p *Postgres) DeleteUserSession(ctx context.Context, tokenHash []byte) error {
	_, err := p.pool.Exec(ctx, `DELETE FROM user_sessions WHERE token_hash = $1`, tokenHash)
	return err
}

func (p *Postgres) DeleteExpiredUserSessions(ctx context.Context, now time.Time) (int64, error) {
	tag, err := p.pool.Exec(ctx, `DELETE FROM user_sessions WHERE expires_at < $1`, now)
	return tag.RowsAffected(), err
}

func (p *Postgres) PutEmailCode(ctx context.Context, c EmailCode) error {
	created := c.CreatedAt
	if created.IsZero() {
		created = time.Now()
	}
	_, err := p.pool.Exec(ctx, `INSERT INTO email_codes (email, purpose, code_hash, attempts, expires_at, created_at)
		VALUES ($1, $2, $3, 0, $4, $5)
		ON CONFLICT (email, purpose) DO UPDATE SET code_hash = $3, attempts = 0, expires_at = $4, created_at = $5`,
		strings.ToLower(c.Email), c.Purpose, c.CodeHash, c.ExpiresAt, created)
	return err
}

func (p *Postgres) GetEmailCode(ctx context.Context, email, purpose string) (EmailCode, error) {
	c := EmailCode{Email: strings.ToLower(email), Purpose: purpose}
	err := p.pool.QueryRow(ctx,
		`SELECT code_hash, attempts, expires_at, created_at FROM email_codes WHERE email = $1 AND purpose = $2`,
		c.Email, purpose).Scan(&c.CodeHash, &c.Attempts, &c.ExpiresAt, &c.CreatedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return c, ErrNotFound
	}
	return c, err
}

func (p *Postgres) AddCodeAttempt(ctx context.Context, email, purpose string) error {
	_, err := p.pool.Exec(ctx, `UPDATE email_codes SET attempts = attempts + 1 WHERE email = $1 AND purpose = $2`,
		strings.ToLower(email), purpose)
	return err
}

func (p *Postgres) DeleteEmailCode(ctx context.Context, email, purpose string) error {
	_, err := p.pool.Exec(ctx, `DELETE FROM email_codes WHERE email = $1 AND purpose = $2`, strings.ToLower(email), purpose)
	return err
}

func (p *Postgres) DeleteExpiredEmailCodes(ctx context.Context, now time.Time) (int64, error) {
	tag, err := p.pool.Exec(ctx, `DELETE FROM email_codes WHERE expires_at < $1`, now)
	return tag.RowsAffected(), err
}
