import AVFoundation
import SwiftUI

struct PracticeView: View {
    let piece: Piece
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var practice = Practice()
    @State private var xml: String?
    @State private var scoreReady = false
    @State private var scoreFailed = false
    @State private var webID = UUID()
    @State private var showMeasures = false
    @State private var showControls = false
    @State private var showKeyboard = false
    @State private var didStartDefaultListening = false
    private let footerHeight: CGFloat = 54
    private let playbackColor = Color(red: 0.15, green: 0.29, blue: 0.59)

    var body: some View {
        ZStack(alignment: .bottom) {
            scoreSurface
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(edges: .bottom)
            if showControls || showKeyboard {
                VStack(spacing: 0) {
                    if showControls { transport }
                    if showKeyboard { keyboardSection }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, footerHeight)
                .background(alignment: .bottom) { Studio.white.shadow(color: Studio.ink.opacity(0.10), radius: 9, y: -2) }
                .overlay(alignment: .top) { Divider().overlay(Studio.line) }
            }
            practiceFooter
            if let praise = practice.praise {
                EncouragementOverlay(praise: praise, again: practice.practiceAgain, close: { practice.dismissPraise() })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(praise.token)
                    .transition(.scale(scale: 0.82).combined(with: .opacity))
                    .task(id: praise.token) {
                        guard praise.score == nil else { return }
                        try? await Task.sleep(for: .milliseconds(1200))
                        practice.dismissPraise(matching: praise.token)
                    }
            }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.72), value: practice.praise?.token)
        .foregroundStyle(Studio.ink)
        .background(Studio.white.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task(id: webID) { await loadXML() }
        .onDisappear { practice.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { practice.stop() }
            if phase == .active { startDefaultListening() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notification in
            if (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue {
                practice.stop()
            }
        }
        .sheet(isPresented: $showMeasures) { measureSheet }
        .alert("音频", isPresented: Binding(get: { practice.error != nil }, set: { if !$0 { practice.error = nil } })) {
            Button("好") { practice.error = nil }
        } message: {
            Text(practice.error ?? "")
        }
    }

    private var scoreSurface: some View {
        ZStack {
            if let xml, !scoreFailed {
                ScoreView(xml: xml, title: piece.title,
                          bottomClearance: Int(footerHeight) + 12 + (showControls ? 52 : 0) + (showKeyboard ? 111 : 0),
                          highlights: practice.highlights, hand: practice.mode, fingers: practice.showFingers,
                          playing: practice.isPlaying,
                          onLoad: { score in
                              practice.configure(score)
                              scoreReady = true
                              startDefaultListening()
                          }, onError: { practice.stop(); scoreReady = false; scoreFailed = true },
                          onNote: practice.seekNote, onMeasure: practice.seekMeasure,
                          onBackgroundTap: { showControls.toggle(); if !showControls { showKeyboard = false } })
                    .id(webID)
                if !scoreReady {
                    ProgressView("正在排版曲谱").allowsHitTesting(false)
                }
            } else if scoreFailed {
                ContentUnavailableView {
                    Label("无法读取这份曲谱", systemImage: "music.note.list")
                } actions: {
                    Button("重试") {
                        xml = nil
                        scoreFailed = false
                        webID = UUID()
                    }.buttonStyle(.bordered)
                }
            } else {
                ProgressView()
            }
        }
    }

    private var practiceFooter: some View {
        HStack(spacing: 12) {
            control("chevron.left", label: "返回曲谱库") { dismiss() }
                .accessibilityIdentifier("backToLibrary")
            if !lessonVideos.isEmpty {
                LessonVideoLink(videos: lessonVideos)
                    .accessibilityIdentifier("practiceLesson")
            }
            if canPractice {
                measureProgress
                feedback
            } else {
                Spacer()
            }
            control(showControls ? "chevron.down" : "slider.horizontal.3",
                    label: showControls ? "收起练习控制" : "练习控制") {
                showControls.toggle()
                if !showControls { showKeyboard = false }
            }
            .background(showControls ? Studio.mint : .clear, in: RoundedRectangle(cornerRadius: 7))
            .accessibilityIdentifier("practiceControls")
        }
        .padding(.horizontal, 8)
        .frame(height: footerHeight)
        .background(Studio.white.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Divider().overlay(Studio.line) }
    }

    private var measureProgress: some View {
        let total = practice.measures.count
        let percent = min(100, Int(practice.progress * 100))
        let tint = practice.isPlaying ? playbackColor : Studio.accent
        return Button {
            showMeasures = true
        } label: {
            VStack(spacing: 5) {
                HStack(spacing: 5) {
                    Label("第 \(practice.measure) / \(total) 小节", systemImage: "chevron.up.chevron.down")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 4)
                    Text("\(percent)%")
                        .font(.footnote.weight(.semibold))
                }
                .monospacedDigit()
                .lineLimit(1)
                ProgressView(value: practice.progress)
                    .tint(tint)
                    .scaleEffect(x: 1, y: 1.8)
                    .padding(.vertical, 2)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("第 \(practice.measure) / \(total) 小节，跳转")
        .accessibilityValue("\(percent)%")
        .accessibilityIdentifier("measurePicker")
    }

    private var keyboardSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("键盘", systemImage: "pianokeys")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Toggle("指法", isOn: $practice.showFingers)
                    .font(.footnote.weight(.medium))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityIdentifier("fingeringToggle")
            }
            PianoKeyboard(notes: practice.current?.notes ?? [], showFingers: practice.showFingers, play: practice.tapKey)
                .frame(height: 61)
            HStack(spacing: 10) {
                if practice.mode != .right { legend("左手", color: Studio.amber) }
                if practice.mode != .left { legend("右手", color: Studio.mint) }
                Spacer(minLength: 0)
                let notes = practice.current?.notes ?? []
                Text(notes.sorted { $0.pitch < $1.pitch }.map { pitchName($0.pitch) }.joined(separator: "  ·  "))
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(Studio.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.70)
                    .accessibilityIdentifier("targetNotes")
            }
        }
        .padding(.bottom, 5)
    }

