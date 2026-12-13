package httpapi

import (
	"context"
	"errors"
	"log/slog"
	"strconv"
	"strings"
	"time"

	"github.com/gofiber/fiber/v2"
	"github.com/gofiber/fiber/v2/middleware/limiter"

	"github.com/ggorockee/like-zzix/server/internal/account"
	"github.com/ggorockee/like-zzix/server/internal/store"
	"github.com/ggorockee/like-zzix/server/internal/telemetry"
)

// accountError is the app-facing error: a stable code and a Korean message to show as-is.
type accountError struct {
	status  int
	code    string
	message string
}

var accountErrors = map[error]accountError{
	account.ErrInvalidToken:     {fiber.StatusUnauthorized, "invalid_token", "로그인 정보를 확인하지 못했어요. 다시 시도해 주세요."},
	account.ErrProviderDisabled: {fiber.StatusNotFound, "provider_disabled", "지금은 이 방법으로 로그인할 수 없어요."},
	account.ErrEmailDisabled:    {fiber.StatusServiceUnavailable, "email_disabled", "지금은 이메일로 가입할 수 없어요. 다른 방법으로 로그인해 주세요."},
	account.ErrBadEmail:         {fiber.StatusBadRequest, "bad_email", "이메일 주소를 확인해 주세요."},
	account.ErrBadPassword:      {fiber.StatusBadRequest, "bad_password", "비밀번호는 8자 이상으로 정해 주세요."},
	account.ErrResendTooSoon:    {fiber.StatusTooManyRequests, "resend_too_soon", "방금 코드를 보냈어요. 1분 뒤에 다시 받을 수 있어요."},
	account.ErrInvalidCode:      {fiber.StatusBadRequest, "invalid_code", "코드가 맞지 않거나 시간이 지났어요."},
	account.ErrTooManyAttempts:  {fiber.StatusTooManyRequests, "too_many_attempts", "코드를 여러 번 틀렸어요. 코드를 다시 받아 주세요."},
	account.ErrWrongCredentials: {fiber.StatusUnauthorized, "wrong_credentials", "이메일 또는 비밀번호가 맞지 않아요. Google·Apple·카카오로 가입했다면 그 버튼으로 로그인하거나, '비밀번호 설정/찾기'로 이 이메일에 비밀번호를 만들 수 있어요."},
	account.ErrLocked:           {fiber.StatusTooManyRequests, "locked", "로그인을 여러 번 실패했어요. 15분 뒤에 다시 시도하거나 '비밀번호 설정/찾기'를 이용해 주세요."},
	account.ErrUnauthorized:     {fiber.StatusUnauthorized, "unauthorized", "다시 로그인해 주세요."},
}

func sendAccountError(c *fiber.Ctx, log *slog.Logger, err error) error {
	for target, e := range accountErrors {
		if errors.Is(err, target) {
			return c.Status(e.status).JSON(fiber.Map{"error": e.code, "message": e.message})
		}
	}
	log.Error("account request failed", "path", c.Path(), "err", err)
	return c.Status(fiber.StatusServiceUnavailable).JSON(fiber.Map{"error": "unavailable", "message": "잠시 후 다시 시도해 주세요."})
}

// clientKey limits by the client address Istio appends to X-Forwarded-For.
func clientKey(c *fiber.Ctx) string {
	if xff := c.Get(fiber.HeaderXForwardedFor); xff != "" {
		parts := strings.Split(xff, ",")
		return strings.TrimSpace(parts[len(parts)-1])
	}
	return c.IP()
}

func bearer(c *fiber.Ctx) string {
	h := c.Get(fiber.HeaderAuthorization)
	if t, ok := strings.CutPrefix(h, "Bearer "); ok {
		return strings.TrimSpace(t)
	}
	return ""
}

// refreshUserCounts keeps likezzix_users current (also called after each change).
func refreshUserCounts(ctx context.Context, svc *account.Service, m *telemetry.Metrics) {
	if n, err := svc.Store.CountUsers(ctx); err == nil {
		m.SetUsers(n)
	}
}

