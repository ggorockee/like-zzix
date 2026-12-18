<script setup lang="ts">
import type { PresetDoc, PresetRow } from '~/utils/preset'
import type { AdminConfig } from '~/composables/useAuth'
import { appVisibility, aspectRatioOf, emptyDoc, toSaveDoc, validateDoc } from '~/utils/preset'
import { prepareImage } from '~/utils/image'
import type { BuildOptions, Composition, GuideKind } from '~/utils/composition'
import { analyze, buildComposition, defaultOptions, GUIDE_LABELS } from '~/utils/composition'

const route = useRoute()
const { api, adminImageUrl } = useApi()
const toast = useToast()
const { extract, loading: extracting } = usePoseExtractor()

const isNew = computed(() => route.params.id === 'new')
const doc = ref<PresetDoc>(emptyDoc())
const row = ref<PresetRow | null>(null)
const loadError = ref('')

// 새로 고른 사진 (저장 시 업로드)
const newImage = ref<{ blob: Blob, url: string } | null>(null)
const opacity = ref(0.4)
const showJoints = ref(true)
const saving = ref(false)
const extractError = ref('')
const fileInput = ref<HTMLInputElement>()
const extractInfo = ref('')
const confirmDelete = ref(false)

const imageSrc = computed(() => {
  if (newImage.value) return newImage.value.url
  if (row.value?.image_etag) return adminImageUrl(row.value.id, row.value.image_etag)
  return undefined
})

const { data: config } = await useAsyncData('admin-config', () => api<AdminConfig>('/admin/v1/config'))
// 앱 내장 구도: 판정(가이드 모양)은 앱이 하므로 여기서는 글·순서·사진·공개만 바뀐다
const templateNote = computed(() => {
  if (isNew.value || !row.value) return ''
  const tpl = config.value?.templates?.find(t => t.id === row.value?.id)
  if (!tpl) return ''
  const v = appVisibility(row.value, config.value?.templates ?? [])
  const base = '앱에 내장된 구도입니다. 가이드 모양과 맞춤 판정은 앱이 하고, 여기서는 제목·설명·순서·사진·공개 여부를 바꿉니다.'
  return v.note ? `${base} ${v.note}` : base
})

const { categories, items: categoryItems } = useCategories()
const errors = computed(() => validateDoc(doc.value, isNew.value,
  categories.value.length ? categories.value.map(c => c.id) : undefined))

// ── 구도 도식 (claudedocs/2-설계/2.8) ──
// 앱 내장 구도(cmp-…)는 앱이 판정하므로 여기서 만들지 않는다
const isBuiltin = computed(() => !!config.value?.templates?.some(t => t.id === doc.value.id) && !isNew.value)
const aspect = computed(() => {
  const [w, h] = doc.value.aspect_ratio.split(':').map(Number)
  return w && h ? w / h : 3 / 4
})
const analysis = computed(() => doc.value.pose.landmarks.length === 33 ? analyze(doc.value.pose.landmarks, aspect.value) : null)
const useComposition = ref(false)
const options = ref<BuildOptions | null>(null)
const composition = ref<Composition | null>(null)
const diagramOpacity = ref(0.35)
const guideItems = (Object.entries(GUIDE_LABELS) as [GuideKind, string][]).map(([value, label]) => ({ value, label }))
const detectItems = [
  { value: 'face', label: '얼굴 위치·크기', description: '얼굴이 원 안에 들어오면 맞음 (상반신·클로즈업)' },
  { value: 'body', label: '몸 (머리~발/허리)', description: '머리끝과 발(허리) 위치가 맞으면 맞음 (전신·반신)' }
]

/** 분석 결과로 처음부터 다시 만든다 (새 사진, "자동 추천으로") */
function resetComposition() {
  if (!analysis.value) {
    options.value = null
    composition.value = null
    return
  }
  options.value = defaultOptions(analysis.value, doc.value.camera.pitch_deg)
}

// 선택을 바꾸면 도식·판정 정보를 다시 만든다
watch(options, (o) => {
  if (!o || !analysis.value) return
  composition.value = buildComposition(analysis.value, o, doc.value.outline, aspect.value)
}, { deep: true })
// 권장 각도를 바꾸면 판정 각도도 같이
watch(() => doc.value.camera.pitch_deg, (v) => {
  if (options.value) options.value.pitchDeg = v
})

function initComposition() {
  const saved = doc.value.composition
  useComposition.value = !!saved || (isNew.value && !!analysis.value)
  if (saved) {
    // 저장된 것은 그대로 보여 주고, 선택을 바꾸면 그때 분석에서 다시 만든다
    composition.value = saved
    options.value = null
  } else {
    resetComposition()
  }
}