    private var transport: some View {
        HStack(spacing: 5) {
            SegmentBar(options: HandMode.allCases, selected: practice.mode, title: \.rawValue, height: 32, select: practice.setMode)
                .frame(width: 148)
                .accessibilityLabel("练习手别")
            Spacer(minLength: 0)
            control("arrow.counterclockwise", label: "回到开头", action: practice.reset)
                .disabled(!canPractice)
            control("chevron.left", label: "上一个音符") { practice.move(-1) }
                .disabled(!canPractice || practice.position == 0)
            control("chevron.right", label: "下一个音符") { practice.move(1) }
                .disabled(!canPractice || practice.position + 1 >= practice.moments.count)
            Spacer(minLength: 0)
            control("pianokeys", label: showKeyboard ? "隐藏键盘" : "显示键盘") { showKeyboard.toggle() }
                .background(showKeyboard ? Studio.mint : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                .accessibilityIdentifier("keyboardControl")
            Menu {
                Section("示范速度") {
                    ForEach([0.5, 0.75, 1.0, 1.25], id: \.self) { speed in
                        Button { practice.setSpeed(speed) } label: {
                            if practice.speed == speed { Label(speedLabel(speed), systemImage: "checkmark") }
                            else { Text(speedLabel(speed)) }
                        }
                    }
                }
                Section("听音输入") {
                    ForEach(Practice.Input.allCases, id: \.self) { input in
                        Button { practice.setInput(input) } label: {
                            if input == practice.input { Label(input.rawValue, systemImage: "checkmark") }
                            else { Text(input.rawValue) }
                        }
                    }
                }
                if practice.input == .microphone {
                    Section("麦克风跟谱") {
                        Picker("跟谱方式", selection: $practice.adaptiveFollowing) {
                            Text("智能跟谱").tag(true)
                            Text("严格逐音").tag(false)
                        }
                        .pickerStyle(.inline)
                    }
                }
                Toggle("显示指法", isOn: $practice.showFingers)
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("速度、指法、跟谱与输入设备")
            .accessibilityIdentifier("practiceSettings")
            control(practice.isPlaying ? "pause.fill" : "play.fill", label: practice.isPlaying ? "暂停示范" : "播放示范") {
                if !practice.isPlaying { showKeyboard = true }
                practice.togglePlayback()
            }
            .disabled(!canPractice)
            .accessibilityIdentifier("demoButton")
            control(practice.isListening || practice.startingInput ? "stop.fill" : "waveform",
                    label: practice.isListening || practice.startingInput ? "停止听音" : "开始听音", action: practice.toggleListening)
                .background(Studio.mint, in: RoundedRectangle(cornerRadius: 7))
                .disabled(!canPractice)
                .accessibilityIdentifier("listenButton")
        }
        .frame(minHeight: 52)
    }

    private var canPractice: Bool { scoreReady && !practice.moments.isEmpty }
    private var lessonVideos: [LessonVideo] {
        ExamCatalog.entries.first { $0.id == piece.id }?.lessonVideos ?? []
    }

    private var feedback: some View {
        let content: (String, String, Color)
        if practice.finished {
            content = ("checkmark.circle.fill", practice.feedback == nil ? "示范结束" : "练习完成", Studio.accent)
        } else if practice.startingInput {
            content = ("mic", practice.isListening ? "麦克风准备中" : "等待麦克风权限", Studio.muted)
        } else if practice.isPlaying {
            content = ("play.fill", "示范播放中", playbackColor)
        } else if practice.isListening {
            switch practice.feedback {
            case .wrong(let pitch): content = ("exclamationmark.circle", "听到 \(pitchName(pitch))，再试一次", .red.opacity(0.84))
            case .partial(let count, let total): content = ("circle.lefthalf.filled", "已识别 \(count) / \(total) 个音", Studio.accent)
            case .correct: content = ("checkmark.circle.fill", "正确，继续下一个音", Studio.accent)
            case .recovered: content = ("forward.end", "跳过一处，已跟上", Studio.amber)
            case nil:
                if practice.input == .midi && practice.midiSources == 0 {
                    content = ("pianokeys", "等待 MIDI 键盘连接", Studio.muted)
                } else if practice.input == .microphone {
                    content = ("mic.fill", "正在听琴声", Studio.accent)
                } else {
                    content = ("pianokeys", "正在接收 MIDI", Studio.accent)
                }
            }
        } else if practice.input == .microphone && practice.microphoneDenied {
            content = ("mic.slash", "麦克风未授权", Studio.muted)
        } else {
            content = ("pause.circle", "听音已停止", Studio.muted)
        }
        return Label(content.1, systemImage: content.0)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(content.2)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(width: 156, alignment: .trailing)
            .accessibilityIdentifier("feedback")
    }

    private var measureSheet: some View {
        NavigationStack {
            let playable = Set(practice.moments.map(\.measure))
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 54), spacing: 9)], spacing: 9) {
                    ForEach(practice.measures, id: \.self) { number in
                        Button {
                            practice.seekMeasure(number)
                            showMeasures = false
                        } label: {
                            Text("\(number)")
                                .font(.body.monospacedDigit().weight(.medium))
                                .foregroundStyle(number == practice.measure ? Studio.white : Studio.ink)
                                .frame(maxWidth: .infinity, minHeight: 47)
                                .background(number == practice.measure ? Studio.accent : Studio.white, in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                        .disabled(!playable.contains(number))
                        .opacity(playable.contains(number) ? 1 : 0.42)
                        .accessibilityLabel("第 \(number) 小节")
                    }
                }
                .padding(18)
            }
            .background(Studio.paper)
            .navigationTitle("跳到小节")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { showMeasures = false } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func control(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(IconControlStyle())
        .accessibilityLabel(label)
        .help(label)
    }

    private func legend(_ title: String, color: Color) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 9, height: 9)
            Text(title).font(.caption2).foregroundStyle(Studio.muted)
        }
    }

    private func speedLabel(_ speed: Double) -> String {
        "\(speed.formatted(.number.precision(.fractionLength(0...2))))×"
    }

    private func startDefaultListening() {
        guard !didStartDefaultListening, scenePhase == .active, canPractice else { return }
        didStartDefaultListening = true
        practice.startListening(automatically: true)
    }

    private func loadXML() async {
        do {
            let source = try await Task.detached(priority: .userInitiated) { [piece] in
                try piece.musicXML()
            }.value
            try Task.checkCancellation()
            xml = source
        } catch {
            if !Task.isCancelled { scoreFailed = true }
        }
    }
}