func mountAccounts(app *fiber.App, m *telemetry.Metrics, log *slog.Logger, svc *account.Service) {
	v1 := app.Group("/v1")
	limit := func(max int) fiber.Handler {
		return limiter.New(limiter.Config{
			Max: max, Expiration: time.Minute, KeyGenerator: clientKey,
			LimitReached: func(c *fiber.Ctx) error {
				return c.Status(fiber.StatusTooManyRequests).JSON(fiber.Map{"error": "rate_limited", "message": "요청이 너무 많아요. 잠시 후 다시 시도해 주세요."})
			},
		})
	}
	loginLimit, codeLimit := limit(20), limit(5)

	respond := func(c *fiber.Ctx, provider string, r account.Result) error {
		switch {
		case r.Created:
			m.AccountLogin(provider, "created")
			refreshUserCounts(c.UserContext(), svc, m)
		case r.Linked:
			m.AccountLogin(provider, "linked")
		default:
			m.AccountLogin(provider, "login")
		}
		me, err := svc.Profile(c.UserContext(), r.User)
		if err != nil {
			return sendAccountError(c, log, err)
		}
		return c.JSON(fiber.Map{"token": r.Token, "created": r.Created, "linked": r.Linked, "me": me})
	}
	loginFailed := func(c *fiber.Ctx, provider string, err error) error {
		switch {
		case errors.Is(err, account.ErrInvalidToken):
			m.AccountLogin(provider, "invalid_token")
		case errors.Is(err, account.ErrWrongCredentials):
			m.AccountLogin(provider, "wrong_password")
		case errors.Is(err, account.ErrLocked):
			m.AccountLogin(provider, "locked")
		case errors.Is(err, account.ErrProviderDisabled), errors.Is(err, account.ErrBadPassword), errors.Is(err, account.ErrInvalidCode), errors.Is(err, account.ErrTooManyAttempts):
		default:
			m.AccountLogin(provider, "error")
		}
		return sendAccountError(c, log, err)
	}

	// 앱이 보여 줄 로그인 버튼
	v1.Get("/auth/config", func(c *fiber.Ctx) error {
		providers := svc.Providers()
		if providers == nil {
			providers = []string{}
		}
		return c.JSON(fiber.Map{"providers": providers, "email": svc.EmailEnabled()})
	})

	v1.Post("/auth/social", loginLimit, func(c *fiber.Ctx) error {
		var req struct {
			Provider string `json:"provider"`
			Token    string `json:"token"`
			Name     string `json:"name"`
		}
		if err := c.BodyParser(&req); err != nil || req.Token == "" {
			return sendAccountError(c, log, account.ErrInvalidToken)
		}
		provider := req.Provider
		if !map[string]bool{store.ProviderGoogle: true, store.ProviderApple: true, store.ProviderKakao: true}[provider] {
			return sendAccountError(c, log, account.ErrProviderDisabled)
		}
		r, err := svc.SocialLogin(c.UserContext(), provider, req.Token, req.Name)
		if err != nil {
			log.Warn("account social login failed", "provider", provider, "err", err)
			return loginFailed(c, provider, err)
		}
		return respond(c, provider, r)
	})

	type emailReq struct {
		Email       string `json:"email"`
		Code        string `json:"code"`
		Password    string `json:"password"`
		DisplayName string `json:"display_name"`
	}
	v1.Post("/auth/email/code", codeLimit, func(c *fiber.Ctx) error {
		var req emailReq
		_ = c.BodyParser(&req)
		err := svc.SendCode(c.UserContext(), req.Email)
		switch {
		case err == nil:
			m.EmailCode("sent")
			return c.SendStatus(fiber.StatusNoContent)
		case errors.Is(err, account.ErrBadEmail):
			m.EmailCode("invalid_email")
		case errors.Is(err, account.ErrResendTooSoon):
			m.EmailCode("resend_too_soon")
		case errors.Is(err, account.ErrEmailDisabled):
		default:
			m.EmailCode("send_failed")
			log.Error("email code send failed", "err", err)
			return c.Status(fiber.StatusServiceUnavailable).JSON(fiber.Map{"error": "send_failed", "message": "메일을 보내지 못했어요. 잠시 후 다시 시도해 주세요."})
		}
		return sendAccountError(c, log, err)
	})
	codeResult := func(err error) {
		switch {
		case err == nil:
			m.EmailCode("verified")
		case errors.Is(err, account.ErrInvalidCode):
			m.EmailCode("wrong_code")
		case errors.Is(err, account.ErrTooManyAttempts):
			m.EmailCode("too_many_attempts")
		}
	}
	v1.Post("/auth/email/verify", loginLimit, func(c *fiber.Ctx) error {
		var req emailReq
		_ = c.BodyParser(&req)
		st, err := svc.CheckCode(c.UserContext(), req.Email, req.Code)
		codeResult(err)
		if err != nil {
			return sendAccountError(c, log, err)
		}
		return c.JSON(st)
	})
	v1.Post("/auth/email/complete", loginLimit, func(c *fiber.Ctx) error {
		var req emailReq
		_ = c.BodyParser(&req)
		r, err := svc.CompleteEmail(c.UserContext(), req.Email, req.Code, req.Password, req.DisplayName)
		if err != nil {
			return loginFailed(c, "email", err)
		}
		return respond(c, "email", r)
	})
	v1.Post("/auth/email/login", loginLimit, func(c *fiber.Ctx) error {
		var req emailReq
		_ = c.BodyParser(&req)
		r, err := svc.PasswordLogin(c.UserContext(), req.Email, req.Password)
		if err != nil {
			return loginFailed(c, "email", err)
		}
		return respond(c, "email", r)
	})

	authed := func(c *fiber.Ctx) error {
		u, err := svc.Authenticate(c.UserContext(), bearer(c))
		if err != nil {
			return sendAccountError(c, log, err)
		}
		c.Locals("user", u)
		return c.Next()
	}
	user := func(c *fiber.Ctx) store.User { return c.Locals("user").(store.User) }

	v1.Post("/auth/logout", authed, func(c *fiber.Ctx) error {
		_ = svc.Logout(c.UserContext(), bearer(c))
		return c.SendStatus(fiber.StatusNoContent)
	})
	v1.Get("/me", authed, func(c *fiber.Ctx) error {
		me, err := svc.Profile(c.UserContext(), user(c))
		if err != nil {
			return sendAccountError(c, log, err)
		}
		c.Set(fiber.HeaderCacheControl, "no-store")
		return c.JSON(me)
	})
	v1.Delete("/me", authed, func(c *fiber.Ctx) error {
		if err := svc.Delete(c.UserContext(), user(c)); err != nil {
			return sendAccountError(c, log, err)
		}
		m.AccountDeleted()
		refreshUserCounts(c.UserContext(), svc, m)
		log.Info("account deleted by owner", "user_id", user(c).ID)
		return c.SendStatus(fiber.StatusNoContent)
	})
}

