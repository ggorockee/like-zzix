/**
 * 사진 관절(BlazePose 33) → 구도 분석·도식·앱 판정 정보(composition).
 *
 * 좌표는 앱 뷰파인더(세로 3:4) 기준 0~1. 사진 비율이 3:4가 아니면 가운데를 3:4로 자른 것처럼 옮긴다.
 * 앱 내장 구도(mobile/assets/templates/compositions.json)와 같은 모양으로 만든다 (claudedocs/2-설계/2.8).
 */

export type Pt = [number, number]

export interface GuideElement {
  type: 'line' | 'rect' | 'arrow' | 'grid' | 'circle'
  points?: Pt[]
  rect?: [number, number, number, number]
  radius?: number
  cols?: number
  rows?: number
  label?: string
  style?: 'dashed'
  role?: 'gaze'
}

export interface FaceSubject {
  detect: 'face'
  anchor: Pt
  radius: number
  size: [number, number]
  gaze?: 'left' | 'right'
}

export interface BodySubject {
  detect: 'body'
  head: Pt
  bottom: Pt
  span: Span
}

export type Subject = FaceSubject | BodySubject
export type Span = 'head' | 'shoulders' | 'hips' | 'feet'

export interface Composition {
  elements: GuideElement[]
  subjects: Subject[]
  silhouette?: Pt[][]
  scene?: string
  size_fixed?: boolean
  angle?: { elevation_min: number, elevation_max: number, roll_tolerance: number }
}

/** 사진 속 인물을 뷰파인더 좌표로 잰 값 */
export interface PersonMeasure {
  face: { center: Pt, height: number, width: number } | null
  headTop: number
  eyeY: number | null
  centerX: number
  shoulders: number | null
  hips: number | null
  feet: number | null
  span: Span
  gaze: 'left' | 'right' | null
}

/** 화면에 쓰는 분석 결과 */
export interface Analysis {
  person: PersonMeasure
  shot: 'closeup' | 'upper' | 'half' | 'full'
  shotLabel: string
  position: 'center' | 'left-third' | 'right-third' | 'left' | 'right'
  positionLabel: string
  /** 사람이 읽는 설명 (한 줄씩) */
  lines: string[]
  /** 추천 가이드 */
  guide: GuideKind
  /** 이 구도와 가까운 앱 내장 구도 이름 */
  nearest: string
  /** 인물을 제대로 못 찾았을 수 있음 (화면에 경고) */
  unsure: boolean
}

export type GuideKind = 'thirds' | 'center' | 'circle' | 'floor' | 'none'

export const GUIDE_LABELS: Record<GuideKind, string> = {
  thirds: '삼분할 격자',
  center: '가운데 세로선 + 눈높이선',
  circle: '얼굴 원형 프레임',
  floor: '바닥선 (발 위치)',
  none: '선 없음 (인물 자리만)'
}

const VIEW = 3 / 4
const VIS = 0.5

const L = {
  nose: 0, eyeL: 2, eyeR: 5, earL: 7, earR: 8, mouthL: 9, mouthR: 10,
  shL: 11, shR: 12, hipL: 23, hipR: 24, ankleL: 27, ankleR: 28, heelL: 29, heelR: 30, toeL: 31, toeR: 32
}

/** 사진 정규 좌표 → 뷰파인더(3:4, 가운데 자름) 좌표. aspect = 사진 폭/높이 */
export function toViewfinder(p: Pt, aspect: number): Pt {
  if (aspect > VIEW) return [(p[0] - 0.5) * (aspect / VIEW) + 0.5, p[1]]
  if (aspect < VIEW) return [p[0], (p[1] - 0.5) * (VIEW / aspect) + 0.5]
  return p
}

const r3 = (v: number) => Math.round(v * 1000) / 1000
const clamp = (v: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, v))
const mid = (a: Pt, b: Pt): Pt => [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2]

