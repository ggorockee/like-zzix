import { CATEGORY_LABELS } from '~/utils/preset'

/** 관리자 API의 탭 (claudedocs/2-설계/2.8) */
export interface CategoryRow {
  id: string
  name: string
  sort_order: number
  visible: boolean
  count: number
  builtin: boolean
  updated_at: string
  updated_by: string
}

/** 탭 목록과 id → 이름. 불러오기 전·실패 시에는 기본 4개 이름을 쓴다 */
export function useCategories() {
  const { api } = useApi()
  const { data, refresh, status, error } = useAsyncData('admin-categories',
    () => api<{ items: CategoryRow[] }>('/admin/v1/categories').then(r => r.items),
    { default: () => [] as CategoryRow[] })

  const labels = computed<Record<string, string>>(() => {
    const out: Record<string, string> = { ...CATEGORY_LABELS }
    for (const c of data.value) out[c.id] = c.name
    return out
  })
  const items = computed(() => data.value.map(c => ({
    value: c.id,
    label: c.visible ? c.name : `${c.name} (숨김: 앱에 안 보임)`
  })))
  return { categories: data, labels, items, refresh, status, error }
}
