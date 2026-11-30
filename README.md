<h1 align="center"><img src="site/assets/icon.png" width="96" height="96" alt="Maclip"></h1>

<p align="center">用拼音找回复制过的东西。</p>
<p align="center">中文 · <a href="README.en.md">English</a>　<a href="https://zhiyozhao.github.io/Maclip/">官网</a></p>

<p align="center"><img src="site/assets/demo-zh.png" width="800" alt="演示：输入 shdz，找到收货地址，列表和预览一起标出命中"></p>

Maclip 是 macOS 菜单栏里的剪贴板历史。按 `⌃Space` 打开，输入几个字或拼音，
用 `↑` `↓` 选中，再按回车贴回刚才的应用。文字、链接、图片和文件都能留下来。

## 安装

需要 macOS 14 或更新版本，支持 Apple 芯片和 Intel。

```sh
brew install --cask zhiyozhao/tap/maclip
```

也可以从 [Releases](https://github.com/zhiyozhao/Maclip/releases/latest) 下载 DMG，
把 Maclip 拖进“应用程序”。这是 DEV X 签名、未经 Apple 公证的版本；如果首次打开被拦住，
请在尝试打开后前往“系统设置 → 隐私与安全性”，选择“仍要打开”。

“选中后直接粘贴”需要辅助功能权限。不授权也能用，选中后自己按 `⌘V`。
默认快捷键是 `⌃Space`；如果与输入法快捷键冲突，可以在 Maclip 设置里换一个。

## 想起几个字，就能找

| 想找的内容 | 可以输入 |
| --- | --- |
| 收货地址 | `shdz`、`shouhdz`、`shouhuodizhi` |
| 备忘录 | `bwl`、`beiwl`、`备wl` |
| 59 系列 | `59xl`、`59xilie` |
| 绿色 | `lvse` |
| 嗯 | `en` |

多音字的不同读音都能搜。可以用全拼、首字母和 `zh` / `ch` / `sh` 声母混着输入；
最后一个音节没打完也能出结果，例如 `beiwa` 能找到“备忘录”。
拼写按常见输入法习惯处理：`v` 表示 ü，`xvan` 也能找到“宣”。

输入多个词表示都要匹配，例如 `报价 2026`。命中的文字会在列表和预览里标成橙色。
文件按文件名搜索；一条里有多个文件时，每个文件名都能搜，不搜文件夹路径。
图片不做文字识别。

## 缩小范围

| 写法 | 含义 |
| --- | --- |
| `#text`、`#image`、`#file`、`#url` | 文本、图片、文件、链接；也接受 `#图片` 等中文名 |
| `@3h` | 最近 3 小时；单位有分钟 `m`、小时 `h`、天 `d`、周 `w` |
| `>notes`、`>备忘录` | 从这个应用复制的记录 |
| `'bwl` | 连续匹配“备忘录”，中间不跳字 |
| `!临时` | 排除连续匹配“临时”的记录 |

例如 `#file @1w 报价`：找最近一周复制的、文件名里能匹配“报价”的文件。
图片文件同时属于 `#image` 和 `#file`；带格式的文字属于 `#text`。
同类过滤条件取“或”，不同类取“且”。

输入 `#`、`@` 或 `>` 会出现候选，按 Tab 或回车补全。
只有完整的过滤词才会变蓝并生效：`#im`、`@3`、`>bei` 都还是普通搜索文字。
应用名可以用中英文，拼音用于查找候选，补全后再过滤。
`#pdf`、`#color`、`#rich` 是普通文字。
更多例子见 [搜索规则](docs/search.md)。

## 历史留在哪里

历史存在这台 Mac 的 `~/Library/Application Support/MacClip/`，不上传。
可以在设置里调整保留数量和存储大小，或清空历史。
Maclip 跳过带有密码、临时或隐藏标记的剪贴板内容；没有这些标记的敏感文字仍可能被记录。

卸载前先在设置里关掉“开机启动”。普通卸载保留历史；下面这条会连历史一起删除：

```sh
brew uninstall --zap --cask maclip
```

[开发](docs/DEVELOPMENT.md) · [更新记录](CHANGELOG.md) · [第三方许可](docs/THIRD_PARTY.md)

MIT © zhiyozhao。演示图由代码绘制，文字均为虚构示例。
