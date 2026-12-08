import SwiftUI

private let voiceGroupOptions: [(key: String, l10nKey: String)] = [
    ("all", "tts_voice_group_all"),
    ("中文", "tts_voice_group_zh"),
    ("English", "tts_voice_group_en"),
    ("日韩", "tts_voice_group_jk"),
    ("其他", "tts_voice_group_other"),
]

struct TtsPanelView: View {
    @ObservedObject private var tts = AppleTtsPlayer.shared

    let bookId: String
    let bookTitle: String
    let section: Int
    var onStartFromCurrentPage: (TtsUserSettings) -> Void
    var onLocateReadingPosition: () -> Void = {}
    var onDismiss: () -> Void

    @State private var settings = TtsUserSettings.load()
    @State private var voices: [TtsVoiceDto] = []
    @State private var selectedGroup: String = "all"

    private var filteredVoices: [TtsVoiceDto] {
        if selectedGroup == "all" { return voices }
        return voices.filter { voiceLocaleGroup($0.lang) == selectedGroup }
    }

    private var statusBadgeTitle: String {
        let st = tts.state
        if st.previewing {
            return L10n.string("tts_previewing")
        }
        if st.active && st.preparing {
            return L10n.string("tts_synthesizing")
        }
        if st.active {
            return "\(L10n.format("tts_minibar_reading_sec_fmt", st.section + 1)) · \(st.sentence + 1)/\(max(1, st.total))"
        }
        return L10n.string("tts_idle")
    }

    private var statusSnippetText: String? {
        let st = tts.state
        if let err = st.error, !st.active {
            return L10n.format("tts_error_fmt", err)
        }
        if st.active && !st.currentText.isEmpty {
            return st.currentText
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 16) {
                        // Top status header
                        HStack(spacing: 8) {
                            Image(systemName: tts.state.active ? (tts.state.playing ? "waveform" : "pause.circle.fill") : "speaker.wave.2")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(tts.state.active ? Color.accentColor : Color.secondary)

                            Text(statusBadgeTitle)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(tts.state.active ? Color.primary : Color.secondary)
                                .monospacedDigit()
                                .lineLimit(1)

                            Spacer()

                            let rateBadge = String(format: "%.2g", (settings.rate * 100).rounded() / 100)
                            Text("\(rateBadge)x")
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(Color.primary.opacity(0.08))
                                )
                        }

                        // Current reading excerpt or error banner
                        if let snippet = statusSnippetText {
                            Text(snippet)
                                .font(.subheadline)
                                .foregroundStyle(tts.state.error != nil && !tts.state.active ? Color.red : Color.primary.opacity(0.88))
                                .lineSpacing(3)
                                .lineLimit(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color.primary.opacity(0.055))
                                )
                        }

