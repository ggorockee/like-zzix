package presets

import (
	"encoding/json"
	"strings"
	"testing"
)

// 앱에 내장된 구도 23개가 모두 같은 검사를 통과해야 관리자에서 만든 구도와 같은 모양이라고 할 수 있다
func TestBuiltinCompositionsPass(t *testing.T) {
	var doc struct {
		Items []json.RawMessage `json:"items"`
	}
	if err := json.Unmarshal(templatesRaw, &doc); err != nil {
		t.Fatal(err)
	}
	for i, item := range doc.Items {
		if err := ValidateComposition(item); err != nil {
			t.Errorf("item %d: %v", i, err)
		}
	}
}

func TestCompositionRejects(t *testing.T) {
	cases := map[string]string{
		"no subject":    `{"elements":[],"subjects":[]}`,
		"bad detect":    `{"subjects":[{"detect":"hand"}]}`,
		"face no size":  `{"subjects":[{"detect":"face","anchor":[0.5,0.4],"radius":0.06}]}`,
		"size min>=max": `{"subjects":[{"detect":"face","anchor":[0.5,0.4],"radius":0.06,"size":[0.2,0.1]}]}`,
		"bad gaze":      `{"subjects":[{"detect":"face","anchor":[0.5,0.4],"radius":0.06,"size":[0.1,0.2],"gaze":"up"}]}`,
		"body upside":   `{"subjects":[{"detect":"body","head":[0.5,0.9],"bottom":[0.5,0.2],"span":"feet"}]}`,
		"unknown type":  `{"subjects":[{"detect":"face","anchor":[0.5,0.4],"radius":0.06,"size":[0.1,0.2]}],"elements":[{"type":"star"}]}`,
		"line 1 point":  `{"subjects":[{"detect":"face","anchor":[0.5,0.4],"radius":0.06,"size":[0.1,0.2]}],"elements":[{"type":"line","points":[[0,0]]}]}`,
		"far point":     `{"subjects":[{"detect":"face","anchor":[3,0.4],"radius":0.06,"size":[0.1,0.2]}]}`,
		"angle swapped": `{"subjects":[{"detect":"face","anchor":[0.5,0.4],"radius":0.06,"size":[0.1,0.2]}],"angle":{"elevation_min":5,"elevation_max":-5}}`,
	}
	for name, raw := range cases {
		if err := ValidateComposition(json.RawMessage(raw)); err == nil {
			t.Errorf("%s: expected error", name)
		}
	}
}

// 관리자 탭 목록이 응답에 실리고, 목록에 없는 탭의 프리셋은 거부된다
func TestBuildWithTabs(t *testing.T) {
	_, items, err := Embedded()
	if err != nil {
		t.Fatal(err)
	}
	tabs := append(DefaultTabs(), Tab{ID: "cafe-space", Name: "카페"})
	c, err := BuildWithTabs("v", items, nil, tabs)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(c.ListJSON()), `{"id":"cafe-space","name":"카페"}`) {
		t.Fatalf("tabs missing in list: %s", c.ListJSON()[:200])
	}
	if _, err := BuildWithTabs("v", items, nil, []Tab{{ID: "cafe-space", Name: "카페"}}); err == nil {
		t.Fatal("presets outside the tab list must be rejected")
	}
}
