<h1 align="center"><img src="site/assets/icon.png" width="96" height="96" alt="Maclip"></h1>

<p align="center">Find what you copied, with a few letters of pinyin.</p>
<p align="center"><a href="README.md">中文</a> · English　<a href="https://zhiyozhao.github.io/Maclip/">Website</a></p>

<p align="center"><img src="site/assets/demo-en.png" width="800" alt="Illustration: shdz finds 收货地址, with matching text highlighted in the list and preview"></p>

Maclip is a clipboard history app for the macOS menu bar. Press `⌃Space`, type
some text or pinyin, select with `↑` / `↓`, and press Return to paste into the
previous app. It keeps text, links, images and files.

## Install

Requires macOS 14 or later, on Apple silicon or Intel.

```sh
brew install --cask zhiyozhao/tap/maclip
```

Or download the DMG from [Releases](https://github.com/zhiyozhao/Maclip/releases/latest)
and drag Maclip into Applications. The app is DEV X signed and is not notarized
by Apple. If macOS blocks the first launch, attempt to open it, then choose
Open Anyway in System Settings → Privacy & Security.

Automatic paste-back needs Accessibility access. Without it, select an item and
press `⌘V` yourself. Change the default `⌃Space` shortcut in Settings if it
conflicts with your input-source shortcut.

## Search with what you remember

| Content | Queries |
| --- | --- |
| 收货地址 | `shdz`, `shouhdz`, `shouhuodizhi` |
| 备忘录 | `bwl`, `beiwl`, `备wl` |
| 59 系列 | `59xl`, `59xilie` |
| 绿色 | `lvse` |
| 嗯 | `en` |

Alternate pronunciations all work. Mix full syllables, initials, the `zh` / `ch`
/ `sh` initials and Chinese characters in one query. The last syllable can be
unfinished: `beiwa` finds 备忘录. Common input-method spellings work too:
`v` stands for ü, and `xvan` can find 宣.

Separate words with spaces to require all of them: `invoice 2026`. Matches are
orange in both the list and preview. Files are searched by filename, including
every filename in a multi-file record; parent folder paths are excluded.
Images are not searched with OCR.

## Narrow the search

| Query | Meaning |
| --- | --- |
| `#text`, `#image`, `#file`, `#url` | Text, images, files or links; Chinese names such as `#图片` also work |
| `@3h` | Last 3 hours; also minutes `m`, days `d` and weeks `w` |
| `>notes`, `>备忘录` | Records copied from that app |
| `'bwl` | Match consecutive units in 备忘录, without skipping characters |
| `!draft` | Exclude records with a consecutive match for draft |

For example, `#file @1w invoice` finds matching filenames copied in the last
week. Image files belong to both `#image` and `#file`; formatted text belongs
to `#text`. Filters of the same kind are ORed, different kinds are ANDed.

Type `#`, `@` or `>` for suggestions; Tab or Return accepts one. Only complete
filters turn blue and take effect. `#im`, `@3` and `>bei` remain plain search
text. App filters accept full Chinese or English names; pinyin narrows app
suggestions until you complete one. `#pdf`, `#color` and `#rich` are plain text.
See the [search reference](docs/search.md) for details.

## Your history

History stays on this Mac in `~/Library/Application Support/MacClip/`; it is not
uploaded. Set retention and storage limits or clear history in Settings.
Maclip skips clipboard data marked as concealed, transient or a password.
Sensitive text without those markers can still be recorded.

Before uninstalling, turn off Launch at login in Settings. A normal uninstall
keeps history; this command also deletes it:

```sh
brew uninstall --zap --cask maclip
```

[Development](docs/DEVELOPMENT.md) · [Changelog](CHANGELOG.md) · [Third-party licenses](docs/THIRD_PARTY.md)

MIT © zhiyozhao. Demo images are drawn with code using invented content.