                        if tts.state.active {
                            // Modern centered media transport deck
                            HStack(spacing: 30) {
                                Spacer(minLength: 0)

                                Button {
                                    tts.prevSentence()
                                } label: {
                                    Image(systemName: "backward.end.fill")
                                        .font(.system(size: 17, weight: .semibold))
                                        .foregroundStyle(.primary)
                                        .frame(width: 46, height: 46)
                                        .background(
                                            Circle()
                                                .fill(Color.primary.opacity(0.09))
                                        )
                                }
                                .buttonStyle(TtsControlPressStyle())
                                .accessibilityLabel(L10n.string("tts_prev_sentence"))

                                Button {
                                    tts.togglePause()
                                } label: {
                                    Image(systemName: tts.state.playing ? "pause.fill" : "play.fill")
                                        .font(.system(size: 24, weight: .bold))
                                        .foregroundStyle(.white)
                                        .offset(x: tts.state.playing ? 0 : 1.5)
                                        .frame(width: 60, height: 60)
                                        .background(
                                            Circle()
                                                .fill(Color.accentColor)
                                                .shadow(color: Color.accentColor.opacity(0.32), radius: 10, y: 4)
                                        )
                                }
                                .buttonStyle(TtsControlPressStyle())
                                .accessibilityLabel(L10n.string(tts.state.playing ? "tts_pause" : "tts_resume"))

                                Button {
                                    tts.nextSentence()
                                } label: {
                                    Image(systemName: "forward.end.fill")
                                        .font(.system(size: 17, weight: .semibold))
                                        .foregroundStyle(.primary)
                                        .frame(width: 46, height: 46)
                                        .background(
                                            Circle()
                                                .fill(Color.primary.opacity(0.09))
                                        )
                                }
                                .buttonStyle(TtsControlPressStyle())
                                .accessibilityLabel(L10n.string("tts_next_sentence"))

                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 2)

                            // Locate current spoken page (re-enables auto-follow)
                            if tts.state.bookId == bookId {
                                Button {
                                    onLocateReadingPosition()
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "scope")
                                            .font(.system(size: 13.5, weight: .semibold))
                                        Text(L10n.string("tts_locate_reading"))
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(Color.accentColor)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 40)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(Color.accentColor.opacity(0.14))
                                    )
                                }
                                .buttonStyle(TtsControlPressStyle())
                            }

                            // Secondary sleek pill actions: Restart from current page + Stop
                            HStack(spacing: 10) {
                                Button {
                                    settings.save()
                                    onStartFromCurrentPage(settings)
                                    onDismiss()
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "arrow.counterclockwise")
                                            .font(.system(size: 13, weight: .semibold))
                                        Text(L10n.string("tts_restart_section"))
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 40)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(Color.primary.opacity(0.085))
                                    )
                                }
                                .buttonStyle(TtsControlPressStyle())

                                Button {
                                    tts.stop()
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "stop.fill")
                                            .font(.system(size: 12, weight: .semibold))
                                        Text(L10n.string("tts_stop"))
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(.red)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 40)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(Color.red.opacity(0.14))
                                    )
                                }
                                .buttonStyle(TtsControlPressStyle())
                            }
                        } else {
                            // Idle primary start CTA pill
                            Button {
                                settings.save()
                                onStartFromCurrentPage(settings)
                                onDismiss()
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 14, weight: .bold))
                                    Text(L10n.string("tts_start"))
                                        .font(.subheadline.weight(.semibold))
                                }
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(Color.accentColor)
                                )
                            }
                            .buttonStyle(TtsControlPressStyle())
                        }
                    }
                    .padding(.vertical, 6)
                }

                Section {
                    let rateDisplay = String(format: "%.2g", (settings.rate * 100).rounded() / 100)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.format("tts_rate_fmt", rateDisplay))
                            .font(.subheadline)
                        Slider(
                            value: Binding(
                                get: { settings.rate },
                                set: { v in
                                    let stepped = (v * 20).rounded() / 20
                                    settings.rate = clampTtsRate(stepped)
                                    tts.setPlaybackSpeed(settings.rate)
                                }
                            ),
                            in: MIN_TTS_RATE...MAX_TTS_RATE,
                            onEditingChanged: { editing in
                                if !editing {
                                    AppleTtsPlayer.saveBookRate(bookId: bookId, rate: settings.rate)
                                }
                            }
                        )
                    }
                    .padding(.vertical, 2)

                    Picker(
                        L10n.string("tts_sleep_timer"),
                        selection: Binding(
                            get: { tts.state.sleepMode },
                            set: { tts.setSleepTimer($0) }
                        )
                    ) {
                        ForEach(SLEEP_TIMER_OPTIONS, id: \.key) { item in
                            let base = L10n.string(item.l10nKey)
                            let label: String = {
                                if tts.state.sleepMode == item.key, let rem = tts.state.sleepRemainingSec {
                                    return "\(base) (\(formatRemainingTimer(seconds: rem)))"
                                }
                                return base
                            }()
                            Text(label).tag(item.key)
                        }
                    }
                }

                Section {
                    HStack {
                        Text(L10n.string("tts_voices"))
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Button(L10n.string(tts.state.previewing ? "tts_previewing_btn" : "tts_preview_btn")) {
                            tts.previewVoice(voiceId: settings.voiceId, lang: settings.lang)
                        }
                        .buttonStyle(.borderless)
                        .disabled(tts.state.active || tts.state.previewing)
                    }

                    Picker("", selection: $selectedGroup) {
                        ForEach(voiceGroupOptions, id: \.key) { grp in
                            Text(L10n.string(grp.l10nKey)).tag(grp.key)
                        }
                    }
                    .pickerStyle(.segmented)

                    ForEach(filteredVoices, id: \.id) { voice in
                        let selected = settings.voiceId == voice.id
                        Button {
                            settings.voiceId = voice.id
                            settings.lang = voice.lang
                            settings.save()
                            tts.changeVoice(voiceId: voice.id, lang: voice.lang)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(voice.name)
                                        .font(.body)
                                        .foregroundColor(.primary)
                                    Text("\(voice.localeDisplay) · \(voice.gender)")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.body.weight(.semibold))
                                        .foregroundColor(.accentColor)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle(L10n.string("tts_panel_title"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("action_done"), action: onDismiss)
                }
            }
            .task {
                let bookSettings = AppleTtsPlayer.loadBookSettings(bookId: bookId)
                if tts.state.active && tts.state.bookId == bookId {
                    settings.rate = tts.state.rate
                } else {
                    settings.rate = bookSettings.rate
                }
                voices = (try? await ReaderEngineHolder.shared.engine().ttsListVoices()) ?? []
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 540)
        #endif
    }
}

