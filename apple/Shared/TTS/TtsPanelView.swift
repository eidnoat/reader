import SwiftUI

private let voiceGroupOptions: [(key: String, l10nKey: String)] = [
    ("all", "tts_voice_group_all"),
    ("中文", "tts_voice_group_zh"),
    ("English", "tts_voice_group_en"),
    ("日韩", "tts_voice_group_jk"),
    ("其他", "tts_voice_group_other"),
]

struct TtsPanelView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var tts = AppleTtsPlayer.shared

    let bookId: String
    let bookTitle: String
    let section: Int
    var onStartFromCurrentPage: (TtsUserSettings) -> Void
    var onDismiss: () -> Void

    @State private var settings = TtsUserSettings.load()
    @State private var voices: [TtsVoiceDto] = []
    @State private var selectedGroup: String = "all"

    private var filteredVoices: [TtsVoiceDto] {
        if selectedGroup == "all" { return voices }
        return voices.filter { voiceLocaleGroup($0.lang) == selectedGroup }
    }

    private var statusText: String {
        let st = tts.state
        if let err = st.error, !st.active {
            return L10n.format("tts_error_fmt", err)
        }
        if st.previewing {
            return L10n.string("tts_previewing")
        }
        if st.active && st.preparing {
            return L10n.string("tts_synthesizing")
        }
        if st.active {
            return L10n.format(
                "tts_playing_fmt",
                st.section + 1,
                st.sentence + 1,
                max(1, st.total),
                st.currentText
            )
        }
        return L10n.string("tts_idle")
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(statusText)
                        .font(.footnote)
                        .foregroundColor(AppTheme.onSurfaceVariant(colorScheme))
                        .lineLimit(3)
                        .frame(minHeight: 54, alignment: .topLeading)

                    HStack(spacing: 10) {
                        Button(L10n.string(tts.state.active ? "tts_restart_section" : "tts_start")) {
                            settings.save()
                            onStartFromCurrentPage(settings)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AppTheme.primary(colorScheme))
                        .foregroundColor(AppTheme.onPrimary(colorScheme))

                        if tts.state.active {
                            Button(L10n.string(tts.state.playing ? "tts_pause" : "tts_resume")) {
                                tts.togglePause()
                            }
                            .buttonStyle(.bordered)

                            Button(L10n.string("tts_stop")) {
                                tts.stop()
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    if tts.state.active {
                        HStack(spacing: 12) {
                            Button(L10n.string("tts_prev_sentence")) { tts.prevSentence() }
                                .buttonStyle(.borderless)
                            Button(L10n.string("tts_next_sentence")) { tts.nextSentence() }
                                .buttonStyle(.borderless)
                        }
                    }
                }

                Section {
                    let rateDisplay = String(format: "%.2g", (settings.rate * 100).rounded() / 100)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.format("tts_rate_fmt", rateDisplay))
                            .font(.subheadline.weight(.medium))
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
                                if !editing { settings.save() }
                            }
                        )
                        .tint(AppTheme.primary(colorScheme))
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.string("tts_sleep_timer"))
                            .font(.subheadline.weight(.medium))
                        FlowWrapLayout(spacing: 8) {
                            ForEach(SLEEP_TIMER_OPTIONS, id: \.key) { item in
                                let base = L10n.string(item.l10nKey)
                                let selected = tts.state.sleepMode == item.key
                                let label: String = {
                                    if selected, let rem = tts.state.sleepRemainingSec {
                                        return "\(base) (\(formatRemainingTimer(seconds: rem)))"
                                    }
                                    return base
                                }()
                                Button {
                                    tts.setSleepTimer(item.key)
                                } label: {
                                    Text(label)
                                        .font(.caption.weight(selected ? .bold : .regular))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(selected ? AppTheme.primary(colorScheme) : AppTheme.surfaceHigh(colorScheme))
                                        )
                                        .foregroundColor(selected ? AppTheme.onPrimary(colorScheme) : AppTheme.onSurface(colorScheme))
                                }
                                .buttonStyle(.plain)
                            }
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
                        .disabled(tts.state.active || tts.state.previewing)
                    }

                    FlowWrapLayout(spacing: 8) {
                        ForEach(voiceGroupOptions, id: \.key) { grp in
                            let selected = selectedGroup == grp.key
                            Button {
                                selectedGroup = grp.key
                            } label: {
                                Text(L10n.string(grp.l10nKey))
                                    .font(.caption.weight(selected ? .bold : .regular))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(selected ? AppTheme.primary(colorScheme) : AppTheme.surfaceHigh(colorScheme))
                                    )
                                    .foregroundColor(selected ? AppTheme.onPrimary(colorScheme) : AppTheme.onSurface(colorScheme))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    ForEach(filteredVoices, id: \.id) { voice in
                        let selected = settings.voiceId == voice.id
                        Button {
                            settings.voiceId = voice.id
                            settings.lang = voice.lang
                            settings.save()
                            if tts.state.active, let activeBook = tts.state.bookId {
                                tts.start(
                                    bookId: activeBook,
                                    bookTitle: tts.state.bookTitle,
                                    startSection: tts.state.section,
                                    settings: settings
                                )
                            }
                        } label: {
                            HStack {
                                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                                    .foregroundColor(selected ? AppTheme.primary(colorScheme) : AppTheme.onSurfaceVariant(colorScheme))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(voice.name)
                                        .font(.body)
                                        .foregroundColor(AppTheme.onSurface(colorScheme))
                                    Text("\(voice.localeDisplay) · \(voice.gender)")
                                        .font(.caption)
                                        .foregroundColor(AppTheme.onSurfaceVariant(colorScheme))
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle(L10n.string("tts_panel_title"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("action_close"), action: onDismiss)
                }
            }
            .task {
                voices = (try? await ReaderEngineHolder.shared.engine().ttsListVoices()) ?? []
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 540)
        #endif
    }
}

struct TtsMiniBarView: View {
    let ttsState: TtsPlaybackState
    let detachedFromReading: Bool
    let containerColor: Color
    let contentColor: Color
    var onJumpBackToReading: () -> Void
    var onOpenTtsPanel: () -> Void
    var onStop: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: { AppleTtsPlayer.shared.prevSentence() }) {
                Image(systemName: "backward.end")
            }
            .buttonStyle(.plain)

            Button(action: { AppleTtsPlayer.shared.togglePause() }) {
                Image(systemName: ttsState.playing ? "pause.fill" : "play.fill")
            }
            .buttonStyle(.plain)

            Button(action: { AppleTtsPlayer.shared.nextSentence() }) {
                Image(systemName: "forward.end")
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                Text(
                    ttsState.currentText.isEmpty
                        ? (ttsState.preparing
                            ? L10n.string("tts_synthesizing")
                            : L10n.format("tts_minibar_reading_sec_fmt", ttsState.section + 1))
                        : ttsState.currentText
                )
                .font(.caption)
                .lineLimit(1)

                let rateLabel = String(format: "%.2g", (ttsState.rate * 100).rounded() / 100)
                Text("\(ttsState.sentence + 1)/\(max(1, ttsState.total)) · \(rateLabel)x")
                    .font(.caption2)
                    .foregroundColor(contentColor.opacity(0.7))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpenTtsPanel)

            if detachedFromReading {
                Button(L10n.string("tts_minibar_back_to_reading"), action: onJumpBackToReading)
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.plain)
            }

            Button(action: onStop) {
                Image(systemName: "stop.fill")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.string("tts_stop"))
        }
        .foregroundColor(contentColor)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(containerColor)
                .shadow(color: Color.black.opacity(0.18), radius: 8, y: 3)
        )
    }
}
