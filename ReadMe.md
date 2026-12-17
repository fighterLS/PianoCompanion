# 琴伴 PianoCompanion

琴伴是一款为 iPhone 和 iPad 设计的横屏钢琴陪练 App。选曲后可以全屏看谱、分手练习、听示范，也可以通过麦克风或 MIDI 键盘跟谱弹奏。

## 功能

- **曲库**　内置 90 首中国音乐学院《钢琴》精品教材考级曲目（一级～十级），按级别、规定 A 组、规定 B 组和自选曲目浏览。另有 4 首入门练习曲。
- **看谱与示范**　谱面高亮当前小节，用竖线标记当前音符。点击底部进度条可跳到指定小节。示范可调速，并可显示键盘和曲谱中已有的指法。
- **跟谱练习**　打开曲目默认使用双手模式，曲谱加载后自动开启麦克风识别。可切换左手、右手或双手，也可在练习设置中选择 MIDI 键盘。
- **本地识别**　麦克风音频在设备上处理。识别到当前位置所需的音符后，谱面自动前进。
- **跟谱方式**　在练习控制的「…」菜单中切换。麦克风默认使用「智能跟谱」：连续十六分音符里漏掉一个位置，或和弦只认出部分音时，只要后面的音重新按顺序对上，曲谱就会跳过这一处并跟上。同音反复也可以按稳定的击键间隔补上漏掉的一下。「严格逐音」会等到当前位置弹对才前进。MIDI 始终逐音匹配。

## 运行项目

需要 macOS 和 Xcode。项目的最低系统版本为 iOS / iPadOS 17.0，已使用 Xcode 26.3 构建。

1. 用 Xcode 打开 `PianoCompanion.xcodeproj`。
2. 选择 `PianoCompanion` Scheme，再选择 iPhone 或 iPad 模拟器，按 `⌘R` 运行。
3. 在真机运行时，在目标的 **Signing & Capabilities** 中选择自己的开发团队。首次使用麦克风识别时，在系统提示中授权。

## 导入 MusicXML

点击曲库右上角的导入按钮，从「文件」选择未压缩的 `.musicxml` 或 `.xml`。文件需为 UTF-8 编码、大小不超过 5 MB，并且只包含一个钢琴乐器（MusicXML 的 `part`），最多使用两行谱表。导入后可在「我的导入」中打开。

长按考级曲目，可为该曲目导入自己的谱面。已经匹配到曲目的本地谱面会优先使用。

## 在 App 中拍照识谱

在开发用的 Mac 上安装 Xcode 和 `rustup`，再从项目根目录准备离线引擎和模型。

```bash
bash Scripts/prepare-offline-recognition.sh
```

脚本会编译 iOS 真机和 Apple 芯片模拟器的静态库，下载并校验约 158 MB 的模型。首次准备需要联网。重新构建 App 后，模型会随安装包一起提供。

1. 在琴伴曲库右上角选择「从图片录入」，从相册选图或用真机扫描谱页。同一首曲子最多 6 页，可调整页序。
2. 点击「识谱」，设备会在本地生成 MusicXML。
3. 在预览页确认谱面、曲名和目录，再点「保存」。默认目录为「图片转谱」。保存后可在「我的导入」里打开，长按曲目可编辑曲名和目录。

离线引擎使用 Partsong 的原生 Rust 识谱器与 homr 模型。[上游源码、许可证及构建说明](PianoCompanion/OfflineModels/NOTICE.txt)

## 在终端转换曲谱

