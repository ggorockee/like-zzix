package presets

import (
	_ "embed"
	"encoding/json"
	"fmt"
)

// compositions.json is a copy of mobile/assets/templates/compositions.json (the
// vector compositions built into the app); templates_test.go fails when they drift.
//
//go:embed compositions.json
var templatesRaw []byte

// Template is one composition built into the app. Judging (subjects, elements)
// stays in the app; the database row only carries the text, order and photo.
type Template struct {
	ID       string   `json:"id"`
	Category string   `json:"category"` // app category: basic, travel, pose, special
	Title    string   `json:"title"`
	Tip      string   `json:"tip"`
	Guide    []string `json:"guide"`
	// HasPhoto: the app hides this composition when it is missing from the
	// published list (a reference photo is managed in the admin console).
	HasPhoto bool `json:"photo"`
	Index    int  `json:"-"`
}

// appToStored maps app tab ids to the category ids already stored in the database.
var appToStored = map[string]string{
	"basic":   "full_body",
	"travel":  "cafe",
	"pose":    "look_back",
	"special": "side",
}

// Templates lists the app's built-in compositions in app order.
func Templates() ([]Template, error) {
	var doc struct {
		Items []Template `json:"items"`
	}
	if err := json.Unmarshal(templatesRaw, &doc); err != nil {
		return nil, fmt.Errorf("presets: compositions: %w", err)
	}
	for i := range doc.Items {
		doc.Items[i].Index = i
		if appToStored[doc.Items[i].Category] == "" {
			return nil, fmt.Errorf("presets: composition %q: unknown category %q", doc.Items[i].ID, doc.Items[i].Category)
		}
	}
	return doc.Items, nil
}

// TemplateSortOrder matches the app's default order for compositions (1000 + index),
// so seeding a row does not move it in apps already released.
func TemplateSortOrder(t Template) int { return 1000 + t.Index }

// TemplateDoc builds the stored document for a composition that has no row yet.
// Released apps parse every list item as a photo preset first, which needs 33
// landmarks, so placeholder landmarks are filled in; the app never uses them for
// a composition (judging comes from the built-in template).
func TemplateDoc(t Template, landmarks [][3]float64) (json.RawMessage, error) {
	guide := t.Guide
	if guide == nil {
		guide = []string{}
	}
	return json.Marshal(map[string]any{
		"id":           t.ID,
		"category":     appToStored[t.Category],
		"title":        t.Title,
		"tip":          t.Tip,
		"guide":        guide,
		"aspect_ratio": "3:4",
		"camera":       map[string]float64{"pitch_deg": 0, "roll_deg": 0},
		"pose":         map[string]any{"format": "blazepose33", "coord": "normalized", "landmarks": landmarks},
		"outline":      []any{},
		"sort_order":   TemplateSortOrder(t),
	})
}

// PlaceholderLandmarks returns the landmarks of the first embedded preset.
func PlaceholderLandmarks() ([][3]float64, error) {
	c, err := Load()
	if err != nil {
		return nil, err
	}
	return c.items[0].Pose.Landmarks, nil
}