private struct EncouragementOverlay: View {
    let praise: Praise
    let again: () -> Void
    let close: () -> Void
    @State private var shown = false

    var body: some View {
        ZStack {
            if praise.score == nil {
                stage
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 36)
                    .allowsHitTesting(false)
            } else {
                Color.black.opacity(shown ? 0.28 : 0).ignoresSafeArea()
                finale
            }
        }
        .onAppear { withAnimation(.spring(response: 0.42, dampingFraction: 0.62)) { shown = true } }
    }

    private var stage: some View {
        VStack(spacing: 8) {
            ZStack {
                ForEach(0..<6, id: \.self) { index in
                    Circle()
                        .fill(index.isMultiple(of: 2) ? Studio.accent : Studio.amber)
                        .frame(width: 8, height: 8)
                        .offset(y: shown ? -42 : -6)
                        .rotationEffect(.degrees(Double(index) * 60))
                        .opacity(shown ? 0 : 1)
                }
                Image(systemName: "sparkles")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(Studio.accent)
                    .scaleEffect(shown ? 1 : 0.4)
                    .symbolEffect(.bounce, value: shown)
            }
            .frame(height: 64)
            Text(praise.title)
                .font(.title2.weight(.bold))
            Text(praise.detail)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Studio.muted)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 16)
        .background(Studio.white, in: RoundedRectangle(cornerRadius: 22))
        .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(Studio.mint, lineWidth: 2) }
        .shadow(color: Studio.ink.opacity(0.12), radius: 16, y: 6)
        .scaleEffect(shown ? 1 : 0.72)
        .opacity(shown ? 1 : 0)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(praise.title)，\(praise.detail)")
    }

    private var finale: some View {
        let score = praise.score ?? 0
        let stars = score >= 90 ? 3 : (score >= 75 ? 2 : (score >= 60 ? 1 : 0))
        return VStack(spacing: 12) {
            Image(systemName: "star.circle.fill")
                .font(.system(size: 46))
                .foregroundStyle(Studio.accent)
                .symbolEffect(.bounce, value: shown)
                .scaleEffect(shown ? 1 : 0.6)
            Text(praise.title)
                .font(.title3.weight(.semibold))
            HStack(alignment: .lastTextBaseline, spacing: 4) {
                Text("\(score)")
                    .font(.system(size: 64, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("分")
                    .font(.title2.weight(.bold))
            }
            .foregroundStyle(Studio.accent)
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { index in
                    Image(systemName: index < stars ? "star.fill" : "star")
                        .foregroundStyle(index < stars ? Studio.amber : Studio.line)
                        .scaleEffect(shown ? 1 : 0.4)
                        .animation(.spring(response: 0.4, dampingFraction: 0.6).delay(Double(index) * 0.08), value: shown)
                }
            }
            .font(.title3)
            .accessibilityLabel("\(stars) 颗星")
            Text(praise.detail)
                .font(.body.weight(.semibold))
                .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button("再练一次", action: again)
                    .buttonStyle(.borderedProminent)
                Button("关闭", action: close)
                    .buttonStyle(.bordered)
            }
            .padding(.top, 4)
        }
        .padding(28)
        .frame(maxWidth: 340)
        .background(Studio.white, in: RoundedRectangle(cornerRadius: 24))
        .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(Studio.line) }
        .shadow(color: Studio.ink.opacity(0.16), radius: 22, y: 10)
        .scaleEffect(shown ? 1 : 0.86)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("练习完成，\(score) 分，\(praise.detail)")
    }
}

