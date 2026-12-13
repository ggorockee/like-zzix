/** 관리자 회원 목록 한 줄 (서버 /admin/v1/users) */
export interface UserRow {
  id: number
  email: string
  display_name: string
  role: 'member' | 'staff'
  created_at: string
  last_login_at: string
  providers: string[]
  has_password: boolean
  ad_free: boolean
  ad_free_reason: '' | 'staff' | 'admin'
}

export const PROVIDER_LABELS: Record<string, string> = {
  google: 'Google',
  apple: 'Apple',
  kakao: '카카오',
  email: '이메일'
}

/** 로그인 방법 표시: 소셜 연결 + 비밀번호가 있으면 이메일 */
export function loginMethods(row: Pick<UserRow, 'providers' | 'has_password'>): string[] {
  const list = row.providers.map(p => PROVIDER_LABELS[p] ?? p)
  if (row.has_password) list.push(PROVIDER_LABELS.email!)
  return list
}

/** 광고 표시 상태 문구 */
export function adLabel(row: Pick<UserRow, 'ad_free' | 'ad_free_reason'>): string {
  if (!row.ad_free) return '광고 보임'
  return row.ad_free_reason === 'admin' ? '광고 없음 (관리자)' : '광고 없음 (스태프)'
}