struct TtsWaveformBarsView: View {
    let isAnimating: Bool
    let color: Color

    private let staticHeights: [CGFloat] = [0.36, 0.74, 0.54, 0.34]
    private let phases: [Double] = [0.0, 1.35, 2.6, 3.85]
    private let speeds: [Double] = [5.4, 6.7, 5.9, 7.1]

    var body: some View {
        Group {
            if isAnimating {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    barsRow(heights: (0..<4).map { idx in
                        let wave = 0.5 + 0.5 * sin(t * speeds[idx] + phases[idx])
                        return CGFloat(0.24 + 0.72 * wave)
                    })
                }
            } else {
                barsRow(heights: staticHeights)
            }
        }
        .frame(width: 18, height: 18)
    }

    private func barsRow(heights: [CGFloat]) -> some View {
        HStack(alignment: .center, spacing: 2.5) {
            ForEach(0..<4, id: \.self) { idx in
                Capsule(style: .continuous)
                    .fill(color)
                    .frame(width: 2.5, height: max(4, 18 * heights[idx]))
            }
        }
        .frame(width: 18, height: 18, alignment: .center)
    }
}

struct TtsMiniBarView: View {
    let ttsState: TtsPlaybackState
    let detachedFromReading: Bool
    let containerColor: Color
    let contentColor: Color
    var onLocateReadingPosition: () -> Void
    var onOpenTtsPanel: () -> Void
    var onStop: () -> Void

    #if os(macOS)
    @State private var showQuickMenu = false
    #endif

    private var buttonCircleLabel: some View {
        ZStack(alignment: .topTrailing) {
            ZStack {
                if ttsState.preparing {
                    ProgressView()
                        .controlSize(.small)
                        .tint(contentColor)
                } else {
                    TtsWaveformBarsView(
                        isAnimating: ttsState.playing,
                        color: contentColor
                    )
                }
            }
            .frame(width: 44, height: 44)
            .background(
                Circle()
                    .fill(containerColor)
                    .overlay(
                        Circle()
                            .strokeBorder(contentColor.opacity(0.14), lineWidth: 0.75)
                    )
                    .shadow(color: Color.black.opacity(0.20), radius: 8, y: 3)
            )

            if detachedFromReading {
                Circle()
                    .fill(Color.blue)
                    .frame(width: 9, height: 9)
                    .overlay(
                        Circle()
                            .strokeBorder(containerColor, lineWidth: 1.5)
                    )
                    .offset(x: -2, y: 2)
            }
        }
        .contentShape(Circle())
    }

