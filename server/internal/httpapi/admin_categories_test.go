package httpapi

import (
	"strings"
	"testing"
)

// 탭 추가 → 그 탭에 구도(판정 정보 포함) 저장·공개 → 앱 목록에 탭과 구도 → 숨기면 빠짐 → 구도가 있으면 삭제 거부
func TestAdminCategoriesAndComposition(t *testing.T) {
	e := newAdminEnv(t)
	e.login(t, "boss@example.com")

	if res, b := e.do(t, "POST", "/admin/v1/categories", `{"id":"cafe-space","name":"카페","sort_order":15,"visible":true}`); res.StatusCode != 201 {
		t.Fatalf("create tab: %d %s", res.StatusCode, b)
	}
	if res, _ := e.do(t, "POST", "/admin/v1/categories", `{"id":"cafe-space","name":"카페","sort_order":15,"visible":true}`); res.StatusCode != 409 {
		t.Fatalf("duplicate tab: %d", res.StatusCode)
	}
	if res, _ := e.do(t, "POST", "/admin/v1/categories", `{"id":"x","name":"열세글자가넘는아주긴탭이름입니다","visible":true}`); res.StatusCode != 422 {
		t.Fatalf("long name: %d", res.StatusCode)
	}

	comp := `"composition":{"elements":[{"type":"grid","cols":3,"rows":3}],` +
		`"subjects":[{"detect":"face","anchor":[0.33,0.4],"radius":0.06,"size":[0.12,0.22]}],"angle":{"elevation_min":-5,"elevation_max":5}}`
	doc := strings.Replace(validDoc("cafe-window", "창가 자리"), `"category":"side"`, `"category":"cafe-space"`, 1)
	doc = strings.TrimSuffix(doc, "}") + "," + comp + "}"
	if res, b := e.do(t, "POST", "/admin/v1/presets", `{"doc":`+doc+`,"sort_order":1}`); res.StatusCode != 201 {
		t.Fatalf("create composition: %d %s", res.StatusCode, b)
	}
	bad := strings.Replace(doc, `"detect":"face"`, `"detect":"hand"`, 1)
	if res, _ := e.do(t, "PUT", "/admin/v1/presets/cafe-window", `{"doc":`+bad+`,"sort_order":1}`); res.StatusCode != 422 {
		t.Fatalf("bad composition: %d", res.StatusCode)
	}
	unknown := strings.Replace(validDoc("nowhere", "x"), `"category":"side"`, `"category":"no-tab"`, 1)
	if res, _ := e.do(t, "POST", "/admin/v1/presets", `{"doc":`+unknown+`}`); res.StatusCode != 422 {
		t.Fatalf("unknown tab: %d", res.StatusCode)
	}
	if res, _ := e.do(t, "PATCH", "/admin/v1/presets/cafe-window/status", `{"status":"published"}`); res.StatusCode != 200 {
		t.Fatalf("publish: %d", res.StatusCode)
	}

	_, pub := e.do(t, "GET", "/v1/presets", "")
	if !strings.Contains(pub, `{"id":"cafe-space","name":"카페"}`) || !strings.Contains(pub, `"cafe-window"`) || !strings.Contains(pub, `"detect":"face"`) {
		t.Fatalf("public list: %s", pub)
	}
	// 탭 순서: sort_order 15 → 기본/인물(10) 다음
	if strings.Index(pub, `"full_body"`) > strings.Index(pub, `"cafe-space","name"`) {
		t.Fatal("tab order")
	}
	if _, list := e.do(t, "GET", "/admin/v1/categories", ""); !strings.Contains(list, `"id":"cafe-space","name":"카페","sort_order":15,"visible":true`) || !strings.Contains(list, `"count":1,"builtin":false`) {
		t.Fatalf("admin list: %s", list)
	}

	// 숨기면 탭도 구도도 앱에 안 보임
	if res, _ := e.do(t, "PUT", "/admin/v1/categories/cafe-space", `{"id":"cafe-space","name":"카페","sort_order":15,"visible":false}`); res.StatusCode != 200 {
		t.Fatalf("hide: %d", res.StatusCode)
	}
	if _, pub := e.do(t, "GET", "/v1/presets", ""); strings.Contains(pub, "cafe-space") || strings.Contains(pub, "cafe-window") {
		t.Fatalf("hidden tab still public: %s", pub)
	}

	// 구도가 있는 탭, 기본 탭은 삭제 거부. 비우면 삭제
	if res, _ := e.do(t, "DELETE", "/admin/v1/categories/cafe-space", ""); res.StatusCode != 409 {
		t.Fatalf("delete non-empty: %d", res.StatusCode)
	}
	if res, _ := e.do(t, "DELETE", "/admin/v1/categories/side", ""); res.StatusCode != 409 {
		t.Fatalf("delete builtin: %d", res.StatusCode)
	}
	if res, _ := e.do(t, "DELETE", "/admin/v1/presets/cafe-window", ""); res.StatusCode != 200 {
		t.Fatalf("delete preset: %d", res.StatusCode)
	}
	if res, _ := e.do(t, "DELETE", "/admin/v1/categories/cafe-space", ""); res.StatusCode != 200 {
		t.Fatalf("delete tab: %d", res.StatusCode)
	}
}
