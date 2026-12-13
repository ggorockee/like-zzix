// Package httpapi wires the public HTTP API and the separate /metrics app.
package httpapi

import (
	_ "embed"
	"errors"
	"log/slog"
	"strings"
	"time"

	"github.com/gofiber/adaptor/v2"
	"github.com/gofiber/fiber/v2"
	"github.com/gofiber/fiber/v2/middleware/recover"
	"github.com/prometheus/client_golang/prometheus/promhttp"

	"github.com/ggorockee/like-zzix/server/internal/account"
	"github.com/ggorockee/like-zzix/server/internal/catalog"
	"github.com/ggorockee/like-zzix/server/internal/store"
	"github.com/ggorockee/like-zzix/server/internal/telemetry"
)

// Options configures New.
type Options struct {
	Metrics *telemetry.Metrics
	Log     *slog.Logger
	// Store serves preset images; nil in static (embedded) mode.
	Store store.Store
	// Admin enables /admin/v1; nil disables the admin API.
	Admin *AdminOptions
	// Accounts enables app member login (/v1/auth/*, /v1/me) and the admin user list; nil disables them.
	Accounts *account.Service
}

// maxEventsBody bounds POST /v1/events (the app body limit is raised for image uploads).
const maxEventsBody = 16 * 1024

type eventsRequest struct {
	Events []struct {
		Name   string `json:"name"`
		Count  int    `json:"count"`
		Preset string `json:"preset"`
	} `json:"events"`
}

// appAdsTxt must match the AdMob publisher (woohalabs.com/app-ads.txt).
const appAdsTxt = "google.com, pub-8516861197467665, DIRECT, f08c47fec0942fa0\n"

//go:embed privacy.html
var privacyHTML []byte

//go:embed support.html
var supportHTML []byte

//go:embed account_delete.html
var accountDeleteHTML []byte

// New builds the public API (and the admin API when opt.Admin is set).
func New(holder *catalog.Holder, opt Options) *fiber.App {
	if opt.Metrics == nil {
		opt.Metrics = telemetry.New("dev", "none")
	}
	if opt.Log == nil {
		opt.Log = slog.Default()
	}
	m := opt.Metrics

	app := fiber.New(fiber.Config{
		AppName:               "like-zzix",
		DisableStartupMessage: true,
		// Admin image uploads need up to maxImageBytes; /v1/events checks its own smaller limit.
		BodyLimit: maxImageBytes + 64*1024,
		// Fiber reuses buffers; Immutable keeps route/header strings safe to use
		// as Prometheus labels after the handler returns.
		Immutable: true,
		ErrorHandler: func(c *fiber.Ctx, err error) error {
			code := fiber.StatusInternalServerError
			if e, ok := err.(*fiber.Error); ok {
				code = e.Code
			}
			return c.Status(code).JSON(fiber.Map{"error": err.Error()})
		},
	})
	app.Use(recover.New())
	app.Use(observe(m, opt.Log))
	if opt.Admin != nil {
		opt.Admin.accounts = opt.Accounts
		mountAdmin(app, holder, m, opt.Log, opt.Admin)
	}
	if opt.Accounts != nil {
		mountAccounts(app, m, opt.Log, opt.Accounts)
	}

	// 스토어에 적은 개발자 사이트 주소로 들어오면 고객지원 페이지로
	app.Get("/", func(c *fiber.Ctx) error { return c.Redirect("/support", fiber.StatusFound) })
	// AdMob 크롤러용: 이 앱의 광고 판매자 (게시자 ID는 공개 정보)
	app.Get("/app-ads.txt", func(c *fiber.Ctx) error {
		c.Set(fiber.HeaderContentType, "text/plain; charset=utf-8")
		return c.SendString(appAdsTxt)
	})
	app.Get("/healthz", func(c *fiber.Ctx) error { return c.SendString("ok") })
	// Presets are embedded and validated at startup, so readiness only means "serving".
	app.Get("/readyz", func(c *fiber.Ctx) error { return c.SendString("ok") })

	v1 := app.Group("/v1")
	v1.Get("/presets", func(c *fiber.Ctx) error {
		catalog := holder.Current()
		c.Set(fiber.HeaderETag, catalog.ETag())
		c.Set(fiber.HeaderCacheControl, "public, max-age=300")
		if matchETag(c.Get(fiber.HeaderIfNoneMatch), catalog.ETag()) {
			return c.SendStatus(fiber.StatusNotModified)
		}
		c.Set(fiber.HeaderContentType, fiber.MIMEApplicationJSONCharsetUTF8)
		return c.Send(catalog.ListJSON())
	})
	v1.Get("/presets/:id", func(c *fiber.Ctx) error {
		body, ok := holder.Current().Get(c.Params("id"))
		if !ok {
			return fiber.NewError(fiber.StatusNotFound, "preset not found")
		}
		c.Set(fiber.HeaderCacheControl, "public, max-age=300")
		c.Set(fiber.HeaderContentType, fiber.MIMEApplicationJSONCharsetUTF8)
		return c.Send(body)
	})
	v1.Get("/presets/:id/image", func(c *fiber.Ctx) error {
		id := c.Params("id")
		// 공개된 프리셋의 사진만 제공 (초안 사진은 관리자 API로만)
		if opt.Store == nil || !holder.Current().Has(id) {
			return fiber.NewError(fiber.StatusNotFound, "image not found")
		}
		return sendImage(c, opt.Store, m, id)
	})
	v1.Get("/categories", func(c *fiber.Ctx) error {
		c.Set(fiber.HeaderCacheControl, "public, max-age=300")
		return c.JSON(fiber.Map{"items": holder.Current().Categories()})
	})
	v1.Post("/events", func(c *fiber.Ctx) error {
		if len(c.Body()) > maxEventsBody {
			m.EventRejected("batch_size")
			return fiber.NewError(fiber.StatusRequestEntityTooLarge, "events batch too large")
		}
		catalog := holder.Current()
		var req eventsRequest
		if err := c.BodyParser(&req); err != nil {
			m.EventRejected("malformed")
			return fiber.NewError(fiber.StatusBadRequest, "malformed body")
		}
		if len(req.Events) == 0 || len(req.Events) > telemetry.MaxEventsPerBatch {
			m.EventRejected("batch_size")
			return fiber.NewError(fiber.StatusBadRequest, "invalid batch size")
		}
		platform := c.Get("X-App-Platform")
		accepted := 0
		for _, e := range req.Events {
			switch {
			case !telemetry.AllowedEvents[e.Name]:
				m.EventRejected("unknown_event")
			case e.Count < 1 || e.Count > telemetry.MaxEventCount:
				m.EventRejected("invalid_count")
			default:
				m.AppEvent(e.Name, platform, e.Count)
				// Per-preset funnel only for known presets (bounded labels).
				if telemetry.PresetEvents[e.Name] && (catalog.Has(e.Preset) || telemetry.TemplateIDs[e.Preset]) {
					m.PresetEvent(e.Name, e.Preset, e.Count)
				}
				accepted++
			}
		}
		return c.Status(fiber.StatusAccepted).JSON(fiber.Map{"accepted": accepted})
	})

	app.Get("/privacy", func(c *fiber.Ctx) error {
		c.Set(fiber.HeaderContentType, fiber.MIMETextHTMLCharsetUTF8)
		c.Set(fiber.HeaderCacheControl, "public, max-age=3600")
		return c.Send(privacyHTML)
	})

	// Google Play "계정 삭제 URL": 앱 밖에서 삭제를 요청하는 방법
	app.Get("/account-delete", func(c *fiber.Ctx) error {
		c.Set(fiber.HeaderContentType, fiber.MIMETextHTMLCharsetUTF8)
		c.Set(fiber.HeaderCacheControl, "public, max-age=3600")
		return c.Send(accountDeleteHTML)
	})

	// 스토어 등록 "지원 URL"
	app.Get("/support", func(c *fiber.Ctx) error {
		c.Set(fiber.HeaderContentType, fiber.MIMETextHTMLCharsetUTF8)
		c.Set(fiber.HeaderCacheControl, "public, max-age=3600")
		return c.Send(supportHTML)
	})

	return app
}