/** 관절에서 인물 크기·위치를 잰다 (보이지 않는 관절은 쓰지 않음) */
export function measure(landmarks: [number, number, number][], aspect: number): PersonMeasure | null {
  if (landmarks.length !== 33) return null
  const pt = (i: number): Pt | null => {
    const l = landmarks[i]!
    return l[2] >= VIS ? toViewfinder([l[0], l[1]], aspect) : null
  }
  const pair = (a: number, b: number): Pt | null => {
    const pa = pt(a), pb = pt(b)
    if (pa && pb) return mid(pa, pb)
    return pa ?? pb
  }
  // 픽셀 거리 (뷰파인더 높이 단위): x는 폭 단위라 3/4를 곱해 맞춘다
  const dist = (a: Pt, b: Pt) => Math.hypot((a[0] - b[0]) * VIEW, a[1] - b[1])

  const nose = pt(L.nose)
  const eyeL = pt(L.eyeL), eyeR = pt(L.eyeR)
  const earL = pt(L.earL), earR = pt(L.earR)
  const eyes = eyeL && eyeR ? mid(eyeL, eyeR) : null
  const mouth = pair(L.mouthL, L.mouthR)

  let face: PersonMeasure['face'] = null
  let gaze: PersonMeasure['gaze'] = null
  if (nose && (eyes || mouth)) {
    // 얼굴 폭: 양쪽 귀, 없으면 눈 사이 × 2.2
    const width = earL && earR ? dist(earL, earR) : eyeL && eyeR ? dist(eyeL, eyeR) * 2.2 : 0
    if (width > 0) {
      const center: Pt = eyes && mouth ? mid(eyes, mouth) : nose
      face = { center, width, height: width * 1.3 }
      // 시선: 코가 귀 가운데에서 얼굴 폭의 18% 넘게 벗어나면 그쪽(화면 기준)을 봄
      if (earL && earR) {
        const off = ((nose[0] - (earL[0] + earR[0]) / 2) * VIEW) / width
        if (off > 0.18) gaze = 'right'
        else if (off < -0.18) gaze = 'left'
      }
    }
  }
  // 위에서 아래 순서(머리 < 어깨 < 엉덩이 < 발)를 어기는 관절은 잘못 잡힌 것으로 보고 버린다
  const top = face ? face.center[1] : -1
  let shoulders = pair(L.shL, L.shR)
  if (shoulders && shoulders[1] <= top) shoulders = null
  let hips = pair(L.hipL, L.hipR)
  if (hips && hips[1] <= Math.max(top, shoulders?.[1] ?? -1) + 0.03) hips = null
  const feetPts = [L.ankleL, L.ankleR, L.heelL, L.heelR, L.toeL, L.toeR].map(pt).filter((p): p is Pt => !!p && p[1] <= 1.02)
  let feet = feetPts.length >= 2 ? Math.min(1, Math.max(...feetPts.map(p => p[1]))) : null
  if (feet !== null && feet <= Math.max(top, shoulders?.[1] ?? -1, hips?.[1] ?? -1) + 0.05) feet = null

  if (!face && !shoulders) return null
  const headTop = face ? face.center[1] - face.height * 0.62 : (shoulders![1] - 0.12)
  const span: Span = feet !== null ? 'feet' : hips ? 'hips' : shoulders ? 'shoulders' : 'head'
  const centerX = face && span !== 'feet'
    ? face.center[0]
    : (hips ?? shoulders ?? face!.center)[0]
  return {
    face, gaze, headTop, eyeY: eyes ? eyes[1] : null, centerX,
    shoulders: shoulders ? shoulders[1] : null,
    hips: hips ? hips[1] : null,
    feet, span
  }
}

