<script setup lang="ts">
import type { CategoryRow } from '~/composables/useCategories'

/** 앱 구도 목록의 탭 (claudedocs/2-설계/2.8). 순서·이름·숨김은 저장하면 앱에 바로 반영된다 */
const { api } = useApi()
const toast = useToast()
const { categories, refresh, status, error } = useCategories()

const columns = [
  { accessorKey: 'order', header: '순서' },
  { accessorKey: 'name', header: '탭 이름', meta: { class: { td: 'min-w-40' } } },
  { accessorKey: 'count', header: '구도 수', meta: { class: { th: 'hidden sm:table-cell', td: 'hidden sm:table-cell' } } },
  { accessorKey: 'visible', header: '앱에 보임' },
  { accessorKey: 'actions', header: '' }
]

const busy = ref<string | null>(null)
const names = ref<Record<string, string>>({})
watch(categories, (list) => {
  names.value = Object.fromEntries(list.map(c => [c.id, c.name]))
}, { immediate: true })

async function put(c: CategoryRow, patch: Partial<CategoryRow>, message: string) {
  busy.value = c.id
  try {
    const body = { id: c.id, name: c.name, sort_order: c.sort_order, visible: c.visible, ...patch }
    await api(`/admin/v1/categories/${c.id}`, { method: 'PUT', body })
    toast.add({ title: message, description: '앱에 바로 반영됩니다.', color: 'success' })
    await refresh()
  } catch (e) {
    toast.add({ title: '바꾸지 못했습니다', description: apiErrorMessage(e), color: 'error' })
  } finally {
    busy.value = null
  }
}

function setVisible(c: CategoryRow, visible: boolean) {
  put(c, { visible }, visible ? `"${c.name}" 탭을 보이게 했습니다` : `"${c.name}" 탭을 숨겼습니다`)
}

function rename(c: CategoryRow) {
  const name = (names.value[c.id] ?? '').trim()
  if (!name || name === c.name) return
  put(c, { name }, `탭 이름을 "${name}"(으)로 바꿨습니다`)
}

/** 위·아래 탭과 순서를 바꾼다 (같은 번호면 10 간격으로 다시 매김) */
async function move(index: number, dir: -1 | 1) {
  const list = [...categories.value]
  const j = index + dir
  if (j < 0 || j >= list.length) return
  ;[list[index], list[j]] = [list[j]!, list[index]!]
  busy.value = list[j]!.id
  try {
    for (const [i, c] of list.entries()) {
      const order = (i + 1) * 10
      if (c.sort_order !== order) {
        await api(`/admin/v1/categories/${c.id}`, { method: 'PUT', body: { id: c.id, name: c.name, sort_order: order, visible: c.visible } })
      }
    }
    toast.add({ title: '순서를 바꿨습니다', color: 'success' })
  } catch (e) {
    toast.add({ title: '순서를 바꾸지 못했습니다', description: apiErrorMessage(e), color: 'error' })
  } finally {
    busy.value = null
    await refresh()
  }
}

// ── 새 탭 ──
const adding = ref(false)
const newName = ref('')
const nameError = computed(() => {
  const n = newName.value.trim()
  if (!n) return '이름을 입력하세요'
  if ([...n].length > 12) return '12글자까지'
  if (categories.value.some(c => c.name === n)) return '같은 이름의 탭이 있습니다'
  return ''
})

async function add() {
  if (nameError.value) return
  adding.value = true
  // 영문 id는 관리자가 신경 쓰지 않게 자동으로 (앱·서버 내부에서만 씀)
  const id = `tab-${Date.now().toString(36)}`
  const last = categories.value.at(-1)?.sort_order ?? 0
  try {
    await api('/admin/v1/categories', { method: 'POST', body: { id, name: newName.value.trim(), sort_order: last + 10, visible: true } })
    toast.add({ title: `"${newName.value.trim()}" 탭을 만들었습니다`, description: '구도 편집 화면의 [탭]에서 고르면 이 탭에 들어갑니다.', color: 'success' })
    newName.value = ''
    await refresh()
  } catch (e) {
    toast.add({ title: '만들지 못했습니다', description: apiErrorMessage(e), color: 'error' })
  } finally {
    adding.value = false
  }
}

// ── 삭제 ──
const deleting = ref<CategoryRow | null>(null)
async function remove() {
  const c = deleting.value
  if (!c) return
  try {
    await api(`/admin/v1/categories/${c.id}`, { method: 'DELETE' })
    toast.add({ title: `"${c.name}" 탭을 지웠습니다`, color: 'neutral' })
    await refresh()
  } catch (e) {
    toast.add({ title: '지우지 못했습니다', description: apiErrorMessage(e), color: 'error' })
  } finally {
    deleting.value = null
  }
}
</script>

