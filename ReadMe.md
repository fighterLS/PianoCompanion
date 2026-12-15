# 琴伴 PianoCompanion

琴伴是一款为 iPhone 和 iPad 设计的横屏钢琴陪练 App。选曲后可以全屏看谱、分手练习、听示范，也可以通过麦克风或 MIDI 键盘跟谱弹奏。

## 功能

- **曲库**　内置 54 首中国音乐学院《钢琴（一级～六级）》精品教材考级曲目，按级别、规定 A 组、规定 B 组和自选曲目浏览。另有 4 首入门练习曲。
- **看谱与示范**　谱面高亮当前小节，用竖线标记当前音符。点击底部进度条可跳到指定小节。示范可调速，并可显示键盘和曲谱中已有的指法。
- **跟谱练习**　打开曲目默认使用双手模式，曲谱加载后自动开启麦克风识别。可切换左手、右手或双手，也可在练习设置中选择 MIDI 键盘。
- **本地识别**　麦克风音频在设备上处理。识别到当前位置所需的音符后，谱面自动前进。

## 运行项目

需要 macOS 和 Xcode。项目的最低系统版本为 iOS / iPadOS 17.0，已使用 Xcode 26.3 构建。

1. 用 Xcode 打开 `PianoCompanion.xcodeproj`。
2. 选择 `PianoCompanion` Scheme，再选择 iPhone 或 iPad 模拟器，按 `⌘R` 运行。
3. 在真机运行时，在目标的 **Signing & Capabilities** 中选择自己的开发团队。首次使用麦克风识别时，在系统提示中授权。

## 导入 MusicXML

点击曲库右上角的导入按钮，从「文件」选择未压缩的 `.musicxml` 或 `.xml`。文件需为 UTF-8 编码、大小不超过 5 MB，并且只包含一个钢琴乐器（MusicXML 的 `part`），最多使用两行谱表。导入后可在「我的导入」中打开。

长按考级曲目，可为该曲目导入自己的谱面。已经匹配到曲目的本地谱面会优先使用。

## 在 App 中拍照识谱

在 Mac 上安装 [Audiveris](https://github.com/Audiveris/audiveris/releases)，然后从项目根目录启动识谱服务。

```bash
# 本机模拟器
python3 Scripts/score-recognition-server.py

# 同一 Wi-Fi 下的 iPhone 或 iPad
python3 Scripts/score-recognition-server.py --lan
```

1. 在琴伴曲库右上角选择「从图片录入」，从相册选图或用真机扫描谱页。同一首曲子最多 6 页，可调整页序。
2. 输入终端显示的服务地址和连接码，点「发送识谱」。图片会发送给运行服务的 Mac，服务在转换请求结束后清理临时文件。
3. 在预览页确认曲谱、曲名和目录，再点「保存」。曲名优先使用谱中的标题，也可改为自定义名称。默认目录为「图片转谱」。保存后可在「我的导入」里找到曲谱，长按可再次编辑曲名和目录。

手机端的图片转谱当前依赖运行 Audiveris 的 Mac。真机需要允许相机和局域网访问。局域网模式应在可信网络上运行。

## 在终端转换曲谱

在 Mac 上安装 Audiveris 后，从项目根目录运行转换脚本。支持 PNG、JPEG、HEIC 和 TIFF。多页图片要按同一首曲子的阅读顺序传入。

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

## 项目结构

| 路径 | 内容 |
| --- | --- |
| `PianoCompanion/` | SwiftUI 界面、曲库、练习状态、音频与 MIDI 输入 |
| `PianoCompanion/ExamScores/` | 考级曲库的 MusicXML 资源 |
| `PianoCompanion/ScoreWeb/` | 在 WKWebView 内使用 Verovio 排版和标记谱面 |
| `Scripts/` | macOS 图片转谱脚本和局域网识谱服务 |
| `Tests/` | 音高检测的合成音频测试 |

## 音高检测测试

在项目根目录运行以下命令，检查单音、和弦、重复音和静音识别。

```bash
swiftc -O PianoCompanion/PitchDetector.swift Tests/PitchDetectorChecks.swift -o /tmp/pitch-check
/tmp/pitch-check
```

## 曲谱来源

考级曲库按中国青年出版社 2019 年《钢琴（一级～六级）》精品教材编排，ISBN `9787515356921`。内置谱面包含公开版本和从图片转录的版本。各曲谱的出处与许可详见 [曲谱来源](PianoCompanion/ExamScores/SOURCES.txt)。Verovio 的许可文本见 [COPYING](PianoCompanion/ScoreWeb/COPYING) 和 [COPYING.LESSER](PianoCompanion/ScoreWeb/COPYING.LESSER)。
