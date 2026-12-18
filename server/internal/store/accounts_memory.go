package store

import (
	"context"
	"encoding/hex"
	"sort"
	"strings"
	"time"
)

type memAccounts struct {
	nextID     int64
	users      map[int64]*User
	identities map[string]memIdentity // provider + "\x00" + subject
	sessions   map[string]UserSession
	codes      map[string]EmailCode // email + "\x00" + purpose
}

type memIdentity struct {
	Identity
	userID  int64
	created time.Time
}

func (m *Memory) acc() *memAccounts {
	if m.accounts == nil {
		m.accounts = &memAccounts{
			users: map[int64]*User{}, identities: map[string]memIdentity{},
			sessions: map[string]UserSession{}, codes: map[string]EmailCode{},
		}
	}
	return m.accounts
}

func idKey(provider, subject string) string { return provider + "\x00" + subject }
func codeKey(email, purpose string) string  { return strings.ToLower(email) + "\x00" + purpose }

func (m *Memory) GetUser(_ context.Context, id int64) (User, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if u, ok := m.acc().users[id]; ok {
		return *u, nil
	}
	return User{}, ErrNotFound
}

func (m *Memory) userByEmail(email string) *User {
	for _, u := range m.acc().users {
		if u.Email != "" && strings.EqualFold(u.Email, email) {
			return u
		}
	}
	return nil
}

func (m *Memory) GetUserByEmail(_ context.Context, email string) (User, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if u := m.userByEmail(email); u != nil {
		return *u, nil
	}
	return User{}, ErrNotFound
}

func (m *Memory) GetUserByIdentity(_ context.Context, provider, subject string) (User, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	a := m.acc()
	if i, ok := a.identities[idKey(provider, subject)]; ok {
		return *a.users[i.userID], nil
	}
	return User{}, ErrNotFound
}

func (m *Memory) CreateUser(_ context.Context, u User, id *Identity) (User, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	a := m.acc()
	u.Email = strings.ToLower(u.Email)
	if u.Email != "" && m.userByEmail(u.Email) != nil {
		return User{}, ErrExists
	}
	if id != nil {
		if _, ok := a.identities[idKey(id.Provider, id.Subject)]; ok {
			return User{}, ErrExists
		}
	}
	a.nextID++
	u.ID = a.nextID
	if u.Role == "" {
		u.Role = RoleMember
	}
	u.CreatedAt, u.LastLoginAt = m.now(), m.now()
	a.users[u.ID] = &u
	if id != nil {
		a.identities[idKey(id.Provider, id.Subject)] = memIdentity{
			Identity: Identity{Provider: id.Provider, Subject: id.Subject, Email: strings.ToLower(id.Email)},
			userID:   u.ID, created: m.now(),
		}
	}
	return u, nil
}

func (m *Memory) AddIdentity(_ context.Context, userID int64, id Identity) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	a := m.acc()
	if _, ok := a.users[userID]; !ok {
		return ErrNotFound
	}
	k := idKey(id.Provider, id.Subject)
	if _, ok := a.identities[k]; ok {
		return ErrExists
	}
	id.Email = strings.ToLower(id.Email)
	a.identities[k] = memIdentity{Identity: id, userID: userID, created: m.now()}
	return nil
}

func (m *Memory) MoveIdentity(_ context.Context, provider, subject string, userID int64, email string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	a := m.acc()
	k := idKey(provider, subject)
	i, ok := a.identities[k]
	if _, has := a.users[userID]; !ok || !has {
		return ErrNotFound
	}
	i.userID = userID
	i.Email = strings.ToLower(email)
	a.identities[k] = i
	return nil
}

func (m *Memory) FillProfile(_ context.Context, userID int64, email, name string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	u, ok := m.acc().users[userID]
	if !ok {
		return ErrNotFound
	}
	email = strings.ToLower(email)
	if u.Email == "" && email != "" {
		if other := m.userByEmail(email); other != nil && other.ID != userID {
			return ErrExists
		}
		u.Email = email
	}
	if u.DisplayName == "" {
		u.DisplayName = name
	}
	return nil
}

func (m *Memory) ListIdentities(_ context.Context, userID int64) ([]Identity, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var list []memIdentity
	for _, i := range m.acc().identities {
		if i.userID == userID {
			list = append(list, i)
		}
	}
	sort.Slice(list, func(a, b int) bool { return list[a].created.Before(list[b].created) })
	out := make([]Identity, len(list))
	for i, v := range list {
		out[i] = v.Identity
	}
	return out, nil
}

func (m *Memory) update(userID int64, f func(*User)) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	u, ok := m.acc().users[userID]
	if !ok {
		return ErrNotFound
	}
	f(u)
	return nil
}