function editOptions() {
  if (!options.value) resetComposition()
}

async function load() {
  if (isNew.value) {
    // 탭 목록에서 "새 프리셋"을 누르면 그 탭으로 시작
    if (typeof route.query.tab === 'string') doc.value.category = route.query.tab
    return
  }
  try {
    row.value = await api<PresetRow>(`/admin/v1/presets/${route.params.id}`)
    doc.value = { ...emptyDoc(), ...row.value.doc, guide: row.value.doc.guide?.length ? [...row.value.doc.guide] : [''] }
  } catch (e) {
    loadError.value = apiErrorMessage(e)
  }
}
await load()
initComposition()

async function onFile(event: Event) {
  const file = (event.target as HTMLInputElement).files?.[0]
  if (!file) return
  extractError.value = ''
  extractInfo.value = ''
  try {
    const prepared = await prepareImage(file)
    if (newImage.value) URL.revokeObjectURL(newImage.value.url)
    newImage.value = { blob: prepared.blob, url: URL.createObjectURL(prepared.blob) }
    doc.value.aspect_ratio = aspectRatioOf(prepared.width, prepared.height)
    const result = await extract(prepared.canvas)
    doc.value.pose.landmarks = result.landmarks
    doc.value.outline = result.outline
    // 새 사진이면 구도도 새로 분석 (앱 내장 구도는 제외)
    if (!isBuiltin.value) {
      resetComposition()
      useComposition.value = !!analysis.value
    }
    // 사진을 새로 올렸으면 앱 번들 사진 경로는 더 이상 쓰지 않는다
    delete doc.value.reference_asset
    extractInfo.value = `관절 ${result.visible}/33개 인식, 외곽선 점 ${result.outline.length}개 (${prepared.width}×${prepared.height}, ${(prepared.blob.size / 1024).toFixed(0)}KB)`
  } catch (e) {
    extractError.value = (e as Error).message
  } finally {
    (event.target as HTMLInputElement).value = ''
  }
}

function addStep() {
  doc.value.guide.push('')
}
function removeStep(i: number) {
  doc.value.guide.splice(i, 1)
  if (!doc.value.guide.length) doc.value.guide.push('')
}

async function save() {
  if (errors.value.length) return
  saving.value = true
  const saveDoc = toSaveDoc(doc.value)
  if (!isBuiltin.value && useComposition.value && composition.value) saveDoc.composition = composition.value
  else delete saveDoc.composition
  const body = { doc: saveDoc, sort_order: doc.value.sort_order }
  try {
    if (isNew.value) {
      await api('/admin/v1/presets', { method: 'POST', body })
    } else {
      await api(`/admin/v1/presets/${doc.value.id}`, { method: 'PUT', body })
    }
    if (newImage.value) {
      await api(`/admin/v1/presets/${doc.value.id}/image`, {
        method: 'PUT',
        body: newImage.value.blob,
        headers: { 'Content-Type': 'image/jpeg' }
      })
    }
    toast.add({
      title: '저장했습니다',
      description: row.value?.status === 'published' ? '공개 중인 프리셋이라 앱에 바로 반영됩니다.' : '아직 비공개입니다. 오른쪽 위 [앱에 공개]를 누르면 앱에 보입니다.',
      color: 'success'
    })
    if (isNew.value) {
      await navigateTo(`/presets/${doc.value.id}`, { replace: true })
    }
    newImage.value = null
    await load()
    initComposition()
  } catch (e) {
    toast.add({ title: '저장하지 못했습니다', description: apiErrorMessage(e), color: 'error' })
  } finally {
    saving.value = false
  }
}

async function setPublished(value: boolean) {
  if (!row.value) return
  try {
    await api(`/admin/v1/presets/${row.value.id}/status`, { method: 'PATCH', body: { status: value ? 'published' : 'draft' } })
    toast.add({ title: value ? '앱에 공개했습니다' : '비공개로 바꿨습니다', color: value ? 'success' : 'neutral' })
    await load()
  } catch (e) {
    toast.add({ title: '변경하지 못했습니다', description: apiErrorMessage(e), color: 'error' })
  }
}

async function remove() {
  try {
    await api(`/admin/v1/presets/${doc.value.id}`, { method: 'DELETE' })
    toast.add({ title: '삭제했습니다', color: 'neutral' })
    await navigateTo('/presets')
  } catch (e) {
    toast.add({ title: '삭제하지 못했습니다', description: apiErrorMessage(e), color: 'error' })
  } finally {
    confirmDelete.value = false
  }
}

