/** 앱·서버와 같은 프리셋 스키마 (claudedocs/2-설계/2.1-모바일-앱-설계.md 5장) */
export interface PresetDoc {
  id: string
  category: string
  title: string
  tip: string
  guide: string[]
  aspect_ratio: string
  camera: { pitch_deg: number, roll_deg: number }
  pose: { format: 'blazepose33', coord: 'normalized', landmarks: [number, number, number][] }
  outline: [number, number][]
  sort_order: number
  reference_asset?: string
  updated_at?: string
  /** 관리자에서 사진으로 만든 구도의 판정 정보 (utils/composition.ts) */
  composition?: import('./composition').Composition
  [key: string]: unknown
}

/** 서버 관리자 API의 프리셋 행 */
export interface PresetRow {
  id: string
  doc: PresetDoc
  status: 'draft' | 'published'
  sort_order: number
  image_etag?: string
  image_type?: string
  updated_at: string
  updated_by: string
}

// 기본 탭 4개 (서버 탭 목록을 불러오기 전에 쓰는 이름). 탭은 관리자 "탭" 화면에서 관리한다
export const CATEGORY_LABELS: Record<string, string> = {
  full_body: '기본/인물',
  cafe: '배경/여행',
  look_back: '포즈/느낌',
  side: '특수/2인'
}

export const ID_PATTERN = /^[a-z0-9][a-z0-9-]{0,62}$/

/** 가로세로 픽셀 → "가로:세로" (최대공약수로 약분) */
export function aspectRatioOf(width: number, height: number): string {
  const gcd = (a: number, b: number): number => (b === 0 ? a : gcd(b, a % b))
  const g = gcd(width, height) || 1
  return `${width / g}:${height / g}`
}

export function emptyDoc(): PresetDoc {
  return {
    id: '',
    category: 'full_body',
    title: '',
    tip: '',
    guide: [''],
    aspect_ratio: '3:4',
    camera: { pitch_deg: 0, roll_deg: 0 },
    pose: { format: 'blazepose33', coord: 'normalized', landmarks: [] },
    outline: [],
    sort_order: 100
  }
}

/** 저장 전 정리: 빈 가이드 단계 제거, 서버가 붙이는 필드 제외 */
export function toSaveDoc(doc: PresetDoc): PresetDoc {
  const out: PresetDoc = { ...doc, guide: doc.guide.map(s => s.trim()).filter(Boolean) }
  delete out.reference_url
  delete out.updated_at
  return out
}

/** 저장 가능 여부 (서버 검증과 같은 기준을 먼저 화면에서 안내). categories = 있는 탭 id */
export function validateDoc(doc: PresetDoc, isNew: boolean, categories: string[] = Object.keys(CATEGORY_LABELS)): string[] {
  const errors: string[] = []
  if (isNew && !ID_PATTERN.test(doc.id)) errors.push('ID는 영문 소문자·숫자·하이픈(-)만 쓸 수 있습니다.')
  if (!doc.title.trim()) errors.push('제목을 입력해 주세요.')
  if (!categories.includes(doc.category)) errors.push('탭(카테고리)을 선택해 주세요.')
  if (doc.pose.landmarks.length !== 33) errors.push('사진을 올려 포즈(관절 33개)를 추출해 주세요.')
  return errors
}

/** 앱에 내장된 구도 (서버 /admin/v1/config의 templates) */
export interface AppTemplate { id: string, has_photo: boolean }

export type PresetKind = 'template-photo' | 'template' | 'photo'

export interface AppVisibility {
  kind: PresetKind
  /** 종류 이름 (구도·사진 프리셋) */
  kindLabel: string
  /** 지금 앱에 보이는지 */
  visible: boolean
  label: string
  color: 'success' | 'neutral' | 'warning'
  /** 도움말 (왜 이렇게 보이는지) */
  note: string
}

/**
 * 앱(PresetRepository.merge)이 이 행을 어떻게 보여 주는지.
 * - 사진 구도: 공개일 때만 보임
 * - 그림 구도: 공개면 보임. 비공개는 앱 1.0.1부터 숨김(1.0.0은 앱 내장이라 계속 보임)
 * - 사진 프리셋(cmp- 아님): 공개일 때만 보임. 지금 있는 것은 구도 도입 전 옛 초안
 */
