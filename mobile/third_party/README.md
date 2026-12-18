# third_party

pub.dev 패키지의 수정 사본. 원본 라이선스(BSD-3-Clause)는 각 폴더의 LICENSE. 바꾼 곳은 소스에서 `[LikeZZIX]`로 검색.

| 패키지 | 원본 버전 | 바꾼 점 | 이유 |
|---|---|---|---|
| camera_android_camerax | 0.7.6+1 | 미리보기·촬영·인식 해상도를 따로 지정(4:3), 인식 프레임을 변환 전에 초당 약 16장으로 제한 | 저장 사진이 720p로 제한되고, 720p 프레임 복사로 CPU 약 250%를 쓰던 문제 |
| camera_android_camerax | 0.7.6+1 | 미리보기를 GL 렌더러로 거쳐 색감 필터 적용, 채널 `likezzix/camera_effect`, 사진 필터 (`LikeZzix*.java`, `PreviewProxyApi`) | 실시간 뷰티 보정 1단계 (`claudedocs/2-설계/2.7-실시간-뷰티-보정.md`) |
| camera_avfoundation | 0.11.1 | 해상도 프리셋과 관계없이 사진은 최대 해상도로 저장 | 저장 사진이 720p로 제한되던 문제 |
| camera_avfoundation | 0.11.1 | 미리보기 프레임에 Core Image 색감 필터, 같은 채널·사진 필터 (`LikeZzixEffect.swift`, `copyPixelBuffer`) | 실시간 뷰티 보정 1단계 |

버전을 올릴 때: 새 버전을 pub cache에서 복사(example·test 제외) → `[LikeZZIX]` 부분을 다시 적용하고 `LikeZzix*` 파일을 옮김 → 실기기에서 저장 해상도·CPU·필터(미리보기 방향, 저장 색) 확인.
