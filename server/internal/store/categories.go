package store

import (
	"context"
	"time"
)

// Category is one tab of the app's composition list.
type Category struct {
	ID        string    `json:"id"`
	Name      string    `json:"name"`
	SortOrder int       `json:"sort_order"`
	Visible   bool      `json:"visible"`
	UpdatedAt time.Time `json:"updated_at"`
	UpdatedBy string    `json:"updated_by"`
}

// BuiltinCategories are the tabs released apps know by id (seeded by
// migration 0003). They can be renamed or hidden but never deleted.
var BuiltinCategories = []Category{
	{ID: "full_body", Name: "기본/인물", SortOrder: 10, Visible: true},
	{ID: "cafe", Name: "배경/여행", SortOrder: 20, Visible: true},
	{ID: "look_back", Name: "포즈/느낌", SortOrder: 30, Visible: true},
	{ID: "side", Name: "특수/2인", SortOrder: 40, Visible: true},
}

// IsBuiltinCategory reports whether id is one of BuiltinCategories.
func IsBuiltinCategory(id string) bool {
	for _, c := range BuiltinCategories {
		if c.ID == id {
			return true
		}
	}
	return false
}

// Categories stores the tabs.
type Categories interface {
	// ListCategories returns every tab in display order (sort_order, then id).
	ListCategories(ctx context.Context) ([]Category, error)
	// CreateCategory adds a tab; ErrExists if the id is taken.
	CreateCategory(ctx context.Context, c Category, by string) error
	// UpdateCategory changes the name, order and visibility.
	UpdateCategory(ctx context.Context, c Category, by string) error
	DeleteCategory(ctx context.Context, id string) error
}
