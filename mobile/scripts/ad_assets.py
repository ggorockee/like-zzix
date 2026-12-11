"""Google Ads 앱 캠페인용 라익찍스 광고 동영상(약 11초)과 이미지를 만든다 (2026-12-11).

앱 화면 원본(build/store_screenshots/*.png, integration_test/store_screenshots_test.dart 로 생성)과
앱 아이콘으로 장면을 그려 ffmpeg(imageio-ffmpeg 에 포함)으로 MP4 를 만든다. 무음 트랙을 넣는다.
돌려받엔 yen-back/mobile/scripts/ad_assets.py 와 같은 구성.

실행 (mobile 폴더에서):
  uv run --with pillow --with imageio-ffmpeg python scripts/ad_assets.py stills   # 이미지 6장 + 미리보기
  uv run --with pillow --with imageio-ffmpeg python scripts/ad_assets.py video    # 세로·정사각·가로 동영상
  uv run --with pillow --with imageio-ffmpeg python scripts/ad_assets.py video_b  # 두 번째 가로 동영상
결과는 build/ad_assets/ (커밋하지 않음). 업로드는 Google Ads 애셋 라이브러리 → 업로드 → "내 동영상 광고 저장 채널".
"""

import os
import subprocess
import sys

import imageio_ffmpeg
from PIL import Image, ImageDraw, ImageFilter, ImageFont

M = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(M, "build", "ad_assets")
FONT = "/System/Library/Fonts/AppleSDGothicNeo.ttc"


def F(sz, b=True):
    return ImageFont.truetype(FONT, int(sz), index=6 if b else 2)


PINK = (255, 90, 120)
GREEN = (48, 230, 160)
BG = (24, 22, 32)
INK = (255, 255, 255)
SUB = (255, 228, 234)
WHITE = (255, 255, 255)

icon = Image.open(f"{M}/assets/branding/icon.png").convert("RGBA")
SHOT_KEYS = ["01_perfect_match", "02_presets", "03_angle_guide", "04_lock"]
shots = {
    k: Image.open(f"{M}/build/store_screenshots/{k}.png").convert("RGB")
    for k in SHOT_KEYS
}


def ease(x):
    x = max(0, min(1, x))
    return 1 - (1 - x) ** 3


def ctext(d, W, y, t, f, fill):
    d.text(((W - d.textlength(t, font=f)) / 2, y), t, font=f, fill=fill)


def rounded(img, r):
    m = Image.new("L", img.size, 0)
    ImageDraw.Draw(m).rounded_rectangle(
        [0, 0, img.size[0] - 1, img.size[1] - 1], radius=r, fill=255
    )
    return m


def paste_shadowed(base, img, xy, r):
    w, h = img.size
    pad = 60
    sh = Image.new("RGBA", (w + 2 * pad, h + 2 * pad), (0, 0, 0, 0))
    ImageDraw.Draw(sh).rounded_rectangle(
        [pad, pad + 16, pad + w, pad + h + 16], radius=r, fill=(0, 0, 0, 110)
    )
    sh = sh.filter(ImageFilter.GaussianBlur(24))
    base.paste(sh, (xy[0] - pad, xy[1] - pad), sh)
    base.paste(img, xy, rounded(img, r))


def paste_icon(base, size, xy):
    ic = icon.resize((size, size), Image.LANCZOS)
    d = ImageDraw.Draw(base)
    d.rounded_rectangle(
        [xy[0] - 8, xy[1] - 8, xy[0] + size + 8, xy[1] + size + 8],
        radius=size * 0.24,
        fill=WHITE,
    )
    base.paste(ic, xy, rounded(ic, int(size * 0.22)))


