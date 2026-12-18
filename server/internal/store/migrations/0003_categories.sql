-- 앱 구도 목록의 탭. 관리자 콘솔에서 추가·이름·순서·숨김을 바꾼다.
-- 처음 4개 id는 옛 앱이 아는 값이라 지우지 않는다(숨기기만).
CREATE TABLE categories (
    id          text PRIMARY KEY,
    name        text        NOT NULL,
    sort_order  integer     NOT NULL DEFAULT 0,
    visible     boolean     NOT NULL DEFAULT true,
    updated_at  timestamptz NOT NULL DEFAULT now(),
    updated_by  text        NOT NULL DEFAULT ''
);

INSERT INTO categories (id, name, sort_order, updated_by) VALUES
    ('full_body', '기본/인물', 10, 'migration'),
    ('cafe',      '배경/여행', 20, 'migration'),
    ('look_back', '포즈/느낌', 30, 'migration'),
    ('side',      '특수/2인',  40, 'migration');
