package telemetry

// AllowedEvents is the allowlist for POST /v1/events. It must match the app's
// AppEvent enum (mobile/lib/services/telemetry_service.dart). Unknown names are
// rejected rather than recorded, which keeps label cardinality fixed.
var AllowedEvents = map[string]bool{
	"app_open":                 true, // 앱 실행 (스플래시 통과)
	"preset_selected":          true, // 프리셋 선택
	"perfect_match":            true, // 초록불("지금 찍으세요!") 진입
	"photo_saved":              true, // 촬영 후 갤러리 저장 성공
	"photo_save_failed":        true, // 저장 실패 (권한 거부 포함)
	"camera_unavailable":       true, // 카메라가 없거나 목록을 못 읽음 (1.0.0+6 이하는 모든 실패를 이 이름으로 보냄)
	"camera_permission_denied": true, // 카메라 권한 거부
	"camera_failed":            true, // 권한은 있는데 카메라 열기 실패
	"gallery_opened":           true, // 갤러리 버튼/스낵바 "보기"
	"update_prompt_shown":      true, // 선택 업데이트 팝업 노출
	"force_update_shown":       true, // 강제 업데이트 팝업 노출
	"update_accepted":          true, // 업데이트 버튼 → 스토어 이동
	"update_dismissed":         true, // 선택 업데이트 "나중에"
	"guide_locked":             true, // 가이드 잠금 (촬영자에게 폰 전달)
	"auto_captured":            true, // 자동 촬영 작동
	"volume_captured":          true, // 볼륨 버튼 촬영
	"ad_native_shown":          true, // 구도 목록 네이티브 광고 표시
	"ad_interstitial_shown":    true, // 저장 N회 전면 광고 표시
	"ad_load_failed":           true, // 광고 로드 실패
	"size_matched":             true, // "지금 크기로" (앞뒤로 못 움직일 때 목표 크기 변경, 1.1.0+)
	"zoom_hint_used":           true, // 거리 안내 대신 나온 "N배로" 줌 버튼 사용 (1.1.0+)
	"whats_new_shown":          true, // 업데이트 후 "새로워진 점" 카드 (1.1.0+)
	"filter_selected":          true, // 카메라 색감 필터 바꿈 (1.2.0 만, 1.2.1 에서 필터 제거)
	"filter_photo_saved":       true, // 색감 필터를 입혀 저장 성공 (1.2.0 만)
	"filter_failed":            true, // 카메라 효과(색감 필터·뷰티) 처리 실패: 미리보기 준비·그리기·얼굴 인식·피부 영역, 사진 (사진은 효과 없이 저장됨, 1.2.0 부터)
	"beauty_selected":          true, // 뷰티(피부 보정) 세기 바꿈 (1.2.1 부터)
	"beauty_photo_saved":       true, // 뷰티를 켜고 저장 성공 (1.2.1 부터)
	"login_failed_google":      true, // 서버에 오기 전에 휴대폰에서 실패한 Google 로그인: 앱 서명 지문 미등록 등 (1.2.2 부터)
	"login_failed_apple":       true, // 위와 같음, Apple
	"login_failed_kakao":       true, // 위와 같음, 카카오 (키 해시 미등록 등)
	"login_cancelled":          true, // 로그인 창을 닫음. 원인 모를 실패가 취소로 올 수도 있어 함께 셈 (1.2.2 부터)
}

// PresetEvents may carry a "preset" field and are also counted per preset.
var PresetEvents = map[string]bool{
	"preset_selected": true,
	"perfect_match":   true,
	"photo_saved":     true,
	"guide_locked":    true,
	"size_matched":    true,
}

// TemplateIDs are the composition templates bundled in the app
// (mobile/assets/templates/compositions.json). They are not in the catalog, so
// they are allowlisted here to be counted per preset like catalog presets.
var TemplateIDs = map[string]bool{
	"cmp-center":         true,
	"cmp-thirds":         true,
	"cmp-symmetry":       true,
	"cmp-circle":         true,
	"cmp-ascending":      true,
	"cmp-triangle":       true,
	"cmp-s-pose":         true,
	"cmp-vanishing":      true,
	"cmp-foreground":     true,
	"cmp-two-depth":      true,
	"cmp-mirror":         true,
	"cmp-tight":          true,
	"cmp-negative-space": true,
	"cmp-frame":          true,
	"cmp-descending":     true,
	"cmp-leading":        true,
	"cmp-pattern":        true,
	"cmp-gaze-room":      true,
	"cmp-two-height":     true,
	"cmp-full-body":      true,
	"cmp-cafe":           true,
	"cmp-landscape":      true,
	"cmp-sitting":        true,
}

const (
	// MaxEventsPerBatch bounds one request; the app sends one entry per (event, preset).
	MaxEventsPerBatch = 40
	// MaxEventCount bounds a single entry's count so a bad client cannot skew totals.
	MaxEventCount = 500
)
