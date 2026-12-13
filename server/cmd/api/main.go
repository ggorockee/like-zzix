// Command api serves composition presets, collects anonymous app metrics and
// hosts the admin API for the 라익찍스 (like-zzix) app.
package main

import (
	"context"
	"encoding/json"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"github.com/ggorockee/like-zzix/server/internal/account"
	"github.com/ggorockee/like-zzix/server/internal/admin"
	"github.com/ggorockee/like-zzix/server/internal/catalog"
	"github.com/ggorockee/like-zzix/server/internal/config"
	"github.com/ggorockee/like-zzix/server/internal/httpapi"
	"github.com/ggorockee/like-zzix/server/internal/presets"
	"github.com/ggorockee/like-zzix/server/internal/store"
	"github.com/ggorockee/like-zzix/server/internal/telemetry"
)

// Set at build time: -ldflags "-X main.version=... -X main.commit=...".
var (
	version = "dev"
	commit  = "none"
)

func main() {
	cfg, err := config.Load()
	log := newLogger(cfg.LogLevel)
	slog.SetDefault(log)
	if err == nil {
		err = run(cfg, log)
	}
	if err != nil {
		log.Error("server stopped", "err", err)
		os.Exit(1)
	}
}

func newLogger(level string) *slog.Logger {
	var l slog.Level
	if err := l.UnmarshalText([]byte(level)); err != nil {
		l = slog.LevelInfo
	}
	return slog.New(slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{Level: l})).
		With("service", "like-zzix-server", "version", version)
}