    var body: some View {
        #if os(macOS)
        // On macOS, SwiftUI `Menu` with `.borderlessButton` strips non-Text/Image custom shapes
        // (turning the button invisible). Use a standard `Button` + floating `.popover` quick menu.
        Button {
            showQuickMenu.toggle()
        } label: {
            buttonCircleLabel
        }
        .buttonStyle(TtsControlPressStyle())
        .accessibilityLabel(L10n.string("tts_panel_title"))
        .help(L10n.string("tts_panel_title"))
        .popover(isPresented: $showQuickMenu, arrowEdge: .top) {
            MacTtsQuickMenuPopover(
                isPlaying: ttsState.playing,
                onTogglePause: {
                    showQuickMenu = false
                    AppleTtsPlayer.shared.togglePause()
                },
                onLocateReadingPosition: {
                    showQuickMenu = false
                    onLocateReadingPosition()
                },
                onOpenTtsPanel: {
                    showQuickMenu = false
                    onOpenTtsPanel()
                },
                onStop: {
                    showQuickMenu = false
                    onStop()
                }
            )
        }
        #else
        Menu {
            Button {
                AppleTtsPlayer.shared.togglePause()
            } label: {
                Label(
                    L10n.string(ttsState.playing ? "tts_pause" : "tts_resume"),
                    systemImage: ttsState.playing ? "pause.fill" : "play.fill"
                )
            }

            Button(action: onLocateReadingPosition) {
                Label(L10n.string("tts_locate_reading"), systemImage: "scope")
            }

            Divider()

            Button(action: onOpenTtsPanel) {
                Label(L10n.string("tts_open_settings"), systemImage: "slider.horizontal.3")
            }

            Button(role: .destructive, action: onStop) {
                Label(L10n.string("tts_stop"), systemImage: "stop.fill")
            }
        } label: {
            buttonCircleLabel
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(L10n.string("tts_panel_title"))
        .help(L10n.string("tts_panel_title"))
        #endif
    }
}

#if os(macOS)
private struct MacTtsQuickMenuPopover: View {
    let isPlaying: Bool
    var onTogglePause: () -> Void
    var onLocateReadingPosition: () -> Void
    var onOpenTtsPanel: () -> Void
    var onStop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            MacTtsQuickMenuRow(
                title: L10n.string(isPlaying ? "tts_pause" : "tts_resume"),
                systemImage: isPlaying ? "pause.fill" : "play.fill",
                tint: .primary,
                action: onTogglePause
            )
            MacTtsQuickMenuRow(
                title: L10n.string("tts_locate_reading"),
                systemImage: "scope",
                tint: .primary,
                action: onLocateReadingPosition
            )
            Divider()
                .padding(.vertical, 4)
            MacTtsQuickMenuRow(
                title: L10n.string("tts_open_settings"),
                systemImage: "slider.horizontal.3",
                tint: .primary,
                action: onOpenTtsPanel
            )
            MacTtsQuickMenuRow(
                title: L10n.string("tts_stop"),
                systemImage: "stop.fill",
                tint: .red,
                action: onStop
            )
        }
        .padding(6)
        .frame(width: 196)
    }
}

private struct MacTtsQuickMenuRow: View {
    let title: String
    let systemImage: String
    let tint: Color
    var action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 12.5, weight: .semibold))
                    .frame(width: 16, alignment: .center)
                Text(title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                Spacer(minLength: 4)
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovering ? Color.primary.opacity(0.08) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}
#endif

private struct TtsControlPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1.0)
            .opacity(configuration.isPressed ? 0.82 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}
