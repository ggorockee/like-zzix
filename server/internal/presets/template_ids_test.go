package presets_test

import (
	"testing"

	"github.com/ggorockee/like-zzix/server/internal/presets"
	"github.com/ggorockee/like-zzix/server/internal/telemetry"
)

// Per-preset metrics allowlist every app composition.
func TestTelemetryTemplateIDsMatchCompositions(t *testing.T) {
	ts, err := presets.Templates()
	if err != nil {
		t.Fatal(err)
	}
	if len(ts) != len(telemetry.TemplateIDs) {
		t.Fatalf("compositions %d, telemetry.TemplateIDs %d", len(ts), len(telemetry.TemplateIDs))
	}
	for _, tpl := range ts {
		if !telemetry.TemplateIDs[tpl.ID] {
			t.Fatalf("telemetry.TemplateIDs is missing %s", tpl.ID)
		}
	}
}