// mountAdminUsers adds the member list and staff switch to the admin console.
func mountAdminUsers(g fiber.Router, auth fiber.Handler, m *telemetry.Metrics, log *slog.Logger, svc *account.Service) {
	g.Get("/users", auth, func(c *fiber.Ctx) error {
		list, err := svc.Store.ListUsers(c.UserContext(), strings.TrimSpace(c.Query("q")), 200)
		if err != nil {
			m.DBError("list_users")
			return fiber.NewError(fiber.StatusServiceUnavailable, "database unavailable")
		}
		if list == nil {
			list = []store.UserSummary{}
		}
		counts, _ := svc.Store.CountUsers(c.UserContext())
		type row struct {
			store.UserSummary
			AdFree       bool   `json:"ad_free"`
			AdFreeReason string `json:"ad_free_reason"`
		}
		out := make([]row, len(list))
		for i, u := range list {
			out[i] = row{UserSummary: u}
			switch {
			case u.Role == store.RoleStaff:
				out[i].AdFree, out[i].AdFreeReason = true, "staff"
			case u.Email != "" && svc.AdminEmails[u.Email]:
				out[i].AdFree, out[i].AdFreeReason = true, "admin"
			}
		}
		return c.JSON(fiber.Map{"items": out, "counts": counts})
	})
	g.Patch("/users/:id/role", auth, func(c *fiber.Ctx) error {
		id, err := strconv.ParseInt(c.Params("id"), 10, 64)
		if err != nil {
			return fiber.NewError(fiber.StatusBadRequest, "invalid id")
		}
		var req struct {
			Role string `json:"role"`
		}
		if err := c.BodyParser(&req); err != nil || (req.Role != store.RoleMember && req.Role != store.RoleStaff) {
			return fiber.NewError(fiber.StatusBadRequest, "role must be member or staff")
		}
		if err := svc.Store.SetRole(c.UserContext(), id, req.Role); errors.Is(err, store.ErrNotFound) {
			return fiber.NewError(fiber.StatusNotFound, "user not found")
		} else if err != nil {
			m.DBError("set_role")
			return fiber.NewError(fiber.StatusServiceUnavailable, "database unavailable")
		}
		m.RoleChanged(req.Role)
		refreshUserCounts(c.UserContext(), svc, m)
		log.Info("account role changed", "user_id", id, "role", req.Role, "by", c.Locals("email"))
		return c.JSON(fiber.Map{"id": id, "role": req.Role})
	})
}