<template>
  <UContainer class="py-4 sm:py-8">
    <div class="mb-6">
      <h1 class="text-2xl font-bold">
        탭
      </h1>
      <p class="mt-1 text-sm text-muted">
        앱 구도 목록 위쪽의 탭입니다. 이름·순서·숨기기를 바꾸면 앱에 바로 반영됩니다.
        "카페"처럼 공간별 탭을 만들고, 구도 편집 화면에서 그 탭을 고르세요.
        숨긴 탭의 구도는 앱에 보이지 않습니다. 처음부터 있던 4개 탭은 옛 앱 버전 때문에 지울 수 없고 숨기기만 됩니다.
      </p>
    </div>

    <UAlert
      v-if="error"
      color="error"
      variant="subtle"
      :title="apiErrorMessage(error)"
      class="mb-4"
    />

    <UCard class="mb-6">
      <form
        class="flex flex-wrap items-end gap-3"
        @submit.prevent="add"
      >
        <UFormField
          label="새 탭 이름"
          :error="newName ? nameError || undefined : undefined"
          class="min-w-56 flex-1"
        >
          <UInput
            v-model="newName"
            placeholder="예: 카페"
            class="w-full"
            :maxlength="12"
          />
        </UFormField>
        <UButton
          type="submit"
          icon="i-lucide-plus"
          label="탭 만들기"
          :loading="adding"
          :disabled="!!nameError"
        />
      </form>
    </UCard>

    <UTable
      :data="categories"
      :columns="columns"
      :loading="status === 'pending'"
      empty="탭이 없습니다."
      class="rounded-lg border border-default"
    >
      <template #order-cell="{ row }">
        <div class="flex gap-1">
          <UButton
            size="xs"
            color="neutral"
            variant="ghost"
            icon="i-lucide-arrow-up"
            :disabled="row.index === 0 || !!busy"
            :aria-label="`${row.original.name} 위로`"
            @click="move(row.index, -1)"
          />
          <UButton
            size="xs"
            color="neutral"
            variant="ghost"
            icon="i-lucide-arrow-down"
            :disabled="row.index === categories.length - 1 || !!busy"
            :aria-label="`${row.original.name} 아래로`"
            @click="move(row.index, 1)"
          />
        </div>
      </template>
      <template #name-cell="{ row }">
        <div class="flex items-center gap-2">
          <UInput
            v-model="names[row.original.id]"
            size="sm"
            :maxlength="12"
            class="w-36"
            @keydown.enter="rename(row.original)"
          />
          <UButton
            v-if="(names[row.original.id] ?? '').trim() && names[row.original.id]!.trim() !== row.original.name"
            size="xs"
            label="이름 저장"
            :loading="busy === row.original.id"
            @click="rename(row.original)"
          />
          <UBadge
            v-if="row.original.builtin"
            size="sm"
            color="neutral"
            variant="subtle"
            label="기본"
            class="hidden sm:inline-flex"
          />
        </div>
        <div class="mt-1 text-xs text-muted sm:hidden">
          구도 {{ row.original.count }}개
        </div>
      </template>
      <template #count-cell="{ row }">
        <NuxtLink
          :to="{ path: '/presets', query: { tab: row.original.id } }"
          class="text-primary hover:underline"
        >
          {{ row.original.count }}개
        </NuxtLink>
      </template>
      <template #visible-cell="{ row }">
        <USwitch
          :model-value="row.original.visible"
          :disabled="busy === row.original.id"
          :aria-label="`${row.original.name} 앱에 보임`"
          @update:model-value="(v: boolean) => setVisible(row.original, v)"
        />
      </template>
      <template #actions-cell="{ row }">
        <UButton
          v-if="!row.original.builtin"
          size="xs"
          color="error"
          variant="ghost"
          icon="i-lucide-trash-2"
          :disabled="row.original.count > 0"
          :title="row.original.count > 0 ? '구도를 다른 탭으로 옮긴 뒤 지울 수 있습니다' : '탭 지우기'"
          :aria-label="`${row.original.name} 지우기`"
          @click="deleting = row.original"
        />
      </template>
    </UTable>

    <UModal
      :open="!!deleting"
      :title="`'${deleting?.name}' 탭을 지울까요?`"
      description="빈 탭만 지울 수 있습니다. 되돌릴 수 없으니 다시 쓰려면 새로 만드세요."
      @update:open="(v: boolean) => { if (!v) deleting = null }"
    >
      <template #footer>
        <div class="flex w-full justify-end gap-2">
          <UButton
            color="neutral"
            variant="outline"
            label="취소"
            @click="deleting = null"
          />
          <UButton
            color="error"
            label="지우기"
            @click="remove"
          />
        </div>
      </template>
    </UModal>
  </UContainer>
</template>
