import { readFileSync } from 'node:fs'
import { describe, expect, test } from 'vitest'
import { analyze, buildComposition, defaultOptions, toViewfinder } from '../app/utils/composition'

// 서버에 들어 있는 실제 사진 프리셋 (사진에서 뽑은 관절)
interface Item {
  id: string
  aspect_ratio: string
  outline: [number, number][]
  pose: { landmarks: [number, number, number][] }
}
const items = JSON.parse(readFileSync(new URL('../../server/internal/presets/presets.json', import.meta.url), 'utf8')).items as Item[]
const photo = (id: string) => {
  const it = items.find(i => i.id === id)!
  const [w, h] = it.aspect_ratio.split(':').map(Number)
  return { it, aspect: w! / h! }
}

describe('사진 → 구도 분석', () => {
  test('중앙 배치 사진은 가운데·얼굴 판정·가운데 선', () => {
    const { it, aspect } = photo('cmp-center')
    const a = analyze(it.pose.landmarks, aspect)!
    expect(a.position).toBe('center')
    expect(a.nearest).toBe('중앙 배치')
    const c = buildComposition(a, defaultOptions(a, 0), it.outline, aspect)
    expect(c.subjects[0]).toMatchObject({ detect: 'face' })
    expect(c.elements.some(e => e.type === 'line')).toBe(true)
  })

  test('삼분할 사진은 오른쪽 1/3 선·격자', () => {
    const { it, aspect } = photo('cmp-thirds')
    const a = analyze(it.pose.landmarks, aspect)!
    expect(a.position).toBe('right-third')
    expect(a.guide).toBe('thirds')
  })

  test('전신 사진은 몸(발) 판정', () => {
    const { it, aspect } = photo('cmp-vanishing')
    const a = analyze(it.pose.landmarks, aspect)!
    expect(a.shot).toBe('full')
    const c = buildComposition(a, defaultOptions(a, -12), it.outline, aspect)
    expect(c.subjects[0]).toMatchObject({ detect: 'body', span: 'feet' })
    expect(c.size_fixed).toBe(true)
    expect(c.angle).toEqual({ elevation_min: 8, elevation_max: 16, roll_tolerance: 3 })
  })

  test('인물을 제대로 못 찾은 사진은 경고', () => {
    const { it, aspect } = photo('cmp-circle')
    expect(analyze(it.pose.landmarks, aspect)!.unsure).toBe(true)
  })

  // 서버 ValidateComposition 과 같은 조건
  test('모든 사진의 결과가 서버 검사 조건을 지킨다', () => {
    for (const { id } of items) {
      const { it, aspect } = photo(id)
      const a = analyze(it.pose.landmarks, aspect)
      if (!a) continue
      for (const detect of ['face', 'body'] as const) {
        const c = buildComposition(a, { ...defaultOptions(a, 0), detect }, it.outline, aspect)
        const s = c.subjects[0]!
        if (s.detect === 'face') {
          expect(s.size[0], id).toBeGreaterThan(0)
          expect(s.size[1], id).toBeGreaterThan(s.size[0])
          expect(s.radius, id).toBeGreaterThan(0)
        } else {
          expect(s.bottom[1], id).toBeGreaterThan(s.head[1])
        }
        for (const poly of c.silhouette ?? []) {
          expect(poly.length).toBeLessThanOrEqual(400)
          for (const p of poly) expect(Math.abs(p[0] - 0.5) <= 1 && Math.abs(p[1] - 0.5) <= 1).toBe(true)
        }
      }
    }
  })
})

test('3:4가 아닌 사진은 가운데를 3:4로 자른 좌표', () => {
  expect(toViewfinder([0.5, 0.5], 1)).toEqual([0.5, 0.5])
  // 정사각형 사진의 왼쪽 끝은 3:4 화면 밖 (-1/6)
  expect(toViewfinder([0, 0.5], 1)[0]).toBeCloseTo(-1 / 6)
  // 9:16 세로 사진의 위쪽 끝은 화면 밖
  expect(toViewfinder([0.5, 0], 9 / 16)[1]).toBeCloseTo(-1 / 6)
})