export function appVisibility(row: Pick<PresetRow, 'id' | 'status'> & { doc?: Pick<PresetDoc, 'composition'> }, templates: AppTemplate[]): AppVisibility {
  const published = row.status === 'published'
  const tpl = templates.find(t => t.id === row.id)
  // 관리자에서 사진으로 만든 구도 (가이드 선·인물 자리를 함께 저장)
  if (!tpl && row.doc?.composition) {
    return published
      ? { kind: 'photo', kindLabel: '구도(관리자)', visible: true, label: '앱에 보임', color: 'success', note: '' }
      : { kind: 'photo', kindLabel: '구도(관리자)', visible: false, label: '비공개', color: 'neutral', note: '' }
  }
  if (tpl?.has_photo) {
    return published
      ? { kind: 'template-photo', kindLabel: '구도(사진)', visible: true, label: '앱에 보임', color: 'success', note: '' }
      : { kind: 'template-photo', kindLabel: '구도(사진)', visible: false, label: '앱에서 숨김', color: 'neutral', note: '' }
  }
  if (tpl) {
    return published
      ? { kind: 'template', kindLabel: '구도(그림)', visible: true, label: '앱에 보임', color: 'success', note: '' }
      : {
          kind: 'template',
          kindLabel: '구도(그림)',
          visible: false,
          label: '숨김 (다음 앱 버전부터)',
          color: 'warning',
          note: '앱에 내장된 그림 구도라 지금 출시된 1.0.0에서는 계속 보입니다. 다음 버전부터 숨겨집니다.'
        }
  }
  return published
    ? { kind: 'photo', kindLabel: '사진 프리셋', visible: true, label: '앱에 보임', color: 'success', note: '' }
    : {
        kind: 'photo',
        kindLabel: '사진 프리셋',
        visible: false,
        label: '앱에 안 나옴 (옛 초안)',
        color: 'neutral',
        note: '구도 방식 도입 전에 만든 사진 프리셋입니다. 비공개라 앱에 나오지 않습니다.'
      }
}

// 구도 목록 거르기·정렬 (주소 ?tab=&status=&sort= 로 유지)
export type StatusFilter = 'all' | 'published' | 'draft'
export type PresetSort = 'order' | 'published' | 'draft' | 'updated' | 'title'

export const STATUS_FILTERS: { value: StatusFilter, label: string }[] = [
  { value: 'all', label: '공개 상태 전체' },
  { value: 'published', label: '공개만' },
  { value: 'draft', label: '비공개만' }
]

export const PRESET_SORTS: { value: PresetSort, label: string }[] = [
  { value: 'order', label: '앱 표시 순서' },
  { value: 'published', label: '공개 먼저' },
  { value: 'draft', label: '비공개 먼저' },
  { value: 'updated', label: '최근 수정 순' },
  { value: 'title', label: '이름 순' }
]

export const parseStatusFilter = (v: unknown): StatusFilter =>
  STATUS_FILTERS.some(s => s.value === v) ? v as StatusFilter : 'all'
export const parsePresetSort = (v: unknown): PresetSort =>
  PRESET_SORTS.some(s => s.value === v) ? v as PresetSort : 'order'

// 앱과 같은 순서 (서버 ORDER BY sort_order, id)
const byOrder = (a: PresetRow, b: PresetRow) => a.sort_order - b.sort_order || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0)

export function filterSortPresets(
  rows: PresetRow[],
  opts: { tab?: string, status?: StatusFilter, sort?: PresetSort }
): PresetRow[] {
  const { tab = 'all', status = 'all', sort = 'order' } = opts
  const out = rows.filter(r =>
    (tab === 'all' || r.doc.category === tab)
    && (status === 'all' || r.status === status))
  const first = (s: PresetRow['status']) => (a: PresetRow, b: PresetRow) =>
    Number(b.status === s) - Number(a.status === s) || byOrder(a, b)
  const cmp: Record<PresetSort, (a: PresetRow, b: PresetRow) => number> = {
    order: byOrder,
    published: first('published'),
    draft: first('draft'),
    updated: (a, b) => Date.parse(b.updated_at) - Date.parse(a.updated_at) || byOrder(a, b),
    title: (a, b) => a.doc.title.localeCompare(b.doc.title, 'ko') || byOrder(a, b)
  }
  return [...out].sort(cmp[sort])
}