/** 사람 크기·위치·여백으로 구도를 설명하고 가이드를 추천한다 */
export function analyze(landmarks: [number, number, number][], aspect: number): Analysis | null {
  const p = measure(landmarks, aspect)
  if (!p) return null
  const lines: string[] = []

  const faceH = p.face?.height ?? 0
  const shot: Analysis['shot'] = faceH >= 0.24 ? 'closeup' : p.span === 'feet' ? 'full' : p.span === 'hips' ? 'half' : 'upper'
  const shotLabel = { closeup: '얼굴 클로즈업', upper: '상반신', half: '반신 (허리 아래까지)', full: '전신' }[shot]
  const bottom = shot === 'full' ? p.feet! : shot === 'half' ? p.hips! : (p.shoulders ?? (p.face ? p.face.center[1] + faceH / 2 : p.headTop + 0.2))
  const bodyH = bottom - p.headTop
  lines.push(`${shotLabel}: 머리부터 ${shot === 'full' ? '발' : shot === 'half' ? '허리' : '어깨'}까지 화면 높이의 ${Math.round(bodyH * 100)}%`)
  if (p.face) lines.push(`얼굴 높이 화면의 ${Math.round(faceH * 100)}%`)

  const x = p.centerX
  let position: Analysis['position']
  if (Math.abs(x - 0.5) < 0.07) position = 'center'
  else if (Math.abs(x - 1 / 3) < 0.08) position = 'left-third'
  else if (Math.abs(x - 2 / 3) < 0.08) position = 'right-third'
  else position = x < 0.5 ? 'left' : 'right'
  const positionLabel = {
    'center': '가운데',
    'left-third': '왼쪽 1/3 선',
    'right-third': '오른쪽 1/3 선',
    'left': '왼쪽으로 치우침',
    'right': '오른쪽으로 치우침'
  }[position]
  lines.push(`인물 위치: ${positionLabel} (가로 ${Math.round(x * 100)}%)`)

  if (p.eyeY !== null) {
    const eye = p.eyeY
    if (Math.abs(eye - 1 / 3) < 0.07) lines.push(`눈높이가 위쪽 1/3 선 근처 (${Math.round(eye * 100)}%)`)
    else lines.push(`눈높이 세로 ${Math.round(eye * 100)}%`)
  }
  if (p.headTop < 0.03) lines.push('머리 위 여백이 거의 없음 (잘림 주의)')
  else if (p.headTop > 0.35) lines.push(`머리 위 여백이 넓음 (${Math.round(p.headTop * 100)}%) → 배경·여백을 살린 구도`)
  else lines.push(`머리 위 여백 ${Math.round(p.headTop * 100)}%`)
  if (shot === 'full' && p.feet !== null) {
    const below = 1 - p.feet
    lines.push(below < 0.02 ? '발끝이 화면 끝에 닿음 (발 잘림 주의)' : `발 아래 여백 ${Math.round(below * 100)}%`)
  }

  const gazeRoom = p.gaze !== null && ((p.gaze === 'left' && x > 0.55) || (p.gaze === 'right' && x < 0.45))
  if (p.gaze) lines.push(`시선: 화면 ${p.gaze === 'left' ? '왼쪽' : '오른쪽'}을 봄${gazeRoom ? ' → 바라보는 쪽이 비어 있음 (시선 앞 여백)' : ''}`)

  const [guide, base]: [GuideKind, string] = shot === 'closeup'
    ? ['circle', '얼굴 타이트 크롭']
    : gazeRoom
      ? ['thirds', '시선 앞 여백']
      : position === 'center'
        ? (shot === 'full' ? ['floor', '전신'] : ['center', '중앙 배치'])
        : position === 'left-third' || position === 'right-third'
          ? ['thirds', '삼분할 구도']
          : ['thirds', p.headTop > 0.35 ? '여백 활용' : '삼분할 구도']
  let nearest = base
  if (shot === 'full' && nearest !== '시선 앞 여백' && position !== 'center') nearest = `${nearest} + 전신`

  // 인물이 아주 작거나 관절이 엉뚱하면 분석을 믿기 어렵다
  const unsure = bodyH < 0.08 || (p.face !== null && faceH < 0.025)
  if (unsure) lines.unshift('⚠ 사진에서 인물을 정확히 찾지 못했을 수 있습니다. 아래 도식의 인물 자리가 사진과 맞는지 확인하고 직접 고쳐 주세요.')
  return { person: p, shot, shotLabel, position, positionLabel, lines, guide, nearest, unsure }
}

export interface BuildOptions {
  guide: GuideKind
  /** 얼굴로 판정할지, 몸(머리~발/허리/어깨)으로 판정할지 */
  detect: 'face' | 'body'
  /** 얼굴 중심 허용 반경 (뷰파인더 높이 대비) */
  tolerance: number
  /** 시선 방향 화살표와 판정 */
  useGaze: boolean
  /** 카메라 기준 각도 (서버 pitch_deg 부호: 위를 보며 찍으면 −) */
  pitchDeg: number
}

