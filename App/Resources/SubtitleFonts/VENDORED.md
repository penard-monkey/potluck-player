# Noto Sans SC, for subtitles

`NotoSansSC-Regular.otf` is the Simplified Chinese subset of Noto Sans CJK,
from Google's noto-cjk repository (`Sans/SubsetOTF/SC/`), under the SIL Open
Font License 1.1 (`LICENSE`, from `Sans/LICENSE`).

Revision: `f8d157532fbfaeda587e826d4cd5b21a49186f7c`
Copied: 2026-12-20
SHA-256: `faa6c9df652116dde789d351359f3d7e5d2285a2b2a1f04a2d7244df706d5ea9`

## Why the app carries it

mpv (libass) and VLC draw text subtitles with FreeType, from font files. On
the iPad, iPhone and Apple TV the one system font with Chinese in full,
PingFang, cannot be opened that way, and Chinese subtitles came out as
boxes. This font has every character of GB 2312 and Big5 (Traditional in
the Simplified forms). `SubtitleFonts` in PlayerKit hands it to the engines:
mpv uses it for a Chinese track only, VLC for every text subtitle, with the
system's fonts for anything it lacks.

## Copying it again

```sh
rev=<noto-cjk revision>
curl -L -o App/Resources/SubtitleFonts/NotoSansSC-Regular.otf \
  "https://github.com/notofonts/noto-cjk/raw/$rev/Sans/SubsetOTF/SC/NotoSansSC-Regular.otf"
curl -L -o App/Resources/SubtitleFonts/LICENSE \
  "https://github.com/notofonts/noto-cjk/raw/$rev/Sans/LICENSE"
```

Then put the revision, date and hash above and run `scripts/update-licences`.