在 Mac 上安装 [Audiveris](https://github.com/Audiveris/audiveris/releases) 后，从项目根目录运行转换脚本。支持 PNG、JPEG、HEIC 和 TIFF。多页图片要按同一首曲子的阅读顺序传入。

```bash
# 单页，可指定小节数校验
swift Scripts/image-to-musicxml.swift "新疆舞曲.png" \
  -o "新疆舞曲.musicxml" --expected-measures 16

# 多页，需指定输出文件
swift Scripts/image-to-musicxml.swift "第1页.png" "第2页.png" \
  -o "京剧小段.musicxml"
```

单页省略 `-o` 时，脚本会在原图旁生成同名 `.musicxml`。Audiveris 安装在自定义位置时，可用 `--audiveris` 指定可执行文件。运行 `swift Scripts/image-to-musicxml.swift --help` 可查看完整参数。

图片识别的结果需要对照原谱检查音高、节奏和指法，尤其是和弦、跨谱表换手和拍号。


## 从琴谱页下载图片

考级曲目的线上谱面在琴谱123。传入曲目页地址或页码，脚本只保存正文里的谱面图，并按页面顺序命名：

```bash
python3 Scripts/fetch-score-pages.py \
  -o "谱面/598170" \
  https://www.qinpu123.com/qiyue/gangqin/598170.html
```

也可以只写页码 `598170`。一次传入多首时，`-o` 是总目录，每首放在以页码命名的子目录里。已经下好的完整图片会跳过，`--force` 再下一次。

下载后按脚本列出的顺序，把 `page-01.png` 等传给下面的离线转谱命令。

## 用离线模型转换曲谱

不安装 Audiveris 时，可以用 App 自带的离线识谱模型。脚本会在缺少 Mac 版识别库时自动编译。模型本身仍用准备脚本下载：

```bash
bash Scripts/prepare-offline-recognition.sh
```

按阅读顺序传入同一首曲子的图片。需要本机的 Python 3 和 Pillow。

```bash
python3 Scripts/offline-to-musicxml.py \
  --title "吉格" \
  --source "https://www.qinpu123.com/qiyue/gangqin/598170.html" \
  --bundle-id ccm-7-a2 \
  -o "考级曲谱 MusicXML/7级/规定 A2 吉格.musicxml" \
  "第1页.png" "第2页.png"
```

`--bundle-id` 会把同一份 MusicXML 写入 `PianoCompanion/ExamScores/Transcribed/`，重新构建后曲库可以直接打开。超过 6 页会自动分段识别再接起来。模型若把一个钢琴系统拆成额外声部，会并回双行谱表。

结果仍需对照原谱复核音高、时值、指法和换手。

## 项目结构

| 路径 | 内容 |
| --- | --- |
| `PianoCompanion/` | SwiftUI 界面、曲库、练习状态、音频与 MIDI 输入 |
| `PianoCompanion/ExamScores/` | 考级曲库的 MusicXML 资源 |
| `PianoCompanion/ScoreWeb/` | 在 WKWebView 内使用 Verovio 排版和标记谱面 |
| `OfflineRecognition/` | 构建离线识谱静态库及其 iOS 桥接接口 |
| `Scripts/` | 离线引擎构建和 macOS 图片转谱脚本 |
| `Tests/` | 音高检测的合成音频测试 |

## 音高检测测试

在项目根目录运行以下命令，检查单音、和弦、重复音、静音识别和跟谱恢复。合成音测试覆盖 44.1 / 48 kHz、120～180 BPM 的十六分音符，以及强弱交替、不同余音长度和大缓冲区的严格跟谱。

```bash
swiftc -O PianoCompanion/PitchDetector.swift Tests/PitchDetectorChecks.swift -o /tmp/pitch-check
/tmp/pitch-check
swiftc -O PianoCompanion/{PitchDetector,ScoreFollower}.swift Tests/ScoreFollowerChecks.swift -o /tmp/follow-check
/tmp/follow-check
```

## 曲谱来源

考级曲库按中国青年出版社 2019 年精品教材编排：一级～六级为《钢琴（一级～六级）》，ISBN `9787515356921`；七级～十级为《钢琴（七级～十级）》，ISBN `9787515357195`。一级至十级都有内置谱面。七级至十级由 App 自带的离线识谱模型根据在线图片谱转换，仍需对照原谱复核音高、时值和指法。各曲谱的出处与许可详见 [曲谱来源](PianoCompanion/ExamScores/SOURCES.txt)。Verovio 的许可文本见 [COPYING](PianoCompanion/ScoreWeb/COPYING) 和 [COPYING.LESSER](PianoCompanion/ScoreWeb/COPYING.LESSER)。
