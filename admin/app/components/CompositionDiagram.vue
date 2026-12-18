<script setup lang="ts">
import type { Composition, GuideElement, Pt } from '~/utils/composition'

/**
 * 구도 도식: 앱 뷰파인더(세로 3:4)에 가이드 선·인물 자리·윤곽을 그린다.
 * 사진은 앱처럼 가운데를 3:4로 잘라 흐리게 깐다 (utils/composition.ts toViewfinder 와 같은 자르기).
 */
const props = withDefaults(defineProps<{
  composition: Composition
  imageSrc?: string
  /** 사진 진하기 0~1 (0이면 도식만) */
  photoOpacity?: number
}>(), { imageSrc: undefined, photoOpacity: 0.35 })

const W = 300
const H = 400
const x = (v: number) => v * W
const y = (v: number) => v * H

const thirds = [1 / 3, 2 / 3]

function polyline(points: Pt[] = []) {
  return points.map(p => `${x(p[0])},${y(p[1])}`).join(' ')
}

function arrowHead(el: GuideElement) {
  const pts = el.points ?? []
  if (pts.length < 2) return ''
  const a = pts[pts.length - 2]!, b = pts[pts.length - 1]!
  const ang = Math.atan2(y(b[1]) - y(a[1]), x(b[0]) - x(a[0]))
  const s = 10
  const p1 = [x(b[0]) - s * Math.cos(ang - 0.5), y(b[1]) - s * Math.sin(ang - 0.5)]
  const p2 = [x(b[0]) - s * Math.cos(ang + 0.5), y(b[1]) - s * Math.sin(ang + 0.5)]
  return `${p1[0]},${p1[1]} ${x(b[0])},${y(b[1])} ${p2[0]},${p2[1]}`
}

const silhouettePath = computed(() =>
  (props.composition.silhouette ?? []).map(poly => `M${polyline(poly).replaceAll(' ', ' L')} Z`).join(' '))

function spanLabel(span: string) {
  return { head: '머리', shoulders: '어깨', hips: '허리', feet: '발' }[span] ?? span
}
</script>

