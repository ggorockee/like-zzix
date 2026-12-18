package httpapi

import (
	"encoding/json"
	"errors"
	"log/slog"
	"strings"
	"unicode/utf8"

	"github.com/gofiber/fiber/v2"

	"github.com/ggorockee/like-zzix/server/internal/catalog"
	"github.com/ggorockee/like-zzix/server/internal/presets"
	"github.com/ggorockee/like-zzix/server/internal/store"
	"github.com/ggorockee/like-zzix/server/internal/telemetry"
)

type categoryRow struct {
	store.Category
	Count   int  `json:"count"`
	Builtin bool `json:"builtin"`
}

// mountAdminCategories: 앱 구도 목록의 탭 (추가·이름·순서·숨김·삭제).
// 처음 4개 탭은 옛 앱이 id로 알고 있어 지울 수 없고 숨기기만 된다.
func mountAdminCategories(g fiber.Router, auth fiber.Handler, holder *catalog.Holder, m *telemetry.Metrics, log *slog.Logger, st store.Store) {
	g.Get("/categories", auth, func(c *fiber.Ctx) error {
		cats, err := st.ListCategories(c.UserContext())
		if err != nil {
			m.DBError("list_categories")
			return fiber.NewError(fiber.StatusServiceUnavailable, "database unavailable")
		}
		counts, err := categoryCounts(c, st)
		if err != nil {
			m.DBError("list_presets")
			return fiber.NewError(fiber.StatusServiceUnavailable, "database unavailable")
		}
		out := make([]categoryRow, len(cats))
		for i, cat := range cats {
			out[i] = categoryRow{Category: cat, Count: counts[cat.ID], Builtin: store.IsBuiltinCategory(cat.ID)}
		}
		return c.JSON(fiber.Map{"items": out})
	})
	g.Post("/categories", auth, func(c *fiber.Ctx) error {
		cat, err := parseCategory(c)
		if err != nil {
			return err
		}
		err = st.CreateCategory(c.UserContext(), cat, email(c))
		if errors.Is(err, store.ErrExists) {
			return fiber.NewError(fiber.StatusConflict, "category id already exists")
		}
		if err != nil {
			m.DBError("create_category")
			return fiber.NewError(fiber.StatusServiceUnavailable, "database unavailable")
		}
		return changed(c, holder, m, log, "category_create", cat.ID, fiber.StatusCreated)
	})
	g.Put("/categories/:id", auth, func(c *fiber.Ctx) error {
		cat, err := parseCategory(c)
		if err != nil {
			return err
		}
		if cat.ID != c.Params("id") {
			return fiber.NewError(fiber.StatusBadRequest, "id must match the path (ids cannot be renamed)")
		}
		if err := st.UpdateCategory(c.UserContext(), cat, email(c)); err != nil {
			if errors.Is(err, store.ErrNotFound) {
				return fiber.NewError(fiber.StatusNotFound, "category not found")
			}
			m.DBError("update_category")
			return fiber.NewError(fiber.StatusServiceUnavailable, "database unavailable")
		}
		return changed(c, holder, m, log, "category_update", cat.ID, fiber.StatusOK)
	})
	g.Delete("/categories/:id", auth, func(c *fiber.Ctx) error {
		id := c.Params("id")
		if store.IsBuiltinCategory(id) {
			return fiber.NewError(fiber.StatusConflict, "기본 탭은 지울 수 없습니다. 숨기기를 쓰세요.")
		}
		counts, err := categoryCounts(c, st)
		if err != nil {
			m.DBError("list_presets")
			return fiber.NewError(fiber.StatusServiceUnavailable, "database unavailable")
		}
		if counts[id] > 0 {
			return fiber.NewError(fiber.StatusConflict, "이 탭에 구도가 있어 지울 수 없습니다. 구도를 다른 탭으로 옮기세요.")
		}
		if err := st.DeleteCategory(c.UserContext(), id); err != nil {
			if errors.Is(err, store.ErrNotFound) {
				return fiber.NewError(fiber.StatusNotFound, "category not found")
			}
			m.DBError("delete_category")
			return fiber.NewError(fiber.StatusServiceUnavailable, "database unavailable")
		}
		return changed(c, holder, m, log, "category_delete", id, fiber.StatusOK)
	})
}

func parseCategory(c *fiber.Ctx) (store.Category, error) {
	var cat store.Category
	if err := json.Unmarshal(c.Body(), &cat); err != nil {
		return cat, fiber.NewError(fiber.StatusBadRequest, "body must be {id, name, sort_order, visible}")
	}
	cat.Name = strings.TrimSpace(cat.Name)
	switch {
	case !presets.ValidID(cat.ID):
		return cat, fiber.NewError(fiber.StatusUnprocessableEntity, "id must be a lowercase slug (a-z, 0-9, -)")
	case cat.Name == "" || utf8.RuneCountInString(cat.Name) > 12:
		return cat, fiber.NewError(fiber.StatusUnprocessableEntity, "탭 이름은 1~12글자입니다")
	}
	return cat, nil
}

// categoryCounts counts presets (drafts included) per category.
func categoryCounts(c *fiber.Ctx, st store.Store) (map[string]int, error) {
	list, err := st.ListPresets(c.UserContext(), false)
	if err != nil {
		return nil, err
	}
	counts := map[string]int{}
	for _, p := range list {
		var d struct {
			Category string `json:"category"`
		}
		_ = json.Unmarshal(p.Doc, &d)
		counts[d.Category]++
	}
	return counts, nil
}

// categoryIDs is the set of existing category ids (for preset validation).
func categoryIDs(c *fiber.Ctx, st store.Store) (map[string]bool, error) {
	cats, err := st.ListCategories(c.UserContext())
	if err != nil {
		return nil, err
	}
	ids := map[string]bool{}
	for _, cat := range cats {
		ids[cat.ID] = true
	}
	return ids, nil
}
