import { describe, expect, it } from 'vitest'
import { adLabel, loginMethods } from '../app/utils/user'

describe('loginMethods', () => {
  it('소셜 연결 뒤에 비밀번호가 있으면 이메일', () => {
    expect(loginMethods({ providers: ['google', 'kakao'], has_password: true })).toEqual(['Google', '카카오', '이메일'])
  })
})

describe('adLabel', () => {
  it('광고 상태 구분', () => {
    expect(adLabel({ ad_free: false, ad_free_reason: '' })).toBe('광고 보임')
    expect(adLabel({ ad_free: true, ad_free_reason: 'staff' })).toBe('광고 없음 (스태프)')
    expect(adLabel({ ad_free: true, ad_free_reason: 'admin' })).toBe('광고 없음 (관리자)')
  })
})