func (m *Memory) SetPassword(_ context.Context, userID int64, hash string) error {
	return m.update(userID, func(u *User) { u.PasswordHash = hash })
}

func (m *Memory) SetRole(_ context.Context, userID int64, role string) error {
	return m.update(userID, func(u *User) { u.Role = role })
}

func (m *Memory) TouchLogin(_ context.Context, userID int64, at time.Time) error {
	return m.update(userID, func(u *User) { u.LastLoginAt = at })
}

func (m *Memory) DeleteUser(_ context.Context, userID int64) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	a := m.acc()
	if _, ok := a.users[userID]; !ok {
		return ErrNotFound
	}
	delete(a.users, userID)
	for k, i := range a.identities {
		if i.userID == userID {
			delete(a.identities, k)
		}
	}
	for k, s := range a.sessions {
		if s.UserID == userID {
			delete(a.sessions, k)
		}
	}
	return nil
}

func (m *Memory) ListUsers(_ context.Context, query string, limit int) ([]UserSummary, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	a := m.acc()
	q := strings.ToLower(query)
	var out []UserSummary
	for _, u := range a.users {
		if q != "" && !strings.Contains(strings.ToLower(u.Email), q) && !strings.Contains(strings.ToLower(u.DisplayName), q) {
			continue
		}
		s := UserSummary{User: *u, Providers: []string{}, HasPassword: u.PasswordHash != ""}
		for _, i := range a.identities {
			if i.userID == u.ID {
				s.Providers = append(s.Providers, i.Provider)
			}
		}
		sort.Strings(s.Providers)
		out = append(out, s)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].ID > out[j].ID })
	if len(out) > limit {
		out = out[:limit]
	}
	return out, nil
}

func (m *Memory) CountUsers(context.Context) (map[string]int, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := map[string]int{RoleMember: 0, RoleStaff: 0}
	for _, u := range m.acc().users {
		out[u.Role]++
	}
	return out, nil
}

func (m *Memory) CreateUserSession(_ context.Context, tokenHash []byte, s UserSession) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.acc().sessions[hex.EncodeToString(tokenHash)] = s
	return nil
}

func (m *Memory) GetUserSession(_ context.Context, tokenHash []byte) (UserSession, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if s, ok := m.acc().sessions[hex.EncodeToString(tokenHash)]; ok {
		return s, nil
	}
	return UserSession{}, ErrNotFound
}

func (m *Memory) ExtendUserSession(_ context.Context, tokenHash []byte, expires time.Time) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	k := hex.EncodeToString(tokenHash)
	if s, ok := m.acc().sessions[k]; ok {
		s.ExpiresAt = expires
		m.acc().sessions[k] = s
	}
	return nil
}

func (m *Memory) DeleteUserSession(_ context.Context, tokenHash []byte) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	delete(m.acc().sessions, hex.EncodeToString(tokenHash))
	return nil
}

func (m *Memory) DeleteExpiredUserSessions(_ context.Context, now time.Time) (int64, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var n int64
	for k, s := range m.acc().sessions {
		if s.ExpiresAt.Before(now) {
			delete(m.acc().sessions, k)
			n++
		}
	}
	return n, nil
}

func (m *Memory) PutEmailCode(_ context.Context, c EmailCode) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	c.Email, c.Attempts = strings.ToLower(c.Email), 0
	if c.CreatedAt.IsZero() {
		c.CreatedAt = m.now()
	}
	m.acc().codes[codeKey(c.Email, c.Purpose)] = c
	return nil
}

func (m *Memory) GetEmailCode(_ context.Context, email, purpose string) (EmailCode, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if c, ok := m.acc().codes[codeKey(email, purpose)]; ok {
		return c, nil
	}
	return EmailCode{}, ErrNotFound
}

func (m *Memory) AddCodeAttempt(_ context.Context, email, purpose string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	k := codeKey(email, purpose)
	if c, ok := m.acc().codes[k]; ok {
		c.Attempts++
		m.acc().codes[k] = c
	}
	return nil
}

func (m *Memory) DeleteEmailCode(_ context.Context, email, purpose string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	delete(m.acc().codes, codeKey(email, purpose))
	return nil
}

func (m *Memory) DeleteExpiredEmailCodes(_ context.Context, now time.Time) (int64, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var n int64
	for k, c := range m.acc().codes {
		if c.ExpiresAt.Before(now) {
			delete(m.acc().codes, k)
			n++
		}
	}
	return n, nil
}

var (
	_ Accounts = (*Memory)(nil)
	_ Accounts = (*Postgres)(nil)
)
