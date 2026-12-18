<script setup lang="ts">
import type { AdminConfig } from '~/composables/useAuth'
import type { PresetRow, PresetSort, StatusFilter } from '~/utils/preset'
import { PRESET_SORTS, appVisibility, filterSortPresets, parsePresetSort, parseStatusFilter } from '~/utils/preset'

const { api, adminImageUrl } = useApi()
const toast = useToast()
const { labels: categoryLabels, categories } = useCategories()
const route = useRoute()
const router = useRouter()
// 거르기·정렬은 주소에 남겨 새로고침·편집 후 돌아와도 유지 (?tab=&status=&sort=, 기본값은 주소에서 뺌)
function setQuery(key: string, value: string, fallback: string) {
  const query = Object.fromEntries(Object.entries(route.query).filter(([k]) => k !== key))
  router.replace({ query: value === fallback ? query : { ...query, [key]: value } })
}
// 탭으로 거르기 (탭 화면의 구도 수에서 들어옴)
const tab = computed({
  get: () => (typeof route.query.tab === 'string' ? route.query.tab : 'all'),
  set: v => setQuery('tab', v, 'all')
})
const statusFilter = computed<StatusFilter>({
  get: () => parseStatusFilter(route.query.status),
  set: v => setQuery('status', v, 'all')
})
const sort = computed<PresetSort>({
  get: () => parsePresetSort(route.query.sort),
  set: v => setQuery('sort', v, 'order')
})
const filtered = computed(() => statusFilter.value !== 'all' || sort.value !== 'order')
function resetFilters() {
  const { status: _s, sort: _o, ...rest } = route.query
  router.replace({ query: rest })
}
const tabItems = computed(() => [{ value: 'all', label: '모든 탭' }, ...categories.value.map(c => ({ value: c.id, label: c.visible ? c.name : `${c.name} (숨김)` }))])

const { data, refresh, status, error } = await useAsyncData('admin-presets', () =>
  api<{ items: PresetRow[] }>('/admin/v1/presets')
)
const { data: config } = await useAsyncData('admin-config', () => api<AdminConfig>('/admin/v1/config'))
const templates = computed(() => config.value?.templates ?? [])
const allRows = computed(() => data.value?.items ?? [])
// 탭만 거른 행 (위쪽 개수 안내용) / 공개 상태까지 거르고 정렬한 행 (표)
const tabRows = computed(() => filterSortPresets(allRows.value, { tab: tab.value }))
const rows = computed(() => filterSortPresets(allRows.value, { tab: tab.value, status: statusFilter.value, sort: sort.value }))
const visibility = (row: PresetRow) => appVisibility(row, templates.value)
const visibleCount = computed(() => tabRows.value.filter(r => visibility(r).visible).length)
const legacyCount = computed(() => tabRows.value.filter(r => visibility(r).kindLabel === '사진 프리셋' && !visibility(r).visible).length)
const publishedCount = computed(() => tabRows.value.filter(r => r.status === 'published').length)
const statusItems = computed(() => [
  { value: 'all', label: `공개 상태 전체 (${tabRows.value.length})` },
  { value: 'published', label: `공개만 (${publishedCount.value})` },
  { value: 'draft', label: `비공개만 (${tabRows.value.length - publishedCount.value})` }
])
const emptyText = computed(() => statusFilter.value === 'published'
  ? '공개된 프리셋이 없습니다.'
  : statusFilter.value === 'draft' ? '비공개 프리셋이 없습니다.' : '프리셋이 없습니다.')

const columns = [
  // 휴대폰에서는 사진·이름·공개·편집만 보이게 (나머지는 sm 이상)
  { accessorKey: 'image', header: '사진' },
  { accessorKey: 'title', header: '프리셋', meta: { class: { td: 'whitespace-normal min-w-32' } } },
  { accessorKey: 'category', header: '카테고리', meta: { class: { th: 'hidden sm:table-cell', td: 'hidden sm:table-cell' } } },
  { accessorKey: 'status', header: '공개' },
  { accessorKey: 'app', header: '앱에서', meta: { class: { th: 'hidden sm:table-cell', td: 'hidden sm:table-cell' } } },
  { accessorKey: 'sort_order', header: '정렬', meta: { class: { th: 'hidden sm:table-cell', td: 'hidden sm:table-cell' } } },
  { accessorKey: 'updated', header: '최근 수정', meta: { class: { th: 'hidden sm:table-cell', td: 'hidden sm:table-cell' } } },
  { accessorKey: 'actions', header: '' }
]

const busy = ref<string | null>(null)

async function togglePublish(row: PresetRow, value: boolean) {
  busy.value = row.id
  try {
    await api(`/admin/v1/presets/${row.id}/status`, {
      method: 'PATCH',
      body: { status: value ? 'published' : 'draft' }
    })
    toast.add({
      title: value ? `"${row.doc.title}" 공개` : `"${row.doc.title}" 비공개`,
      description: value ? '앱이 다음에 프리셋을 불러올 때 보입니다.' : '앱 목록에서 빠집니다.',
      color: value ? 'success' : 'neutral'
    })
    await refresh()
  } catch (e) {
    toast.add({ title: '변경하지 못했습니다', description: apiErrorMessage(e), color: 'error' })
  } finally {
    busy.value = null
  }
}