private struct IconControlStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(enabled ? Studio.accent : Studio.muted.opacity(0.38))
            .background(configuration.isPressed ? Studio.mint : Color.clear, in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct PianoKeyboard: View {
    let notes: [ScoreNote]
    let showFingers: Bool
    let play: (Int) -> Void

    private static let whiteKeys = (21...108).filter { !isBlack($0) }

    var body: some View {
        GeometryReader { proxy in
            let keys = Self.whiteKeys
            let unit = proxy.size.width / CGFloat(keys.count)
            let active = Dictionary(grouping: notes, by: \.pitch)
            ZStack(alignment: .topLeading) {
                Studio.dark
                ForEach(Array(keys.enumerated()), id: \.element) { index, pitch in
                    key(pitch, active[pitch] ?? [], black: false)
                        .frame(width: max(1, unit - 1), height: proxy.size.height - 1)
                        .offset(x: CGFloat(index) * unit + 0.5)
                }
                ForEach(Array(keys.dropLast().enumerated()), id: \.element) { index, pitch in
                    if Self.isBlack(pitch + 1) {
                        key(pitch + 1, active[pitch + 1] ?? [], black: true)
                            .frame(width: unit * 0.67, height: proxy.size.height * 0.55)
                            .offset(x: (CGFloat(index) + 0.665) * unit)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Studio.dark).allowsHitTesting(false) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("钢琴键盘")
        }
    }

    private static func isBlack(_ pitch: Int) -> Bool { [1, 3, 6, 8, 10].contains(pitch % 12) }

    private func key(_ pitch: Int, _ notes: [ScoreNote], black: Bool) -> some View {
        let right = notes.contains { $0.hand == .right }
        let left = notes.contains { $0.hand == .left }
        let colors = left && right ? [Studio.amber, Studio.mint] : [left ? Studio.amber : Studio.mint]
        let fingers = notes.compactMap(\.finger).map(String.init).joined(separator: "/")
        return Button {
            play(pitch)
        } label: {
            ZStack(alignment: .bottom) {
                if notes.isEmpty {
                    RoundedRectangle(cornerRadius: 2).fill(black ? Studio.ink : Studio.white)
                } else {
                    RoundedRectangle(cornerRadius: 2).fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                }
                if showFingers, !fingers.isEmpty {
                    Text(fingers).font(.system(size: 12, weight: .bold, design: .monospaced))
                        .lineLimit(1).minimumScaleFactor(0.55).padding(.bottom, 8)
                } else if !black, pitch % 12 == 0 {
                    Text(pitchName(pitch)).font(.system(size: 8, weight: .medium, design: .monospaced))
                        .lineLimit(1).minimumScaleFactor(0.55).padding(.bottom, 6)
                        .foregroundStyle(Studio.muted)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(pitchName(pitch))
        .accessibilityValue(showFingers && !fingers.isEmpty ? "指法 \(fingers)" : "")
    }
}