<template>
  <svg
    :viewBox="`0 0 ${W} ${H}`"
    class="w-full rounded-lg bg-neutral-800"
    role="img"
    aria-label="구도 도식"
  >
    <defs>
      <clipPath id="frame"><rect
        :width="W"
        :height="H"
      /></clipPath>
    </defs>
    <g clip-path="url(#frame)">
      <image
        v-if="imageSrc && photoOpacity > 0"
        :href="imageSrc"
        :width="W"
        :height="H"
        preserveAspectRatio="xMidYMid slice"
        :opacity="photoOpacity"
      />
      <!-- 기준 삼분할 (흐린 점선, 앱에는 그려지지 않음) -->
      <g
        stroke="rgb(255 255 255 / 0.18)"
        stroke-dasharray="2 4"
      >
        <line
          v-for="t in thirds"
          :key="`v${t}`"
          :x1="x(t)"
          :x2="x(t)"
          y1="0"
          :y2="H"
        />
        <line
          v-for="t in thirds"
          :key="`h${t}`"
          :y1="y(t)"
          :y2="y(t)"
          x1="0"
          :x2="W"
        />
      </g>

      <!-- 인물 윤곽 -->
      <path
        v-if="silhouettePath"
        :d="silhouettePath"
        fill="rgb(255 255 255 / 0.16)"
        stroke="rgb(255 255 255 / 0.55)"
        stroke-width="1.5"
      />

      <!-- 가이드 (앱 화면에 그려지는 선) -->
      <g
        stroke="#ff2d6f"
        stroke-width="2.5"
        fill="none"
        stroke-linecap="round"
      >
        <template
          v-for="(el, i) in composition.elements"
          :key="i"
        >
          <template v-if="el.type === 'grid'">
            <line
              v-for="c in (el.cols ?? 3) - 1"
              :key="`gc${c}`"
              :x1="W * c / (el.cols ?? 3)"
              :x2="W * c / (el.cols ?? 3)"
              y1="0"
              :y2="H"
            />
            <line
              v-for="r in (el.rows ?? 3) - 1"
              :key="`gr${r}`"
              :y1="H * r / (el.rows ?? 3)"
              :y2="H * r / (el.rows ?? 3)"
              x1="0"
              :x2="W"
            />
          </template>
          <polyline
            v-else-if="el.type === 'line' || el.type === 'arrow'"
            :points="polyline(el.points)"
            :stroke-dasharray="el.style === 'dashed' ? '8 6' : undefined"
          />
          <polyline
            v-if="el.type === 'arrow'"
            :points="arrowHead(el)"
          />
          <rect
            v-else-if="el.type === 'rect' && el.rect"
            :x="x(el.rect[0])"
            :y="y(el.rect[1])"
            :width="x(el.rect[2])"
            :height="y(el.rect[3])"
          />
          <circle
            v-else-if="el.type === 'circle' && el.points?.[0]"
            :cx="x(el.points[0][0])"
            :cy="y(el.points[0][1])"
            :r="(el.radius ?? 0.1) * H"
          />
          <text
            v-if="el.label && el.points?.[0]"
            :x="x(el.points[0][0]) + 4"
            :y="y(el.points[0][1]) - 6"
            fill="#ff2d6f"
            stroke="none"
            font-size="13"
            font-weight="700"
          >{{ el.label }}</text>
        </template>
      </g>

      <!-- 인물 자리 (앱이 판정하는 곳) -->
      <template
        v-for="(s, i) in composition.subjects"
        :key="`s${i}`"
      >
        <g v-if="s.detect === 'face'">
          <!-- 얼굴 높이 최대 범위 (흐린 상자) -->
          <rect
            :x="x(s.anchor[0]) - (s.size[1] * H * 0.77) / 2"
            :y="y(s.anchor[1]) - (s.size[1] * H) / 2"
            :width="s.size[1] * H * 0.77"
            :height="s.size[1] * H"
            fill="none"
            stroke="rgb(52 211 153 / 0.45)"
            stroke-dasharray="4 4"
          />
          <!-- 얼굴 중심이 들어와야 하는 원 -->
          <circle
            :cx="x(s.anchor[0])"
            :cy="y(s.anchor[1])"
            :r="s.radius * H"
            fill="rgb(52 211 153 / 0.25)"
            stroke="#34d399"
            stroke-width="2"
          />
          <circle
            :cx="x(s.anchor[0])"
            :cy="y(s.anchor[1])"
            r="3"
            fill="#34d399"
          />
          <text
            :x="x(s.anchor[0]) + s.radius * H + 4"
            :y="y(s.anchor[1]) + 4"
            fill="#34d399"
            font-size="12"
            font-weight="700"
          >
            얼굴{{ s.gaze ? (s.gaze === 'left' ? ' ←' : ' →') : '' }}
          </text>
        </g>
        <g v-else>
          <line
            :x1="x(s.head[0])"
            :y1="y(s.head[1])"
            :x2="x(s.bottom[0])"
            :y2="y(s.bottom[1])"
            stroke="#34d399"
            stroke-width="3"
          />
          <circle
            :cx="x(s.head[0])"
            :cy="y(s.head[1])"
            r="6"
            fill="#34d399"
          />
          <line
            :x1="x(s.bottom[0]) - 18"
            :x2="x(s.bottom[0]) + 18"
            :y1="y(s.bottom[1])"
            :y2="y(s.bottom[1])"
            stroke="#34d399"
            stroke-width="3"
          />
          <text
            :x="x(s.head[0]) + 10"
            :y="y(s.head[1]) + 4"
            fill="#34d399"
            font-size="12"
            font-weight="700"
          >머리</text>
          <text
            :x="x(s.bottom[0]) + 22"
            :y="y(s.bottom[1]) + 4"
            fill="#34d399"
            font-size="12"
            font-weight="700"
          >{{ spanLabel(s.span) }}</text>
        </g>
      </template>
    </g>
  </svg>
</template>
