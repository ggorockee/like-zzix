package presets

import (
	"bytes"
	"os"
	"testing"
)

// The server copy must match the app's built-in compositions.
func TestTemplatesMatchMobileAsset(t *testing.T) {
	mobile, err := os.ReadFile("../../../mobile/assets/templates/compositions.json")
	if err != nil {
		t.Skipf("mobile asset not found (server built alone): %v", err)
	}
	if !bytes.Equal(mobile, templatesRaw) {
		t.Fatal("server/internal/presets/compositions.json differs from mobile/assets/templates/compositions.json; copy the mobile file")
	}
}

func TestTemplateDocIsValidPreset(t *testing.T) {
	ts, err := Templates()
	if err != nil {
		t.Fatal(err)
	}
	if len(ts) == 0 {
		t.Fatal("no templates")
	}
	lm, err := PlaceholderLandmarks()
	if err != nil {
		t.Fatal(err)
	}
	for _, tpl := range ts {
		doc, err := TemplateDoc(tpl, lm)
		if err != nil {
			t.Fatal(err)
		}
		p, err := Validate(doc)
		if err != nil {
			t.Fatalf("%s: %v", tpl.ID, err)
		}
		if p.SortOrder != 1000+tpl.Index {
			t.Fatalf("%s: sort order %d", tpl.ID, p.SortOrder)
		}
	}
}

func TestHiddenIsListed(t *testing.T) {
	c, err := BuildWithHidden("v", nil, []string{"cmp-frame"})
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(c.ListJSON(), []byte(`"hidden":["cmp-frame"]`)) {
		t.Fatalf("hidden missing: %s", c.ListJSON())
	}
	empty, _ := Build("v", nil)
	if !bytes.Contains(empty.ListJSON(), []byte(`"hidden":[]`)) {
		t.Fatalf("hidden must be an empty array: %s", empty.ListJSON())
	}
}
