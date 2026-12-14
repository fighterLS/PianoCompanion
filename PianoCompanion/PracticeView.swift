import AVFoundation
import SwiftUI

struct PracticeView: View {
    let piece: Piece
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var practice = Practice()
    @State private var xml: String?
    @State private var scoreFailed = false
    @State private var webID = UUID()
    @State private var showMeasures = false
    @State private var showControls = false
    @State private var showKeyboard = false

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
                .padding(.bottom, 36)
                .background(alignment: .bottom) { Studio.white.shadow(color: Studio.ink.opacity(0.10), radius: 9, y: -2) }
                .overlay(alignment: .top) { Divider().overlay(Studio.line) }
            }
            controlsHandle
        }
        .foregroundStyle(Studio.ink)
        .background(Studio.white.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task { loadXML() }
        .onDisappear { practice.stop() }
        .onChange(of: scenePhase) { _, phase in if phase == .background { practice.stop() } }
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
                          bottomClearance: 45 + (showControls ? 56 : 0) + (showKeyboard ? 111 : 0),
                          highlights: practice.highlights, hand: practice.mode, fingers: practice.showFingers,
                          onLoad: practice.configure, onError: { practice.stop(); scoreFailed = true },
                          onNote: practice.seekNote, onMeasure: practice.seekMeasure,
                          onBackgroundTap: { showControls.toggle(); if !showControls { showKeyboard = false } })
                    .id(webID)
                if practice.measures.isEmpty {
                    ProgressView("正在排版曲谱").allowsHitTesting(false)
                }
            } else if scoreFailed {
                ContentUnavailableView {
                    Label("无法读取这份曲谱", systemImage: "music.note.list")
                } actions: {
                    Button("重试") { loadXML() }.buttonStyle(.bordered)
                }
            } else {
                ProgressView()
            }
        }
    }

    private var controlsHandle: some View {
        HStack {
            control("chevron.left", label: "返回曲谱库") { dismiss() }
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
                .accessibilityIdentifier("backToLibrary")
            Spacer(minLength: 0)
            if practice.isListening || practice.startingInput || practice.isPlaying || practice.finished {
                feedback.padding(.horizontal, 10).frame(minHeight: 30)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                    .allowsHitTesting(false)
            }
            control(showControls ? "chevron.down" : "slider.horizontal.3",
                    label: showControls ? "收起练习控制" : "练习控制") {
                showControls.toggle()
                if !showControls { showKeyboard = false }
            }
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
            .accessibilityIdentifier("practiceControls")
        }
        .padding(.horizontal, 8)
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
            Button {
                showMeasures = true
            } label: {
                Text("\(practice.measure) / \(max(practice.measures.count, piece.measureCount))")
                    .font(.footnote.monospacedDigit())
                    .frame(minHeight: 44)
                    .padding(.horizontal, 5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canPractice)
            .accessibilityLabel("第 \(practice.measure) 小节，跳转")
            .accessibilityIdentifier("measurePicker")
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
                Toggle("显示指法", isOn: $practice.showFingers)
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("速度、指法与输入设备")
            .accessibilityIdentifier("practiceSettings")
            control(practice.isPlaying ? "pause.fill" : "play.fill", label: practice.isPlaying ? "暂停示范" : "播放示范") {
                if !practice.isPlaying { showKeyboard = practice.showFingers }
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

    private var canPractice: Bool { !practice.moments.isEmpty && !scoreFailed }

    private var feedback: some View {
        let content: (String, String, Color)
        if practice.finished {
            content = ("checkmark.circle.fill", practice.feedback == .correct ? "练习完成" : "示范结束", Studio.accent)
        } else if practice.startingInput {
            content = ("mic", "等待麦克风权限", Studio.muted)
        } else if practice.isPlaying {
            content = ("waveform", "正在示范", Studio.accent)
        } else if practice.isListening {
            switch practice.feedback {
            case .wrong(let pitch): content = ("exclamationmark.circle", "听到 \(pitchName(pitch))，再试一次", .red.opacity(0.84))
            case .partial(let count, let total): content = ("circle.lefthalf.filled", "已识别 \(count) / \(total) 个音", Studio.accent)
            case .correct: content = ("checkmark.circle.fill", "正确，继续下一个音", Studio.accent)
            case nil:
                if practice.input == .midi && practice.midiSources == 0 {
                    content = ("pianokeys", "等待 MIDI 键盘连接", Studio.muted)
                } else if practice.input == .microphone {
                    content = ("mic.fill", "正在逐音识别", Studio.accent)
                } else {
                    content = ("pianokeys", "正在接收 MIDI", Studio.accent)
                }
            }
        } else if practice.input == .microphone {
            content = ("mic", "麦克风逐音核对", Studio.muted)
        } else {
            content = ("pianokeys", "MIDI 多音核对", Studio.muted)
        }
        return Label(content.1, systemImage: content.0)
            .font(.caption)
            .foregroundStyle(content.2)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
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

    private func loadXML() {
        do {
            xml = try piece.musicXML()
            webID = UUID()
            scoreFailed = false
        } catch {
            scoreFailed = true
        }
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

    private var whiteKeys: [Int] {
        let all = (21...108).filter { !Self.isBlack($0) }
        let low = notes.map(\.pitch).min() ?? 48
        let high = notes.map(\.pitch).max() ?? 72
        let anchor = (48...72).contains(low) && high <= 74 ? 48 : low - low % 12
        let first = min(all.firstIndex { $0 >= anchor } ?? 0, all.count - 15)
        let last = max(first + 14, all.firstIndex { $0 >= high } ?? all.count - 1)
        return Array(all[first...last])
    }

    var body: some View {
        GeometryReader { proxy in
            let keys = whiteKeys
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
