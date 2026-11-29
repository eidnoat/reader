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
            Form {
                Section {
                    Text(statusText)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .lineLimit(3)
                        .frame(minHeight: 44, alignment: .topLeading)

                    Button {
                        settings.save()
                        onStartFromCurrentPage(settings)
                    } label: {
                        Label(
                            L10n.string(tts.state.active ? "tts_restart_section" : "tts_start"),
                            systemImage: tts.state.active ? "arrow.counterclockwise" : "play.fill"
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if tts.state.active {
                        Button {
                            tts.togglePause()
                        } label: {
                            Label(
                                L10n.string(tts.state.playing ? "tts_pause" : "tts_resume"),
                                systemImage: tts.state.playing ? "pause.fill" : "play.fill"
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        Button(role: .destructive) {
                            tts.stop()
                        } label: {
                            Label(L10n.string("tts_stop"), systemImage: "stop.fill")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        HStack(spacing: 16) {
                            Button {
                                tts.prevSentence()
                            } label: {
                                Label(L10n.string("tts_prev_sentence"), systemImage: "backward.end.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderless)

                            Divider()

                            Button {
                                tts.nextSentence()
                            } label: {
                                Label(L10n.string("tts_next_sentence"), systemImage: "forward.end.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderless)
                        }
                        .font(.subheadline)
                    }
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
                                if !editing { settings.save() }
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
        HStack(spacing: 8) {
            Button(action: { AppleTtsPlayer.shared.prevSentence() }) {
                Image(systemName: "backward.end.fill")
                    .font(.subheadline)
            }
            .buttonStyle(.plain)

            Button(action: { AppleTtsPlayer.shared.togglePause() }) {
                Image(systemName: ttsState.playing ? "pause.fill" : "play.fill")
                    .font(.subheadline)
            }
            .buttonStyle(.plain)

            Button(action: { AppleTtsPlayer.shared.nextSentence() }) {
                Image(systemName: "forward.end.fill")
                    .font(.subheadline)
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
                .font(.caption.weight(.medium))
                .lineLimit(1)

                let rateLabel = String(format: "%.2g", (ttsState.rate * 100).rounded() / 100)
                Text("\(ttsState.sentence + 1)/\(max(1, ttsState.total)) · \(rateLabel)x")
                    .font(.caption2)
                    .foregroundColor(contentColor.opacity(0.68))
                    .monospacedDigit()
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
                Image(systemName: "xmark.circle.fill")
                    .font(.subheadline)
                    .opacity(0.75)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.string("tts_stop"))
        }
        .foregroundColor(contentColor)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(containerColor)
                .shadow(color: Color.black.opacity(0.18), radius: 10, y: 4)
        )
    }
}