// sendImage writes a stored image with long caching when the request carries
// the current version (?v=<etag>), short caching otherwise.
func sendImage(c *fiber.Ctx, s store.Store, m *telemetry.Metrics, id string) error {
	img, err := s.GetImage(c.UserContext(), id)
	if errors.Is(err, store.ErrNotFound) {
		return fiber.NewError(fiber.StatusNotFound, "image not found")
	}
	if err != nil {
		m.DBError("get_image")
		return fiber.NewError(fiber.StatusServiceUnavailable, "image unavailable")
	}
	etag := `"` + img.ETag + `"`
	c.Set(fiber.HeaderETag, etag)
	if c.Query("v") == img.ETag {
		c.Set(fiber.HeaderCacheControl, "public, max-age=31536000, immutable")
	} else {
		c.Set(fiber.HeaderCacheControl, "public, max-age=300")
	}
	if matchETag(c.Get(fiber.HeaderIfNoneMatch), etag) {
		return c.SendStatus(fiber.StatusNotModified)
	}
	c.Set(fiber.HeaderContentType, img.Type)
	return c.Send(img.Data)
}

// NewMetricsApp serves /metrics on its own port (not routed by the VirtualService).
func NewMetricsApp(m *telemetry.Metrics) *fiber.App {
	app := fiber.New(fiber.Config{AppName: "like-zzix-metrics", DisableStartupMessage: true})
	app.Get("/metrics", adaptor.HTTPHandler(promhttp.HandlerFor(m.Registry, promhttp.HandlerOpts{})))
	return app
}

func matchETag(header, etag string) bool {
	for _, v := range strings.Split(header, ",") {
		v = strings.TrimSpace(strings.TrimPrefix(strings.TrimSpace(v), "W/"))
		if v == etag || v == "*" {
			return true
		}
	}
	return false
}

func observe(m *telemetry.Metrics, log *slog.Logger) fiber.Handler {
	return func(c *fiber.Ctx) error {
		start := time.Now()
		m.InFlight(1)
		defer m.InFlight(-1)

		err := c.Next()

		status := c.Response().StatusCode()
		if err != nil {
			status = fiber.StatusInternalServerError
			if e, ok := err.(*fiber.Error); ok {
				status = e.Code
			}
		}

		route := c.Route().Path
		if route == "" || route == "/" && c.Path() != "/" {
			route = "unmatched"
		}
		elapsed := time.Since(start)
		m.HTTP(c.Method(), route, status, elapsed.Seconds())

		if strings.HasPrefix(route, "/v1/") {
			m.AppRequest(c.Get("X-App-Platform"), c.Get("X-App-Version"))
		}
		if route != "/healthz" && route != "/readyz" {
			level := slog.LevelInfo
			if status >= 500 {
				level = slog.LevelError
			} else if status >= 400 {
				level = slog.LevelWarn
			}
			log.Log(c.UserContext(), level, "http request",
				"method", c.Method(), "route", route, "status", status,
				"duration_ms", elapsed.Milliseconds(),
				"platform", telemetry.NormalizePlatform(c.Get("X-App-Platform")),
				"app_version", telemetry.NormalizeVersion(c.Get("X-App-Version")))
		}
		return err
	}
}