export function defaultOptions(a: Analysis, pitchDeg: number): BuildOptions {
  return {
    guide: a.guide,
    detect: a.shot === 'full' || a.shot === 'half' ? 'body' : 'face',
    tolerance: 0.06,
    useGaze: a.person.gaze !== null && a.lines.some(l => l.includes('시선 앞 여백')),
    pitchDeg
  }
}

/** 분석 + 선택 → 앱이 판정에 쓰는 composition */
export function buildComposition(a: Analysis, o: BuildOptions, outline: Pt[], aspect: number): Composition {
  const p = a.person
  const subjects: Subject[] = []
  if (o.detect === 'face' && p.face) {
    const h = p.face.height
    const face: FaceSubject = {
      detect: 'face',
      anchor: [r3(p.face.center[0]), r3(p.face.center[1])],
      radius: r3(o.tolerance),
      size: [r3(clamp(h * 0.75, 0.02, 1)), r3(clamp(h * 1.3, 0.04, 1.4))]
    }
    if (o.useGaze && p.gaze) face.gaze = p.gaze
    subjects.push(face)
  } else {
    const span: Span = p.span === 'head' ? 'shoulders' : p.span
    const bottomY = span === 'feet' ? p.feet! : span === 'hips' ? p.hips! : (p.shoulders ?? p.headTop + 0.2)
    subjects.push({
      detect: 'body',
      head: [r3(p.centerX), r3(p.headTop)],
      bottom: [r3(p.centerX), r3(Math.max(bottomY, p.headTop + 0.05))],
      span
    })
  }

  const elements: GuideElement[] = []
  const eye = p.eyeY ?? p.face?.center[1] ?? p.headTop + 0.05
  switch (o.guide) {
    case 'thirds':
      elements.push({ type: 'grid', cols: 3, rows: 3 })
      break
    case 'center':
      elements.push({ type: 'line', points: [[0.5, 0.04], [0.5, 0.96]] })
      elements.push({ type: 'line', points: [[0.06, r3(eye)], [0.94, r3(eye)]] })
      break
    case 'circle':
      if (p.face) {
        elements.push({ type: 'circle', points: [[r3(p.face.center[0]), r3(p.face.center[1])]], radius: r3(clamp(p.face.height * 0.75, 0.08, 0.45)) })
      }
      break
    case 'floor': {
      const y = r3(clamp(p.feet ?? 0.9, 0.05, 0.98))
      elements.push({ type: 'line', points: [[0.06, y], [0.94, y]], label: '바닥', style: 'dashed' })
      elements.push({ type: 'line', points: [[0.5, 0.04], [0.5, 0.96]] })
      break
    }
    case 'none':
      break
  }
  if (o.useGaze && p.gaze && p.face) {
    const [fx, fy] = p.face.center
    const dir = p.gaze === 'left' ? -1 : 1
    const start = clamp(fx + dir * 0.12, 0.05, 0.95)
    const end = clamp(fx + dir * 0.45, 0.05, 0.95)
    if (Math.abs(end - start) > 0.08) {
      elements.push({ type: 'arrow', points: [[r3(start), r3(fy)], [r3(end), r3(fy)]], label: '시선', role: 'gaze' })
    }
  }

  const silhouette = outline.length >= 3
    ? [simplify(outline.map(q => toViewfinder(q, aspect)), 120).map(q => [r3(clamp(q[0], -0.4, 1.4)), r3(clamp(q[1], -0.4, 1.4))] as Pt)]
    : []

  return {
    elements,
    subjects,
    silhouette,
    scene: 'plain',
    size_fixed: a.shot === 'closeup' || a.shot === 'full',
    angle: { elevation_min: -o.pitchDeg - 4, elevation_max: -o.pitchDeg + 4, roll_tolerance: 3 }
  }
}

/** 점이 너무 많으면 고르게 줄인다 (앱 그리기 부담, 서버 한도 400) */
function simplify(points: Pt[], max: number): Pt[] {
  if (points.length <= max) return points
  const step = points.length / max
  return Array.from({ length: max }, (_, i) => points[Math.floor(i * step)]!)
}