def scene_brand(W, H, p, lines, sub, badge=None):
    """분홍 배경 + 아이콘 + 큰 문구 (도입·마무리 장면)."""
    im = Image.new("RGB", (W, H), PINK)
    d = ImageDraw.Draw(im)
    u = min(W, H)
    horiz = W / H > 1.3
    a = ease(p * 3)
    isz = int(u * (0.24 if not horiz else 0.28))
    fs = u * (0.085 if not horiz else 0.08)
    ss = u * 0.042
    blockh = (
        isz
        + u * 0.07
        + len(lines) * fs * 1.25
        + (u * 0.03 + len(sub) * ss * 1.35 if sub else 0)
        + (u * 0.12 if badge else 0)
    )
    y0 = (H - blockh) / 2 + (1 - a) * u * 0.05
    paste_icon(im, isz, (int((W - isz) / 2), int(y0)))
    y = y0 + isz + u * 0.07
    for t in lines:
        ctext(d, W, y, t, F(fs), WHITE)
        y += fs * 1.25
    y += u * 0.03
    for t in sub:
        ctext(d, W, y, t, F(ss, False), SUB)
        y += ss * 1.35
    if badge:
        bf = F(u * 0.045)
        tw = d.textlength(badge, font=bf)
        bh = u * 0.09
        y += u * 0.03
        d.rounded_rectangle(
            [(W - tw) / 2 - u * 0.06, y, (W + tw) / 2 + u * 0.06, y + bh],
            radius=bh / 2,
            fill=GREEN,
        )
        ctext(d, W, y + (bh - u * 0.045) / 2 - u * 0.008, badge, bf, BG)
    return im


