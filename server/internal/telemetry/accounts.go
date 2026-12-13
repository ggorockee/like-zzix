package telemetry

import "github.com/prometheus/client_golang/prometheus"

// Label values for account metrics (bounded sets).
var (
	AccountProviders    = []string{"google", "apple", "kakao", "email"}
	AccountLoginResults = []string{"login", "created", "linked", "invalid_token", "wrong_password", "locked", "error"}
	EmailCodeResults    = []string{"sent", "send_failed", "resend_too_soon", "invalid_email", "verified", "wrong_code", "too_many_attempts"}
)

type accountMetrics struct {
	logins  *prometheus.CounterVec
	codes   *prometheus.CounterVec
	users   *prometheus.GaugeVec
	deletes prometheus.Counter
	roles   *prometheus.CounterVec
}

func (m *Metrics) registerAccounts(reg *prometheus.Registry) {
	a := &accountMetrics{
		logins: prometheus.NewCounterVec(prometheus.CounterOpts{
			Namespace: namespace, Name: "account_logins_total",
			Help: "App account logins by provider and result (login, created, linked, invalid_token, wrong_password, locked, error).",
		}, []string{"provider", "result"}),
		codes: prometheus.NewCounterVec(prometheus.CounterOpts{
			Namespace: namespace, Name: "account_email_codes_total",
			Help: "Email verification codes by result (sent, send_failed, resend_too_soon, invalid_email, verified, wrong_code, too_many_attempts).",
		}, []string{"result"}),
		users: prometheus.NewGaugeVec(prometheus.GaugeOpts{
			Namespace: namespace, Name: "users", Help: "App accounts by role (member, staff); -1 before the first count.",
		}, []string{"role"}),
		deletes: prometheus.NewCounter(prometheus.CounterOpts{
			Namespace: namespace, Name: "account_deletions_total", Help: "Accounts deleted by their owner in the app.",
		}),
		roles: prometheus.NewCounterVec(prometheus.CounterOpts{
			Namespace: namespace, Name: "account_role_changes_total", Help: "Role changes made in the admin console.",
		}, []string{"role"}),
	}
	reg.MustRegister(a.logins, a.codes, a.users, a.deletes, a.roles)
	for _, p := range AccountProviders {
		for _, r := range AccountLoginResults {
			a.logins.WithLabelValues(p, r)
		}
	}
	for _, r := range EmailCodeResults {
		a.codes.WithLabelValues(r)
	}
	for _, r := range []string{"member", "staff"} {
		a.users.WithLabelValues(r).Set(-1)
		a.roles.WithLabelValues(r)
	}
	m.accounts = a
}

// AccountLogin counts a login attempt.
func (m *Metrics) AccountLogin(provider, result string) {
	m.accounts.logins.WithLabelValues(provider, result).Inc()
}

// EmailCode counts an email code event.
func (m *Metrics) EmailCode(result string) { m.accounts.codes.WithLabelValues(result).Inc() }

// SetUsers records account counts by role.
func (m *Metrics) SetUsers(byRole map[string]int) {
	for _, r := range []string{"member", "staff"} {
		m.accounts.users.WithLabelValues(r).Set(float64(byRole[r]))
	}
}

// AccountDeleted counts an account deletion.
func (m *Metrics) AccountDeleted() { m.accounts.deletes.Inc() }

// RoleChanged counts a role change in the admin console.
func (m *Metrics) RoleChanged(role string) { m.accounts.roles.WithLabelValues(role).Inc() }