func run(cfg config.Config, log *slog.Logger) error {
	embedded, err := presets.Load()
	if err != nil {
		return err
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	metrics := telemetry.New(version, commit)

	// 저장소: 운영은 Cloud SQL, 로컬 개발은 메모리, 둘 다 없으면 내장 프리셋만 제공
	var st store.Store
	mode := "static"
	switch {
	case cfg.HasDatabase():
		pg, err := store.OpenPostgres(ctx, cfg.DatabaseURL())
		if err != nil {
			// DB 장애로 앱 API까지 멈추지 않도록 내장 프리셋으로 계속 제공하고 알림(db_up=0)으로 감지
			log.Error("database unavailable at startup; serving embedded presets", "err", err)
			metrics.DBUp(false)
			metrics.DBError("connect")
		} else {
			defer pg.Close()
			if applied, err := pg.Migrate(ctx); err != nil {
				return err
			} else if len(applied) > 0 {
				log.Info("migrations applied", "files", applied)
			}
			st, mode = pg, "postgres"
		}
	case cfg.Local():
		st, mode = store.NewMemory(), "memory"
	}

	holder := catalog.Static(embedded, metrics)
	if st != nil {
		if err := seed(ctx, st, log); err != nil {
			return err
		}
		if err := seedTemplates(ctx, st, log); err != nil {
			return err
		}
		holder = catalog.FromStore(st, embedded, metrics, log)
		if err := holder.Refresh(ctx); err != nil {
			log.Error("initial catalog load failed; serving embedded presets", "err", err)
		}
		go holder.Run(ctx, 30*time.Second)
	}

	opts := httpapi.Options{Metrics: metrics, Log: log, Store: st}
	if cfg.AdminEnabled() && st != nil {
		adminOpts, err := newAdmin(ctx, cfg, st)
		if err != nil {
			return err
		}
		opts.Admin = adminOpts
		go purgeSessions(ctx, st, log)
	} else {
		log.Warn("admin API disabled (needs database, ADMIN_EMAILS and GOOGLE_CLIENT_ID)")
	}

	if st != nil {
		svc, err := newAccounts(ctx, cfg, st.(store.Accounts), log)
		if err != nil {
			return err
		}
		opts.Accounts = svc
		go accountsHousekeeping(ctx, svc, metrics, log)
		log.Info("app accounts enabled", "providers", svc.Providers(), "email", svc.EmailEnabled())
	}

	api := httpapi.New(holder, opts)
	metricsApp := httpapi.NewMetricsApp(metrics)

	errCh := make(chan error, 2)
	go func() { errCh <- api.Listen(":" + cfg.Port) }()
	go func() { errCh <- metricsApp.Listen(":" + cfg.MetricsPort) }()
	log.Info("listening", "port", cfg.Port, "metrics_port", cfg.MetricsPort,
		"store", mode, "admin", opts.Admin != nil, "presets", holder.Current().Len())

	select {
	case err := <-errCh:
		return err
	case <-ctx.Done():
		log.Info("shutting down")
		_ = metricsApp.ShutdownWithTimeout(5 * time.Second)
		return api.ShutdownWithTimeout(10 * time.Second)
	}
}

// seed copies the bundled presets into an empty store as published presets.
func seed(ctx context.Context, st store.Store, log *slog.Logger) error {
	_, items, err := presets.Embedded()
	if err != nil {
		return err
	}
	orders := make([]int, len(items))
	for i, item := range items {
		var head struct {
			SortOrder int `json:"sort_order"`
		}
		_ = json.Unmarshal(item, &head)
		orders[i] = head.SortOrder
	}
	n, err := st.SeedIfEmpty(ctx, items, orders, "seed")
	if err != nil {
		return err
	}
	if n > 0 {
		log.Info("seeded presets from bundled file", "count", n)
	}
	return nil
}

// seedTemplates adds a published row for every app composition that has none,
// so the admin console lists exactly what the app shows (text, order, photo, hide).
func seedTemplates(ctx context.Context, st store.Store, log *slog.Logger) error {
	templates, err := presets.Templates()
	if err != nil {
		return err
	}
	landmarks, err := presets.PlaceholderLandmarks()
	if err != nil {
		return err
	}
	var added []string
	for _, t := range templates {
		doc, err := presets.TemplateDoc(t, landmarks)
		if err != nil {
			return err
		}
		ok, err := st.InsertIfMissing(ctx, t.ID, doc, store.StatusPublished, presets.TemplateSortOrder(t), "seed:app-template")
		if err != nil {
			return err
		}
		if ok {
			added = append(added, t.ID)
		}
	}
	if len(added) > 0 {
		log.Info("added app compositions to the preset table", "ids", added)
	}
	return nil
}

func newAdmin(ctx context.Context, cfg config.Config, st store.Store) (*httpapi.AdminOptions, error) {
	var verifier admin.Verifier = rejectAll{}
	if cfg.GoogleClientID != "" {
		v, err := admin.NewGoogleVerifier(ctx, cfg.GoogleClientID)
		if err != nil {
			return nil, err
		}
		verifier = v
	}
	password, err := admin.NewPasswordLogin(cfg.AdminLoginID, cfg.AdminPassHash)
	if err != nil {
		return nil, err
	}
	allow := admin.ParseAllowlist(cfg.AdminEmails)
	if password != nil {
		allow[strings.ToLower(password.ID)] = true
	}
	if cfg.AdminDevEmail != "" {
		allow[cfg.AdminDevEmail] = true
	}
	return &httpapi.AdminOptions{
		Store:          st,
		Verifier:       verifier,
		Allowlist:      allow,
		Sessions:       &admin.Sessions{Store: st, TTL: 12 * time.Hour},
		Origin:         cfg.AdminOrigin,
		GoogleClientID: cfg.GoogleClientID,
		CookieSecure:   !cfg.Local(),
		Password:       password,
		DevEmail:       cfg.AdminDevEmail,
	}, nil
}

// newAccounts enables each login method that is configured; a provider whose
// keys cannot be fetched is logged and left off instead of stopping the server.
func newAccounts(ctx context.Context, cfg config.Config, st store.Accounts, log *slog.Logger) (*account.Service, error) {
	svc := &account.Service{Store: st, Verifiers: map[string]account.Verifier{}, AdminEmails: map[string]bool{}}
	for e := range admin.ParseAllowlist(cfg.AdminEmails) {
		svc.AdminEmails[e] = true
	}
	if len(cfg.AccountGoogleClientIDs) > 0 {
		if v, err := account.NewGoogleVerifier(ctx, cfg.AccountGoogleClientIDs); err != nil {
			log.Error("google login disabled", "err", err)
		} else {
			svc.Verifiers[store.ProviderGoogle] = v
		}
	}
	if cfg.AppleBundleID != "" {
		if v, err := account.NewAppleVerifier(ctx, cfg.AppleBundleID); err != nil {
			log.Error("apple login disabled", "err", err)
		} else {
			svc.Verifiers[store.ProviderApple] = v
		}
	}
	if cfg.KakaoAppID != 0 {
		svc.Verifiers[store.ProviderKakao] = &account.KakaoVerifier{
			AppID: cfg.KakaoAppID, BaseURL: "https://kapi.kakao.com", Client: &http.Client{Timeout: 10 * time.Second},
		}
	}
	if cfg.SMTPHost != "" {
		svc.Mailer = &account.SMTPMailer{Host: cfg.SMTPHost, Port: cfg.SMTPPort, User: cfg.SMTPUser,
			Password: cfg.SMTPPassword, From: cfg.SMTPFrom, FromName: "라익찍스"}
	}
	return svc, nil
}

// accountsHousekeeping refreshes the user-count gauge and purges expired sessions and codes.
func accountsHousekeeping(ctx context.Context, svc *account.Service, m *telemetry.Metrics, log *slog.Logger) {
	run := func() {
		if n, err := svc.Store.CountUsers(ctx); err == nil {
			m.SetUsers(n)
		} else {
			m.DBError("count_users")
		}
		now := time.Now()
		if n, err := svc.Store.DeleteExpiredUserSessions(ctx, now); err != nil {
			log.Warn("user session purge failed", "err", err)
		} else if n > 0 {
			log.Info("expired user sessions purged", "count", n)
		}
		_, _ = svc.Store.DeleteExpiredEmailCodes(ctx, now)
	}
	run()
	t := time.NewTicker(10 * time.Minute)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
			run()
		}
	}
}

type rejectAll struct{}

func (rejectAll) Verify(context.Context, string) (string, error) { return "", admin.ErrInvalidToken }

func purgeSessions(ctx context.Context, st store.Store, log *slog.Logger) {
	t := time.NewTicker(time.Hour)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
			if n, err := st.DeleteExpiredSessions(ctx, time.Now()); err != nil {
				log.Warn("session purge failed", "err", err)
			} else if n > 0 {
				log.Info("expired admin sessions purged", "count", n)
			}
		}
	}
}
