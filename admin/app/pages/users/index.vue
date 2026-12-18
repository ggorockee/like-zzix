<script setup lang="ts">
import type { UserRow } from '~/utils/user'
import { adLabel, loginMethods } from '~/utils/user'

const { api } = useApi()
const toast = useToast()

const q = ref('')
// 입력이 멈추고 0.3초 뒤에 검색
const query = ref('')
let timer: ReturnType<typeof setTimeout> | undefined
watch(q, (v) => {
  clearTimeout(timer)
  timer = setTimeout(() => (query.value = v.trim()), 300)
})
const { data, refresh, status, error } = await useAsyncData(
  'admin-users',
  () => api<{ items: UserRow[], counts: Record<string, number> }>('/admin/v1/users', { query: { q: query.value } }),
  { watch: [query] }
)
const rows = computed(() => data.value?.items ?? [])
const counts = computed(() => data.value?.counts ?? {})

const columns = [
  // 휴대폰에서는 회원·스태프만 보이게 (나머지는 sm 이상)
  { accessorKey: 'user', header: '회원', meta: { class: { td: 'whitespace-normal min-w-40' } } },
  { accessorKey: 'methods', header: '로그인 방법', meta: { class: { th: 'hidden sm:table-cell', td: 'hidden sm:table-cell' } } },
  { accessorKey: 'ads', header: '광고', meta: { class: { th: 'hidden md:table-cell', td: 'hidden md:table-cell' } } },
  { accessorKey: 'dates', header: '가입 · 최근 로그인', meta: { class: { th: 'hidden lg:table-cell', td: 'hidden lg:table-cell' } } },
  { accessorKey: 'role', header: '스태프' }
]

const busy = ref<number | null>(null)
async function setStaff(row: UserRow, staff: boolean) {
  busy.value = row.id
  try {
    await api(`/admin/v1/users/${row.id}/role`, { method: 'PATCH', body: { role: staff ? 'staff' : 'member' } })
    toast.add({
      title: staff ? `${row.email || row.display_name} 스태프 지정` : `${row.email || row.display_name} 일반 회원으로`,
      description: staff ? '앱을 다시 열거나 MY 화면을 열면 광고가 사라집니다.' : '앱을 다시 열면 광고가 다시 보입니다.',
      color: staff ? 'success' : 'neutral'
    })
    await refresh()
  } catch (e) {
    toast.add({ title: '바꾸지 못했습니다', description: apiErrorMessage(e), color: 'error' })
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
          회원
        </h1>
        <p class="mt-1 text-sm text-muted">
          일반 {{ counts.member ?? 0 }}명 · 스태프 {{ counts.staff ?? 0 }}명.
          스태프와 관리자 이메일(콘솔 로그인 허용 목록)로 로그인한 회원은 앱에서 광고가 보이지 않습니다.
        </p>
      </div>
      <UInput
        v-model="q"
        icon="i-lucide-search"
        placeholder="이메일·이름 검색"
        class="w-full sm:w-64"
      />
    </div>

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
      empty="회원이 없습니다."
      class="rounded-lg border border-default"
    >
      <template #user-cell="{ row }">
        <div class="font-medium">
          {{ row.original.email || `(이메일 없음 · ${loginMethods(row.original).join(', ') || '로그인 방법 없음'})` }}
        </div>
        <div class="text-xs text-muted">
          {{ row.original.display_name || '이름 없음' }} · #{{ row.original.id }}
        </div>
        <!-- 휴대폰에서는 숨은 열 대신 한 줄 요약 -->
        <div class="mt-1 text-xs text-muted sm:hidden">
          {{ loginMethods(row.original).join(', ') }} · {{ adLabel(row.original) }}
        </div>
      </template>
      <template #methods-cell="{ row }">
        <div class="flex flex-wrap gap-1">
          <UBadge
            v-for="m in loginMethods(row.original)"
            :key="m"
            color="neutral"
            variant="subtle"
            :label="m"
          />
        </div>
      </template>
      <template #ads-cell="{ row }">
        <UBadge
          :color="row.original.ad_free ? 'success' : 'neutral'"
          variant="subtle"
          :label="adLabel(row.original)"
        />
      </template>
      <template #dates-cell="{ row }">
        <div class="text-sm">
          {{ fmt(row.original.created_at) }}
        </div>
        <div class="text-xs text-muted">
          {{ fmt(row.original.last_login_at) }}
        </div>
      </template>
      <template #role-cell="{ row }">
        <USwitch
          :model-value="row.original.role === 'staff'"
          :loading="busy === row.original.id"
          :label="row.original.role === 'staff' ? '스태프' : '일반'"
          @update:model-value="(v: boolean) => setStaff(row.original, v)"
        />
      </template>
    </UTable>
    <p class="mt-3 text-xs text-muted">
      최근 가입 순으로 200명까지 보입니다. 더 찾으려면 검색하세요.
    </p>
  </UContainer>
</template>
