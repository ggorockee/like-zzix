import { describe, expect, it } from 'vitest'
import type { PresetRow } from '../app/utils/preset'
import { appVisibility, filterSortPresets, parsePresetSort, parseStatusFilter } from '../app/utils/preset'

const templates = [{ id: 'cmp-center', has_photo: true }, { id: 'cmp-frame', has_photo: false }]

describe('appVisibility', () => {
  it('사진 구도는 공개일 때만 보임', () => {
    expect(appVisibility({ id: 'cmp-center', status: 'published' }, templates).visible).toBe(true)
    expect(appVisibility({ id: 'cmp-center', status: 'draft' }, templates).label).toBe('앱에서 숨김')
  })

  it('그림 구도 비공개는 다음 버전부터 숨김으로 안내', () => {
    const v = appVisibility({ id: 'cmp-frame', status: 'draft' }, templates)
    expect(v.kind).toBe('template')
    expect(v.label).toContain('다음 앱 버전부터')
  })

  it('cmp-가 아닌 비공개 행은 옛 초안', () => {
    const v = appVisibility({ id: 'look-back', status: 'draft' }, templates)
    expect(v.kind).toBe('photo')
    expect(v.label).toBe('앱에 안 나옴 (옛 초안)')
  })
})

const row = (id: string, status: PresetRow['status'], sort_order: number, title: string, category: string, updated_at: string) =>
  ({ id, status, sort_order, updated_at, updated_by: '', doc: { id, title, category } }) as unknown as PresetRow

describe('filterSortPresets', () => {
  const rows = [
    row('c', 'draft', 30, '카페-반신', 'full_body', '2026-12-18T13:35:00Z'),
    row('a', 'published', 10, '중앙 배치', 'full_body', '2026-12-10T00:00:00Z'),
    row('b', 'published', 20, '거울 반영', 'side', '2026-12-12T00:00:00Z'),
    row('d', 'draft', 5, '앉은 포즈', 'look_back', '2026-12-13T00:00:00Z')
  ]
  const ids = (r: PresetRow[]) => r.map(x => x.id)

  it('기본은 앱 표시 순서', () => {
    expect(ids(filterSortPresets(rows, {}))).toEqual(['d', 'a', 'b', 'c'])
  })
  it('공개만·비공개만', () => {
    expect(ids(filterSortPresets(rows, { status: 'published' }))).toEqual(['a', 'b'])
    expect(ids(filterSortPresets(rows, { status: 'draft' }))).toEqual(['d', 'c'])
  })
  it('탭과 공개 상태를 함께 거름', () => {
    expect(ids(filterSortPresets(rows, { tab: 'full_body', status: 'draft' }))).toEqual(['c'])
  })
  it('공개 먼저·비공개 먼저는 같은 상태 안에서 앱 순서', () => {
    expect(ids(filterSortPresets(rows, { sort: 'published' }))).toEqual(['a', 'b', 'd', 'c'])
    expect(ids(filterSortPresets(rows, { sort: 'draft' }))).toEqual(['d', 'c', 'a', 'b'])
  })
  it('최근 수정 순·이름 순', () => {
    expect(ids(filterSortPresets(rows, { sort: 'updated' }))).toEqual(['c', 'd', 'b', 'a'])
    expect(ids(filterSortPresets(rows, { sort: 'title' }))).toEqual(['b', 'd', 'a', 'c'])
  })
  it('원본 배열은 바꾸지 않음', () => {
    const before = ids(rows)
    filterSortPresets(rows, { sort: 'title' })
    expect(ids(rows)).toEqual(before)
  })
  it('주소의 잘못된 값은 기본값', () => {
    expect(parseStatusFilter('x')).toBe('all')
    expect(parseStatusFilter('draft')).toBe('draft')
    expect(parsePresetSort(undefined)).toBe('order')
    expect(parsePresetSort('updated')).toBe('updated')
  })
})