onBeforeUnmount(() => {
  if (newImage.value) URL.revokeObjectURL(newImage.value.url)
})
</script>

<template>
  <UContainer class="py-4 sm:py-8">
    <div class="mb-6 flex flex-wrap items-center justify-between gap-4">
      <div class="flex items-center gap-3">
        <UButton
          color="neutral"
          variant="ghost"
          icon="i-lucide-arrow-left"
          to="/presets"
          aria-label="목록으로"
        />
        <h1 class="text-2xl font-bold">
          {{ isNew ? '새 프리셋' : doc.title || doc.id }}
        </h1>
        <UBadge
          v-if="row"
          :color="row.status === 'published' ? 'success' : 'neutral'"
          variant="subtle"
          :label="row.status === 'published' ? '앱 공개 중' : '비공개'"
        />
      </div>
      <div class="flex gap-2">
        <UButton
          v-if="row"
          color="neutral"
          variant="outline"
          :label="row.status === 'published' ? '비공개로' : '앱에 공개'"
          :icon="row.status === 'published' ? 'i-lucide-eye-off' : 'i-lucide-eye'"
          @click="setPublished(row.status !== 'published')"
        />
        <UButton
          icon="i-lucide-save"
          label="저장"
          :loading="saving"
          :disabled="errors.length > 0 || extracting"
          @click="save"
        />
      </div>
    </div>

    <UAlert
      v-if="templateNote"
      color="info"
      variant="subtle"
      icon="i-lucide-info"
      :title="templateNote"
      class="mb-4"
    />

    <UAlert
      v-if="loadError"
      color="error"
      variant="subtle"
      :title="loadError"
      class="mb-4"
    />

    <div class="grid gap-8 lg:grid-cols-[minmax(0,480px)_1fr]">
      <!-- 사진·미리보기 -->
      <section class="space-y-4">
        <UCard>
          <template #header>
            <div class="font-semibold">
              1. 레퍼런스 사진
            </div>
            <p class="mt-1 text-sm text-muted">
              직접 촬영했거나 사용 권한이 있는 사진만 올려 주세요. 사진에서 관절과 인물 외곽선을 브라우저에서 바로 추출합니다.
            </p>
          </template>
          <input
            ref="fileInput"
            type="file"
            accept="image/jpeg,image/png,image/webp"
            class="hidden"
            :disabled="extracting"
            @change="onFile"
          >
          <!-- 실제 버튼이라 키보드(Tab·Enter)로도 사진을 고를 수 있다 -->
          <UButton
            icon="i-lucide-upload"
            :loading="extracting"
            :disabled="extracting"
            :label="extracting ? '포즈 추출 중… (처음엔 모델을 받느라 10초 정도 걸려요)' : '사진 선택'"
            @click="fileInput?.click()"
          />
          <p
            v-if="extractInfo"
            class="mt-3 text-sm text-success"
          >
            {{ extractInfo }}
          </p>
          <UAlert
            v-if="extractError"
            color="error"
            variant="subtle"
            :title="extractError"
            class="mt-3"
          />
        </UCard>

        <UCard>
          <template #header>
            <div class="font-semibold">
              앱 미리보기
            </div>
            <p class="mt-1 text-sm text-muted">
              앱 카메라 화면처럼 사진(투명도) 위에 인물 외곽선과 관절 점을 겹쳐 보여줍니다.
            </p>
          </template>
          <PosePreview
            :image-src="imageSrc"
            :aspect-ratio="doc.aspect_ratio"
            :outline="doc.outline"
            :landmarks="doc.pose.landmarks"
            :opacity="opacity"
            :show-joints="showJoints"
          />
          <div class="mt-4 flex flex-wrap items-center gap-6">
            <div class="flex min-w-48 flex-1 items-center gap-3">
              <span class="text-sm text-muted">사진 투명도</span>
              <USlider
                v-model="opacity"
                :min="0"
                :max="1"
                :step="0.05"
                class="flex-1"
              />
            </div>
            <USwitch
              v-model="showJoints"
              label="관절 점"
            />
          </div>
          <p class="mt-2 text-xs text-muted">
            비율 {{ doc.aspect_ratio }} · 관절 {{ doc.pose.landmarks.filter(l => l[2] >= 0.5).length }}/33 · 외곽선 점 {{ doc.outline.length }}
          </p>
        </UCard>
      </section>

      <!-- 정보 입력 -->
      <section class="space-y-4">
        <UCard>
          <template #header>
            <div class="font-semibold">
              2. 프리셋 정보
            </div>
          </template>
          <div class="grid gap-4 sm:grid-cols-2">
            <UFormField
              label="ID"
              :help="isNew ? '영문 소문자·숫자·하이픈. 만든 뒤에는 바꿀 수 없습니다.' : '바꿀 수 없습니다.'"
              required
            >
              <UInput
                v-model="doc.id"
                :disabled="!isNew"
                placeholder="예: mirror-selfie"
                class="w-full"
              />
            </UFormField>
            <UFormField
              label="제목"
              required
            >
              <UInput
                v-model="doc.title"
                placeholder="예: 거울 셀카"
                class="w-full"
              />
            </UFormField>
            <UFormField
              label="탭"
              help="앱 구도 목록의 탭. 새 탭은 메뉴 [탭]에서 만듭니다."
              required
            >
              <USelect
                v-model="doc.category"
                :items="categoryItems"
                class="w-full"
              />
            </UFormField>
            <UFormField
              label="정렬 순서"
              help="작을수록 앞에 보입니다."
            >
              <UInputNumber
                v-model="doc.sort_order"
                :min="0"
                :step="10"
                class="w-full"
              />
            </UFormField>
            <UFormField
              label="한 줄 팁"
              class="sm:col-span-2"
            >
              <UInput
                v-model="doc.tip"
                placeholder="예: 살짝 밑에서 찍으면 다리가 길어 보여요"
                class="w-full"
              />
            </UFormField>
            <UFormField
              label="권장 카메라 각도 (도)"
              help="0 = 수평. 음수 = 아래에서 위로 올려 찍기 (예: 전신샷 -12). 앱이 이 각도에 맞으면 초록색으로 알려줍니다."
              class="sm:col-span-2"
            >
              <UInputNumber
                v-model="doc.camera.pitch_deg"
                :min="-45"
                :max="45"
                class="w-40"
              />
            </UFormField>
          </div>
        </UCard>

        <UCard>
          <template #header>
            <div class="flex items-center justify-between">
              <div class="font-semibold">
                3. 단계별 촬영 가이드
              </div>
              <UButton
                size="sm"
                color="neutral"
                variant="outline"
                icon="i-lucide-plus"
                label="단계 추가"
                @click="addStep"
              />
            </div>
          </template>
          <ol class="space-y-2">
            <li
              v-for="(_, i) in doc.guide"
              :key="i"
              class="flex items-center gap-2"
            >
              <span class="flex size-6 shrink-0 items-center justify-center rounded-full bg-elevated text-xs">{{ i + 1 }}</span>
              <UInput
                v-model="doc.guide[i]"
                placeholder="예: 폰을 무릎 높이까지 낮춰요"
                class="flex-1"
              />
              <UButton
                color="neutral"
                variant="ghost"
                icon="i-lucide-x"
                :aria-label="`${i + 1}단계 삭제`"
                @click="removeStep(i)"
              />
            </li>
          </ol>
        </UCard>

        <UAlert
          v-if="errors.length"
          color="warning"
          variant="subtle"
          title="저장하려면 확인해 주세요"
          :description="errors.join(' ')"
        />

        <div
          v-if="row"
          class="flex justify-end"
        >
          <UButton
            color="error"
            variant="ghost"
            icon="i-lucide-trash-2"
            label="프리셋 삭제"
            @click="confirmDelete = true"
          />
        </div>
      </section>
    </div>

    <!-- 4. 구도 도식: 사진에서 구도를 분석해 앱 판정(가이드 선·인물 자리)으로 저장 -->
    <UCard
      v-if="!isBuiltin"
      class="mt-8"
    >
      <template #header>
        <div class="flex flex-wrap items-center justify-between gap-3">
          <div>
            <div class="font-semibold">
              4. 구도 도식
            </div>
            <p class="mt-1 text-sm text-muted">
              사진 속 인물의 위치·크기·여백으로 구도를 분석해 앱 화면(세로 3:4)에 그려지는 모양으로 보여 줍니다.
              켜 두고 저장하면 앱이 <b>분홍 가이드 선</b>을 그리고, 인물이 <b>초록 자리</b>에 오면 "맞음"으로 판정합니다.
            </p>
          </div>
          <USwitch
            v-model="useComposition"
            :disabled="!analysis"
            label="이 구도로 앱에서 판정"
          />
        </div>
      </template>

      <p
        v-if="!analysis"
        class="text-sm text-muted"
      >
        1번에서 사람이 나온 사진을 올리면 구도를 분석합니다.
      </p>

      <div
        v-else
        class="grid gap-6 md:grid-cols-[minmax(0,320px)_1fr]"
      >
        <div class="space-y-3">
          <CompositionDiagram
            v-if="composition"
            :composition="composition"
            :image-src="imageSrc"
            :photo-opacity="diagramOpacity"
          />
          <div class="flex items-center gap-3">
            <span class="shrink-0 text-sm text-muted">사진 진하기</span>
            <USlider
              v-model="diagramOpacity"
              :min="0"
              :max="1"
              :step="0.05"
            />
          </div>
          <p class="text-xs text-muted">
            흐린 점선 = 삼분할 기준선(앱에는 안 그려짐) · 분홍 = 앱 가이드 · 초록 = 인물 자리 · 흰 윤곽 = 사진 속 인물
          </p>
        </div>

        <div class="space-y-5">
          <div>
            <div class="mb-2 flex flex-wrap items-center gap-2">
              <span class="font-semibold">분석</span>
              <UBadge
                color="primary"
                variant="subtle"
                :label="`가까운 구도: ${analysis.nearest}`"
              />
              <UBadge
                color="neutral"
                variant="subtle"
                :label="analysis.shotLabel"
              />
            </div>
            <ul class="space-y-1 text-sm">
              <li
                v-for="line in analysis.lines"
                :key="line"
                :class="line.startsWith('⚠') ? 'text-warning font-medium' : ''"
              >
                {{ line.startsWith('⚠') ? line : `· ${line}` }}
              </li>
            </ul>
          </div>

          <UAlert
            v-if="!options && composition"
            color="info"
            variant="subtle"
            icon="i-lucide-info"
            title="저장된 구도를 보여 주고 있습니다."
            description="가이드나 판정 방식을 바꾸려면 아래 버튼을 누르세요. 사진 분석으로 다시 만듭니다."
          >
            <template #actions>
              <UButton
                size="sm"
                label="바꾸기"
                @click="editOptions"
              />
            </template>
          </UAlert>

          <div
            v-if="options"
            class="space-y-4"
          >
            <UFormField
              label="앱에 그릴 가이드"
              help="배경(소실점·유도선 등)은 자동으로 못 찾으니 사진을 보고 고르세요."
            >
              <USelect
                v-model="options.guide"
                :items="guideItems"
                class="w-full sm:w-80"
              />
            </UFormField>
            <UFormField label="맞춤 판정 방식">
              <URadioGroup
                v-model="options.detect"
                :items="detectItems"
              />
            </UFormField>
            <UFormField
              v-if="options.detect === 'face'"
              :label="`얼굴 위치 여유: 화면 높이의 ${Math.round(options.tolerance * 100)}%`"
              help="작을수록 정확히 맞춰야 초록이 됩니다. 기본 6%."
            >
              <USlider
                v-model="options.tolerance"
                :min="0.03"
                :max="0.12"
                :step="0.01"
                class="sm:w-80"
              />
            </UFormField>
            <USwitch
              v-if="analysis.person.gaze"
              v-model="options.useGaze"
              :label="`시선 방향도 판정 (사진 속 인물이 화면 ${analysis.person.gaze === 'left' ? '왼쪽' : '오른쪽'}을 봄)`"
            />
            <UButton
              color="neutral"
              variant="outline"
              size="sm"
              icon="i-lucide-wand-sparkles"
              label="자동 추천으로 되돌리기"
              @click="resetComposition"
            />
          </div>

          <p
            v-if="composition"
            class="text-xs text-muted"
          >
            권장 각도 {{ -doc.camera.pitch_deg - 4 }}° ~ {{ -doc.camera.pitch_deg + 4 }}° (2번의 권장 카메라 각도 기준) ·
            {{ composition.size_fixed ? '크기도 맞춰야 함 (클로즈업·전신)' : '크기는 자유' }} ·
            옛 앱 버전에서는 이 사진의 관절로 판정합니다.
          </p>
        </div>
      </div>
    </UCard>

    <UModal
      v-model:open="confirmDelete"
      title="프리셋을 삭제할까요?"
      description="사진과 포즈 데이터가 함께 삭제되며 되돌릴 수 없습니다. 앱에서도 바로 사라집니다."
    >
      <template #footer>
        <div class="flex w-full justify-end gap-2">
          <UButton
            color="neutral"
            variant="outline"
            label="취소"
            @click="confirmDelete = false"
          />
          <UButton
            color="error"
            label="삭제"
            @click="remove"
          />
        </div>
      </template>
    </UModal>
  </UContainer>
</template>