def scene_phone(W, H, p, key, title, sub, crop_top=0.0):
    """어두운 배경 + 앱 화면 + 문구. crop_top 은 화면 위쪽을 잘라 사람이 보이게 하는 비율."""
    im = Image.new("RGB", (W, H), BG)
    d = ImageDraw.Draw(im)
    a = ease(p * 2.2)
    s = shots[key]
    s = s.crop((0, int(s.height * crop_top), s.width, s.height))
    horiz = W / H > 1.3
    if horiz:
        ph_h = int(H * 1.02)
        ph = s.resize((round(s.width * ph_h / s.height), ph_h), Image.LANCZOS)
        x = int(W * 0.60)
        y = int(H * 0.08 + (1 - a) * H * 0.4)
        crop = ph.crop((0, 0, ph.width, min(ph.height, H - y + 40)))
        paste_shadowed(im, crop, (x, y), 36)
        fs = H * 0.085
        tx = int(W * 0.07)
        ty = H * 0.30
        d.rounded_rectangle(
            [tx, ty - H * 0.12, tx + H * 0.19, ty - H * 0.06],
            radius=H * 0.03,
            fill=PINK,
        )
        d.text(
            (tx + H * 0.03, ty - H * 0.115), "라익찍스", font=F(H * 0.035), fill=WHITE
        )
        for t in title:
            d.text((tx, ty), t, font=F(fs), fill=INK)
            ty += fs * 1.25
        ty += H * 0.03
        for t in sub:
            d.text((tx, ty), t, font=F(H * 0.042, False), fill=GREEN)
            ty += H * 0.06
    else:
        tall = H / W > 1.4
        fs = W * (0.082 if tall else 0.072)
        ty = H * (0.07 if tall else 0.06)
        for t in title:
            ctext(d, W, ty, t, F(fs), INK)
            ty += fs * 1.22
        ty += W * 0.015
        for t in sub:
            ctext(d, W, ty, t, F(W * 0.040, False), GREEN)
            ty += W * 0.055
        top = int(ty + W * 0.05 + (1 - a) * H * 0.35)
        pw = int(W * (0.70 if tall else 0.62))
        ph = s.resize((pw, round(s.height * pw / s.width)), Image.LANCZOS)
        crop = ph.crop((0, 0, pw, min(ph.height, H - top + 60)))
        paste_shadowed(im, crop, ((W - pw) // 2, top), 40)
    return im


SC = [
    (
        2.4,
        lambda W, H, p: scene_brand(
            W, H, p, ["폰 맡겼는데", "사진이 별로였죠?"], ["이제 누가 찍어도 인생샷"]
        ),
    ),
    (
        2.6,
        lambda W, H, p: scene_phone(
            W,
            H,
            p,
            "04_lock",
            ['"앞으로 한 걸음"', "실시간으로 알려줘요"],
            ["카메라가 사람을 보고 코치해요"],
            0.08,
        ),
    ),
    (
        2.6,
        lambda W, H, p: scene_phone(
            W,
            H,
            p,
            "01_perfect_match",
            ["구도가 맞으면 초록불", "지금 찍으세요!"],
            ["가이드는 사라지고 표정에만 집중"],
            0.0,
        ),
    ),
    (
        2.2,
        lambda W, H, p: scene_phone(
            W,
            H,
            p,
            "02_presets",
            ["찍고 싶은 구도", "골라만 주세요"],
            ["중앙·삼분할·대칭·2인 23가지"],
            0.0,
        ),
    ),
    (
        2.2,
        lambda W, H, p: scene_brand(
            W, H, p, ["라익찍스"], ["완벽 구도 카메라 · 무료"], badge="지금 설치하기"
        ),
    ),
]
SC_B = [
    (
        2.6,
        lambda W, H, p: scene_phone(
            W,
            H,
            p,
            "03_angle_guide",
            ["옆에서 코치하듯", "하나하나 알려줘요"],
            ["거리·위치·폰 각도 실시간 안내"],
            0.0,
        ),
    ),
    (
        2.6,
        lambda W, H, p: scene_phone(
            W,
            H,
            p,
            "04_lock",
            ["폰을 건네도 안심", "가이드 잠금"],
            ["셔터와 배율만 남아요"],
            0.08,
        ),
    ),
    (
        2.6,
        lambda W, H, p: scene_brand(
            W, H, p, ["회원가입 없이", "바로 찍어요"], ["사진은 내 폰에만 저장돼요"]
        ),
    ),
    (
        2.2,
        lambda W, H, p: scene_brand(
            W, H, p, ["라익찍스"], ["완벽 구도 카메라 · 무료"], badge="지금 설치하기"
        ),
    ),
]


def frame(W, H, t):
    acc = 0
    for i, (dur, fn) in enumerate(SC):
        if t < acc + dur or i == len(SC) - 1:
            cur = fn(W, H, (t - acc) / dur)
            fade = 0.3
            if i > 0 and t - acc < fade:
                _, pf = SC[i - 1]
                cur = Image.blend(pf(W, H, 1.0), cur, (t - acc) / fade)
            return cur
        acc += dur


def video(W, H, name, fps=30):
    total = sum(s[0] for s in SC)
    exe = imageio_ffmpeg.get_ffmpeg_exe()
    cmd = [
        exe,
        "-y",
        "-loglevel",
        "error",
        "-f",
        "rawvideo",
        "-pix_fmt",
        "rgb24",
        "-s",
        f"{W}x{H}",
        "-r",
        str(fps),
        "-i",
        "-",
        "-f",
        "lavfi",
        "-i",
        "anullsrc=r=44100:cl=stereo",
        "-shortest",
        "-c:v",
        "libx264",
        "-pix_fmt",
        "yuv420p",
        "-crf",
        "18",
        "-c:a",
        "aac",
        "-b:a",
        "64k",
        "-movflags",
        "+faststart",
        f"{OUT}/{name}",
    ]
    pr = subprocess.Popen(cmd, stdin=subprocess.PIPE)
    for i in range(int(total * fps)):
        pr.stdin.write(frame(W, H, i / fps).tobytes())
    pr.stdin.close()
    pr.wait()
    print(name, pr.returncode)


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    mode = sys.argv[1] if len(sys.argv) > 1 else "video"
    if mode == "stills":
        for W, H in [(1080, 1920), (1080, 1080), (1920, 1080)]:
            row = [SC[i][1](W, H, 1.0) for i in range(len(SC))]
            sc = 360 / H
            o = Image.new(
                "RGB",
                (int(sum(r.width * sc for r in row)) + 10 * len(row), 360),
                "white",
            )
            x = 0
            for r in row:
                o.paste(r.resize((int(r.width * sc), 360)), (x, 0))
                x += int(r.width * sc) + 10
            o.save(f"{OUT}/preview_{W}x{H}.png")
        # 광고 이미지 6장 (가로 1.91:1, 정사각 1:1, 세로 4:5)
        for (W, H), i, n in [
            ((1200, 628), 1, "coach"),
            ((1200, 628), 2, "match"),
            ((1200, 1200), 2, "match"),
            ((1200, 1200), 0, "hook"),
            ((1200, 1500), 1, "coach"),
            ((1200, 1500), 4, "brand"),
        ]:
            SC[i][1](W, H, 1.0).save(f"{OUT}/lz_{n}_{W}x{H}.png", optimize=True)
    elif mode == "video_b":
        SC[:] = SC_B
        video(1920, 1080, "lz_horizontal_b.mp4")
    else:
        for W, H, n in [
            (1080, 1920, "lz_vertical.mp4"),
            (1080, 1080, "lz_square.mp4"),
            (1920, 1080, "lz_horizontal.mp4"),
        ]:
            video(W, H, n)
