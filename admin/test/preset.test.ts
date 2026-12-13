import { describe, expect, it } from 'vitest'
import { appVisibility } from '../app/utils/preset'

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