const fmt = (iso: string) => new Date(iso).toLocaleString('ko-KR', { dateStyle: 'short', timeStyle: 'short' })
</script>

<template>
  <UContainer class="py-4 sm:py-8">
    <div class="mb-6 flex flex-wrap items-end justify-between gap-4">
      <div>
        <h1 class="text-2xl font-bold">
          구도 프리셋
        </h1>
        <p class="mt-1 text-sm text-muted">
          전체 {{ tabRows.length }}개 · 공개 {{ publishedCount }}개 · 지금 앱에 보이는 것 {{ visibleCount }}개<span v-if="legacyCount"> · 앱에 안 나오는 옛 초안 {{ legacyCount }}개</span>.
          앱에 내장된 구도 {{ templates.length }}개는 모두 여기서 관리합니다.
        </p>
      </div>
      <div class="flex w-full flex-wrap gap-2 sm:w-auto">
        <USelect
          v-model="tab"
          :items="tabItems"
          class="w-full sm:w-44"
          aria-label="탭으로 거르기"
        />
        <USelect
          v-model="statusFilter"
          :items="statusItems"
          class="w-[calc(50%-0.25rem)] sm:w-48"
          aria-label="공개·비공개로 거르기"
        />
        <USelect
          v-model="sort"
          :items="PRESET_SORTS"
          class="w-[calc(50%-0.25rem)] sm:w-40"
          aria-label="정렬"
        />
        <UButton
          icon="i-lucide-plus"
          label="새 프리셋"
          :to="tab === 'all' ? '/presets/new' : `/presets/new?tab=${tab}`"
        />
      </div>
    </div>

    <p
      v-if="filtered"
      class="mb-3 flex flex-wrap items-center gap-2 text-sm text-muted"
    >
      {{ rows.length }}개 표시 중<span v-if="sort !== 'order'"> · 앱에서는 '앱 표시 순서'대로 보입니다</span>
      <UButton
        size="xs"
        color="neutral"
        variant="link"
        label="거르기·정렬 해제"
        @click="resetFilters"
      />
    </p>

    <UAlert
      v-if="error"
      color="error"
      variant="subtle"
      :title="apiErrorMessage(error)"
      class="mb-4"
    />

    <UTable
      :data="rows"
      :columns="columns"
      :loading="status === 'pending'"
      :empty="emptyText"
      class="rounded-lg border border-default"
    >
      <template #image-cell="{ row }">
        <img
          v-if="row.original.image_etag"
          :src="adminImageUrl(row.original.id, row.original.image_etag)"
          alt=""
          class="size-14 rounded-md object-cover"
          crossorigin="use-credentials"
        >
        <div
          v-else
          class="flex size-14 items-center justify-center rounded-md bg-elevated text-xs text-muted"
        >
          윤곽선만
        </div>
      </template>
      <template #title-cell="{ row }">
        <NuxtLink
          :to="`/presets/${row.original.id}`"
          class="font-medium hover:underline"
        >
          {{ row.original.doc.title }}
        </NuxtLink>
        <div class="text-xs text-muted">
          {{ row.original.id }} · {{ visibility(row.original).kindLabel }}
        </div>
        <!-- 휴대폰에서는 '앱에서' 열이 숨으므로 이름 아래에 표시 -->
        <UBadge
          class="mt-1 sm:hidden"
          :color="visibility(row.original).color"
          variant="subtle"
          :label="visibility(row.original).label"
        />
      </template>
      <template #app-cell="{ row }">
        <UTooltip
          :text="visibility(row.original).note"
          :disabled="!visibility(row.original).note"
        >
          <UBadge
            :color="visibility(row.original).color"
            variant="subtle"
            :label="visibility(row.original).label"
          />
        </UTooltip>
      </template>
      <template #category-cell="{ row }">
        <UBadge
          color="neutral"
          variant="subtle"
          :label="categoryLabels[row.original.doc.category] ?? row.original.doc.category"
        />
      </template>
      <template #status-cell="{ row }">
        <USwitch
          :model-value="row.original.status === 'published'"
          :loading="busy === row.original.id"
          :label="row.original.status === 'published' ? '공개' : '비공개'"
          @update:model-value="(v: boolean) => togglePublish(row.original, v)"
        />
      </template>
      <template #updated-cell="{ row }">
        <div class="text-sm">
          {{ fmt(row.original.updated_at) }}
        </div>
        <div class="text-xs text-muted">
          {{ row.original.updated_by }}
        </div>
      </template>
      <template #actions-cell="{ row }">
        <UButton
          color="neutral"
          variant="ghost"
          icon="i-lucide-pencil"
          label="편집"
          :to="`/presets/${row.original.id}`"
        />
      </template>
    </UTable>
  </UContainer>
</template>
