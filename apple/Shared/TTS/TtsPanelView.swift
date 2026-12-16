import SwiftUI

struct TtsPanelView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var tts = AppleTtsPlayer.shared

    private let controlTrackWidth: CGFloat = 136
    private let controlButtonSize: CGFloat = 34

    let bookId: String
    let bookTitle: String
    let section: Int
    var onStartFromCurrentPage: (TtsUserSettings) -> Void
    var onLocateReadingPosition: () -> Void = {}
    var onDismiss: () -> Void
    var showInlineHeader: Bool = true

    @State private var settings = TtsUserSettings.load()
    @State private var voices: [TtsVoiceDto] = []
    /// Starts on the language group of the current voice, so the list opens showing
    /// the row that is actually selected.

    /// Shown on the collapsed voices row, so the current choice stays visible.
    private var currentVoiceName: String {
        // Never fall back to the raw id: "zh-CN-YunJianNeural" is not a name a reader
        // recognises, and it showed whenever the list had not loaded yet.
        voices.first { $0.id == settings.voiceId }?.name ?? ""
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

    private var errorText: String? {
        let st = tts.state
        if let err = st.error, !st.active {
            return L10n.format("tts_error_fmt", err)
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if showInlineHeader {
                PanelTitle(L10n.string("tts_panel_title"), background: PanelSurface.grouped)
            }
            panelFormContent
                .noTopScrollBleed(enabled: showInlineHeader)
        }
        .task { await loadVoicesAndRate() }
    }

    /// The playback status row.
    ///
    /// It sits in a Form row like the controls below it, and the row supplies the surface;
    /// wrapping it in a card would draw a box inside a box.
    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if tts.state.active {
                // Status + Locate/Transport row, aligned on the exact same leading glyph column
                // and trailing control track width as the speech rate row underneath.
                HStack(spacing: RowLayout.gap) {
                    Image(systemName: tts.state.playing ? "waveform" : "pause.circle.fill")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                        .frame(width: RowLayout.glyph)

                    Text(statusBadgeTitle)
                        .font(.body)
                        .foregroundColor(.primary)
                        .monospacedDigit()
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    HStack(spacing: 0) {
                        if tts.state.bookId == bookId {
                            ttsCircleIconButton(
                                systemName: "scope",
                                label: L10n.string("tts_locate_reading"),
                                foreground: .primary,
                                background: Color.secondary.opacity(0.14)
                            ) {
                                onLocateReadingPosition()
                            }
                        } else {
                            Color.clear
                                .frame(width: controlButtonSize, height: controlButtonSize)
                        }

                        Spacer(minLength: 0)

                        ttsCircleIconButton(
                            systemName: tts.state.playing ? "pause.fill" : "play.fill",
                            label: L10n.string(tts.state.playing ? "tts_pause" : "tts_resume"),
                            foreground: colorScheme == .dark ? .black : .white,
                            background: .primary
                        ) {
                            tts.togglePause()
                        }

                        Spacer(minLength: 0)

                        ttsCircleIconButton(
                            systemName: "stop.fill",
                            label: L10n.string("tts_stop"),
                            foreground: .red,
                            background: Color.red.opacity(0.14)
                        ) {
                            tts.stop()
                        }
                    }
                    .frame(width: controlTrackWidth)
                }
                .padding(.horizontal, RowLayout.inset)
            } else {
                HStack(spacing: RowLayout.gap) {
                    Image(systemName: "speaker.wave.2")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                        .frame(width: RowLayout.glyph)

                    Text(statusBadgeTitle)
                        .font(.body)
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    ttsCircleIconButton(
                        systemName: "play.fill",
                        label: L10n.string("tts_start"),
                        foreground: colorScheme == .dark ? .black : .white,
                        background: .primary
                    ) {
                        settings.save()
                        onStartFromCurrentPage(settings)
                        onDismiss()
                    }
                }
                .padding(.horizontal, RowLayout.inset)

                if let err = errorText {
                    Text(err)
                        .font(.footnote)
                        .foregroundStyle(Color.red)
                        .lineSpacing(2)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.red.opacity(0.08))
                        )
                }
            }
        }
    }

    /// A round, icon-only control used by the playback row.
    private func ttsCircleIconButton(
        systemName: String,
        label: String,
        foreground: Color,
        background: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(foreground)
                .frame(width: controlButtonSize, height: controlButtonSize)
                .background(
                    Circle().fill(background)
                )
                .contentShape(Circle())
        }
        .buttonStyle(TtsControlPressStyle())
        .accessibilityLabel(label)
        .help(label)
    }

    /// Chinese and English voices only; the other locales were a long tail that made
    /// the menu scroll past the ones a reader actually uses.
    private var selectedVoices: [TtsVoiceDto] {
        voices.filter { isChineseOrEnglish($0.lang) }
    }

    /// Whether a voice speaks Chinese or English, the only two offered.
    private func isChineseOrEnglish(_ lang: String) -> Bool {
        let low = lang.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return low.hasPrefix("zh") || low.hasPrefix("en")
    }

    /// The language a voice speaks, shown beside its name in the picker.
    private func voiceLanguageLabel(_ lang: String) -> String {
        let low = lang.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if low.hasPrefix("zh") { return L10n.string("tts_voice_group_zh") }
        if low.hasPrefix("en") { return L10n.string("tts_voice_group_en") }
        return lang
    }

    private func setRate(_ value: Double) {
        settings.rate = clampTtsRate((value * 20).rounded() / 20)
        tts.setPlaybackSpeed(settings.rate)
        AppleTtsPlayer.saveBookRate(bookId: bookId, rate: settings.rate)
    }

    private func ttsStepperButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.primary)
                .frame(width: controlButtonSize, height: controlButtonSize)
                .background(Circle().fill(Color.secondary.opacity(0.14)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.32)
    }

    /// iOS layout: native grouped Form, matching the reading-settings sheet.
    private var panelFormContent: some View {
        Form {
            // One section, no heading: every control here belongs to playback, and a
            // "Playback" label above the status row only added a level to skip.
            Section {
                // A normal row, like the four beneath it. Clearing its background and
                // insets lifted it onto a bare surface, leaving a visible seam where the
                // grouped card started under it.
                statusCard

                labeledRateRow

                // Menus rather than folds: each holds a single value, shown in place.
                sleepTimerRow

                voiceMenuRow
            }
        }
        // Each platform needs its own grouping style; neither Form defaults to one.
        #if os(iOS)
        .listStyle(.insetGrouped)
        #else
        .formStyle(.grouped)
        // A grouped Form stretches to fill whatever height it is given, so the popover
        // showed a tall card of empty space under four rows. Letting the content decide
        // the height keeps the panel as short as it actually is, within a bound so a
        // long element list cannot push it off screen.
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxHeight: 560)
        #endif
    }

    /// Sleep timer as a menu, showing the current choice in the row.
    private var sleepTimerRow: some View {
        SettingsRow(L10n.string("tts_sleep_timer"), systemImage: "moon.zzz", carded: false) {
            Picker("", selection: Binding(
                get: { tts.state.sleepMode },
                set: { tts.setSleepTimer($0) }
            )) {
                ForEach(SLEEP_TIMER_OPTIONS, id: \.key) { item in
                    Text(L10n.string(item.l10nKey)).tag(item.key)
                }
            }
            .labelsHidden()
            #if os(iOS)
            .tint(.secondary)
            #else
            .pickerStyle(.menu)
            #endif
        }
    }

    /// Language filter and voice choice, both as menus.
    ///
    /// A fold here hid the voice list behind a chevron even though picking a voice is a
    /// single choice; two menus say the same thing in two rows.
    private var voiceMenuRow: some View {
        SettingsRow(L10n.string("tts_voices"), systemImage: "waveform", carded: false) {
            Picker("", selection: Binding(
                get: { settings.voiceId },
                set: { id in
                    guard let voice = voices.first(where: { $0.id == id }) else { return }
                    settings.voiceId = voice.id
                    settings.lang = voice.lang
                    settings.save()
                    tts.changeVoice(voiceId: voice.id, lang: voice.lang)
                }
            )) {
                ForEach(selectedVoices, id: \.id) { voice in
                    Text("\(voice.name) · \(voiceLanguageLabel(voice.lang))").tag(voice.id)
                }
            }
            .labelsHidden()
            #if os(iOS)
            .tint(.secondary)
            #else
            .pickerStyle(.menu)
            #endif
        }
    }

    /// Speech rate as a plain row, for the Form layout.
    private var labeledRateRow: some View {
        HStack(spacing: RowLayout.gap) {
            Image(systemName: "gauge.medium")
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .frame(width: RowLayout.glyph)

            Text(L10n.string("tts_rate"))
                .font(.body)
                .foregroundColor(.primary)

            Spacer(minLength: 8)

            HStack(spacing: 0) {
                ttsStepperButton("minus", enabled: settings.rate > MIN_TTS_RATE) {
                    setRate(settings.rate - 0.05)
                }
                Spacer(minLength: 0)
                Text(String(format: "%.2fx", settings.rate))
                    .font(.body)
                    .monospacedDigit()
                    .frame(width: 52)
                    .multilineTextAlignment(.center)
                Spacer(minLength: 0)
                ttsStepperButton("plus", enabled: settings.rate < MAX_TTS_RATE) {
                    setRate(settings.rate + 0.05)
                }
            }
            .frame(width: controlTrackWidth)
        }
        .padding(.horizontal, RowLayout.inset)
    }


    /// Loads the voice list and restores the saved rate.
    ///
    /// This used to be attached to the macOS content view only. When iOS moved to its
    /// own Form, the task stopped running there, so `voices` stayed empty and the voice
    /// list expanded to nothing.
    private func loadVoicesAndRate() async {
        let bookSettings = AppleTtsPlayer.loadBookSettings(bookId: bookId)
        if tts.state.active && tts.state.bookId == bookId {
            settings.rate = tts.state.rate
        } else {
            settings.rate = bookSettings.rate
        }
        voices = (try? await ReaderEngineHolder.shared.engine().ttsListVoices()) ?? []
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
