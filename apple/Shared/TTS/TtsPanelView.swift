import SwiftUI

// No "All" option: the list is grouped by language, and an ungrouped view only
// duplicated entries while hiding which language a voice belonged to.
private let voiceGroupOptions: [(key: String, l10nKey: String)] = [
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
    /// Starts on the language group of the current voice, so the list opens showing
    /// the row that is actually selected.
    @State private var selectedGroup: String = ""
    @State private var showVoices = false

    private var filteredVoices: [TtsVoiceDto] {
        if selectedGroup.isEmpty { return voices }
        return voices.filter { voiceLocaleGroup($0.lang) == selectedGroup }
    }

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
        #if os(macOS)
        // No intrinsic size here: the hosting popover sets the frame. A minWidth larger
        // than the popover's own width made this panel lay out wider than the
        // reading-settings sheet, so their content gutters did not line up.
        formContent
            .task { await loadVoicesAndRate() }
        #else
        NavigationStack {
            iosFormContent
                .navigationTitle(L10n.string("tts_panel_title"))
                .navigationBarTitleDisplayMode(.inline)
        }
        .task { await loadVoicesAndRate() }
        #endif
    }

    /// The playback status card, shared by both layouts so the two cannot drift.
    private var statusCard: some View {
        // iOS shows this inside a Form row, which already supplies the surface, so a
        // SectionCard there drew a second rounded box within the first. macOS has no
        // such row, so the card is what gives it a surface.
        #if os(iOS)
        statusCardBody
        #else
        SectionCard { statusCardBody }
        #endif
    }

    private var statusCardBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            if tts.state.active {
                // Status + Locate row
                HStack(spacing: 8) {
                    Image(systemName: tts.state.playing ? "waveform" : "pause.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)

                    Text(statusBadgeTitle)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                        .lineLimit(1)

                    Spacer()

                    if tts.state.bookId == bookId {
                        Button {
                            onLocateReadingPosition()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "scope")
                                    .font(.system(size: 12, weight: .semibold))
                                Text(L10n.string("tts_locate_reading"))
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Color.accentColor.opacity(0.12))
                            )
                        }
                        .buttonStyle(TtsControlPressStyle())
                    }
                }

                // Balanced Pause/Resume + Stop actions
                HStack(spacing: 10) {
                    Button {
                        tts.togglePause()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: tts.state.playing ? "pause.fill" : "play.fill")
                                .font(.system(size: 12, weight: .bold))
                            Text(L10n.string(tts.state.playing ? "tts_pause" : "tts_resume"))
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.accentColor)
                        )
                    }
                    .buttonStyle(TtsControlPressStyle())

                    Button {
                        tts.stop()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 11, weight: .semibold))
                            Text(L10n.string("tts_stop"))
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.red.opacity(0.12))
                        )
                    }
                    .buttonStyle(TtsControlPressStyle())
                }
            } else {
                // Idle compact row: status on left, Start Reading pill on right
                HStack(spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "speaker.wave.2")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(statusBadgeTitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    Button {
                        settings.save()
                        onStartFromCurrentPage(settings)
                        onDismiss()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 12, weight: .bold))
                            Text(L10n.string("tts_start"))
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .frame(height: 34)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.accentColor)
                        )
                    }
                    .buttonStyle(TtsControlPressStyle())
                }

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
        // macOS: the card supplies its own padding. iOS: the Form row already insets its
        // content, so adding 12 on top would double it.
        #if os(macOS)
        .padding(12)
        #endif
    }

    /// The language filter above the voice list, shared by both layouts.
    private var voiceGroupPicker: some View {
        Picker("", selection: $selectedGroup) {
            ForEach(voiceGroupOptions, id: \.key) { grp in
                Text(L10n.string(grp.l10nKey)).tag(grp.key)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    /// One selectable voice, with its own preview control.
    @ViewBuilder
    private func voiceRow(_ voice: TtsVoiceDto) -> some View {
        let selected = settings.voiceId == voice.id
        Button {
            settings.voiceId = voice.id
            settings.lang = voice.lang
            settings.save()
            tts.changeVoice(voiceId: voice.id, lang: voice.lang)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(voice.name)
                        .font(.body)
                        .foregroundColor(.primary)
                    Text("\(voice.localeDisplay) · \(voice.gender)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                // The checkmark sits before the play button, in a fixed-width slot, so
                // every play button lines up in one column whether or not its row is
                // selected.
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundColor(.accentColor)
                    .frame(width: 16)
                    .opacity(selected ? 1 : 0)

                // Preview this specific voice, not whichever is currently selected.
                Button {
                    tts.previewVoice(voiceId: voice.id, lang: voice.lang)
                } label: {
                    Image(systemName: "play.circle")
                        .font(.system(size: 16))
                        .foregroundColor(.accentColor)
                        .frame(width: 20)
                }
                .buttonStyle(.plain)
                .disabled(tts.state.active || tts.state.previewing)
                .opacity(tts.state.active || tts.state.previewing ? 0.35 : 1)
                .help(L10n.string("tts_preview_btn"))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 3)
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
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.secondary.opacity(0.14)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.32)
    }

    /// iOS layout: native grouped Form, matching the reading-settings sheet.
    private var iosFormContent: some View {
        Form {
            // The status card is its own section. Sharing one with the rate row merged
            // two unrelated things into a single rounded block: the card carried no
            // surface of its own while the row did, so the seam between them read as a
            // layout bug rather than a boundary.
            Section(L10n.string("tts_playback_section")) {
                statusCard
            }

            Section {
                labeledRateRow
            }

            Section(L10n.string("tts_sleep_timer")) {
                // Kept inside the row's normal insets: zeroing them let the chips run to
                // the section edge, and the first one was clipped by the rounded corner.
                WrappingSegmentedControl(
                    options: SLEEP_TIMER_OPTIONS.map(\.key),
                    label: { key in
                        let item = SLEEP_TIMER_OPTIONS.first { $0.key == key }
                        let base = L10n.string(item?.l10nKey ?? "tts_sleep_off")
                        if tts.state.sleepMode == key, let rem = tts.state.sleepRemainingSec {
                            return "\(base) (\(formatRemainingTimer(seconds: rem)))"
                        }
                        return base
                    },
                    selection: Binding(
                        get: { tts.state.sleepMode },
                        set: { tts.setSleepTimer($0) }
                    )
                )
                .padding(.vertical, 4)
            }

            Section(L10n.string("tts_voice_section")) {
                DisclosureGroup(isExpanded: $showVoices) {
                    voiceGroupPicker
                        .padding(.vertical, 4)

                    ForEach(filteredVoices, id: \.id) { voice in
                        voiceRow(voice)
                    }
                } label: {
                    LabeledContent(L10n.string("tts_voices")) {
                        Text(currentVoiceName).foregroundColor(.secondary)
                    }
                }
            }
        }
        // Both Form layouts are iOS-only, but Swift still type-checks the whole body for
        // every platform, and .insetGrouped does not exist on macOS.
        #if os(iOS)
        .listStyle(.insetGrouped)
        #endif
    }

    /// Speech rate as a plain row, for the Form layout.
    private var labeledRateRow: some View {
        HStack {
            Text(L10n.string("tts_rate"))
            Spacer()
            ttsStepperButton("minus", enabled: settings.rate > MIN_TTS_RATE) {
                setRate(settings.rate - 0.05)
            }
            Text(String(format: "%.2fx", settings.rate))
                .monospacedDigit()
                .frame(minWidth: 58)
                .multilineTextAlignment(.center)
            ttsStepperButton("plus", enabled: settings.rate < MAX_TTS_RATE) {
                setRate(settings.rate + 0.05)
            }
        }
    }

    private var formContent: some View {
        // A plain scrolling column, matching the reading-settings sheet: a grouped Form
        // on macOS boxes every Section separately, so "Playback" could not own the rows
        // that follow it the way a second-level heading does on Android.
        VStack(spacing: 0) {
            // Outside the scrolling column, like the reading-settings panel, so the title
            // stays put and sits on the same inset as the rows beneath it. iOS names the
            // modal in its navigation bar instead, as is conventional there.
            #if os(macOS)
            PanelTitle(L10n.string("tts_panel_title"))
            #endif

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                // The status card is part of playback, not a header above it: on Android
                // it sits under the same "Playback" label, after the heading.
                SectionHeading(L10n.string("tts_playback_section"))

                statusCard

                // Same control as the settings sheet: macOS's Stepper draws two tiny
                // chevrons that are hard to hit and look nothing like the rest.
                SettingsRow(L10n.string("tts_rate")) {
                    HStack(spacing: 8) {
                        ttsStepperButton("minus", enabled: settings.rate > MIN_TTS_RATE) {
                            setRate(settings.rate - 0.05)
                        }
                        Text(String(format: "%.2fx", settings.rate))
                            .font(.body)
                            .monospacedDigit()
                            .frame(minWidth: 58)
                            .multilineTextAlignment(.center)
                        ttsStepperButton("plus", enabled: settings.rate < MAX_TTS_RATE) {
                            setRate(settings.rate + 0.05)
                        }
                    }
                }

                // Its own second-level heading, like Playback and Voices. As a small
                // grey label it read as a field name inside the Playback group rather
                // than a section of its own.
                SectionHeading(L10n.string("tts_sleep_timer"))

                // Chips rather than a segmented picker: five options do not fit an
                // iPhone-wide sheet, and the segmented style truncates rather than wraps.
                WrappingSegmentedControl(
                    options: SLEEP_TIMER_OPTIONS.map(\.key),
                    label: { key in
                        let item = SLEEP_TIMER_OPTIONS.first { $0.key == key }
                        let base = L10n.string(item?.l10nKey ?? "tts_sleep_off")
                        if tts.state.sleepMode == key, let rem = tts.state.sleepRemainingSec {
                            return "\(base) (\(formatRemainingTimer(seconds: rem)))"
                        }
                        return base
                    },
                    selection: Binding(
                        get: { tts.state.sleepMode },
                        set: { tts.setSleepTimer($0) }
                    )
                )

                SectionHeading(L10n.string("tts_voice_section"))

                FoldSection(
                    L10n.string("tts_voices"),
                    isExpanded: $showVoices,
                    summary: currentVoiceName
                ) {
                        voiceGroupPicker

                        ForEach(filteredVoices, id: \.id) { voice in
                            voiceRow(voice)
                        }
                }
                }
                // Insets belong on the content column, not on the ScrollView, exactly as
                // in the reading-settings panel: on the ScrollView the scrollable area
                // itself shrinks, which left the two panels with different gutters.
                .padding(.horizontal, PanelLayout.inset)
                .padding(.top, 8)
                .padding(.bottom, 20)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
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
        // Open on the current voice's language, since there is no "All" group.
        if selectedGroup.isEmpty, let current = voices.first(where: { $0.id == settings.voiceId }) {
            selectedGroup = voiceLocaleGroup(current.lang)
        }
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
