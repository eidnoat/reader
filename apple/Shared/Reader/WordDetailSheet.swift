import SwiftUI

/// Dictionary meaning plus collected sources for one word.
///
/// Mirrors the Android `WordDetail` composable: every sense is shown grouped by
/// part of speech, the dictionary examples are hidden when absent, and each
/// collected source can be jumped to or removed.
struct WordDetailSheet: View {
    let lemma: String
    /// Selection this card was opened from, when it came from the reader.
    var pendingSource: SelectionPayload? = nil
    /// Changes when the host wants this card to refetch its sources.
    var reloadToken: Int = 0
    var onDeleteEntry: (String) -> Void = { _ in }
    /// Called after a successful save so the reader can repaint its marks.
    var onCollected: () -> Void = {}
    /// Removes the word entirely; the host confirms before calling.
    var onUnsaveWord: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var dict: VocabDictDto?
    @State private var entries: [VocabEntryDto] = []
    @State private var isLoaded = false
    @State private var isCollecting = false
    @State private var preservedWordForm: String?

    /// Removes the matching entry for the active reading context.
    private func removeContext(_ entry: VocabEntryDto) {
        if !entry.wordForm.isEmpty {
            preservedWordForm = entry.wordForm
        }
        deleteEntry(entry.entryId)
    }

    private func deleteEntry(_ entryId: String) {
        isCollecting = true
        Task {
            guard let engine = try? ReaderEngineHolder.shared.engine() else {
                await MainActor.run { isCollecting = false }
                return
            }
            let removed = (try? await engine.vocabRemoveEntry(entryId: entryId)) ?? false
            await MainActor.run {
                if removed {
                    entries.removeAll { $0.entryId == entryId }
                    onDeleteEntry(entryId)
                }
                isCollecting = false
            }
        }
    }

    private func matchingEntry(for source: SelectionPayload) -> VocabEntryDto? {
        let targetLocator = "range:\(source.startChar):\(source.endChar)"
        let targetBook = source.bookId ?? ""
        let targetSection = UInt32(max(0, source.sectionIndex ?? 0))
        return entries.first {
            $0.bookId == targetBook &&
                $0.locator == targetLocator &&
                $0.sectionIndex == targetSection
        }
    }

    /// Saves the location this card was opened from.
    private func collect(_ source: SelectionPayload) {
        isCollecting = true
        Task {
            guard let engine = try? ReaderEngineHolder.shared.engine() else {
                await MainActor.run { isCollecting = false }
                return
            }
            _ = try? await engine.vocabAddEntry(
                bookId: source.bookId ?? "",
                sectionIndex: UInt32(source.sectionIndex ?? 0),
                locator: "range:\(source.startChar):\(source.endChar)",
                selectedText: preservedWordForm ?? source.quote,
                contextText: source.contextText,
                contextStart: source.contextStart.map(UInt32.init),
                contextEnd: source.contextEnd.map(UInt32.init)
            )
            let refreshed = (try? await engine.vocabEntries(lemma: lemma)) ?? []
            await MainActor.run {
                entries = refreshed
                isCollecting = false
                onCollected()
            }
        }
    }

    /// Sentence with the collected word emphasised.
    private func highlightedSentence(_ entry: VocabEntryDto) -> AttributedString {
        var text = AttributedString(entry.sentence)
        for target in [entry.lemma, entry.wordForm].filter({ !$0.isEmpty }) {
            var search = text.startIndex..<text.endIndex
            while let found = text[search].range(of: target, options: .caseInsensitive) {
                text[found].font = .body.bold()
                if found.upperBound >= text.endIndex { break }
                search = found.upperBound..<text.endIndex
            }
        }
        return text
    }

    /// Citation line for a source, localized for the current UI language.
    private func citation(for entry: VocabEntryDto) -> String {
        let quoted: String
        if entry.bookTitle.isEmpty {
            quoted = L10n.string("vocab_book_removed")
        } else if !entry.bookAvailable {
            quoted = L10n.format("vocab_book_removed_fmt", entry.bookTitle)
        } else {
            quoted = L10n.format("vocab_book_quote_fmt", entry.bookTitle)
        }
        let rawSection = entry.sectionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let chapter = localizeSectionTitle(rawSection)
        return chapter.isEmpty ? quoted : "\(quoted) · \(chapter)"
    }

    private func localizeSectionTitle(_ raw: String) -> String {
        guard !raw.isEmpty else { return raw }
        let pattern = #"^(?:Page\s+(\d+)|第\s*(\d+)\s*页)(?:\s*·\s*(.+))?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw))
        else {
            return raw
        }
        let ns = raw as NSString
        let pageDigits: String
        if match.range(at: 1).location != NSNotFound {
            pageDigits = ns.substring(with: match.range(at: 1))
        } else if match.range(at: 2).location != NSNotFound {
            pageDigits = ns.substring(with: match.range(at: 2))
        } else {
            return raw
        }
        guard let pageNum = Int(pageDigits) else { return raw }
        let localizedPage = L10n.format("search_page_label_fmt", pageNum)
        if match.range(at: 3).location != NSNotFound {
            let rest = ns.substring(with: match.range(at: 3)).trimmingCharacters(in: .whitespacesAndNewlines)
            return rest.isEmpty ? localizedPage : "\(localizedPage) · \(rest)"
        }
        return localizedPage
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(lemma)
                                    .font(.title2.weight(.bold))
                                if !entries.isEmpty {
                                    let badge = HStack(spacing: 4) {
                                        Text(L10n.format("vocab_saved_badge_fmt", entries.count))
                                            .font(.caption2.weight(.medium))
                                        if onUnsaveWord != nil {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 9, weight: .semibold))
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                                    .foregroundStyle(Color.accentColor)

                                    if let onUnsaveWord {
                                        Button(action: onUnsaveWord) {
                                            badge
                                        }
                                        .buttonStyle(.borderless)
                                        .accessibilityLabel(L10n.string("vocab_unsave_word"))
                                    } else {
                                        badge
                                    }
                                }
                            }
                            if let phonetic = dict?.phonetic, !phonetic.isEmpty {
                                Text(phonetic)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        // The right bookmark strictly reflects the active reading context.
                        if let source = pendingSource {
                            let activeEntry = matchingEntry(for: source)
                            Button {
                                if let activeEntry {
                                    removeContext(activeEntry)
                                } else {
                                    collect(source)
                                }
                            } label: {
                                if isCollecting {
                                    ProgressView()
                                } else {
                                    Image(systemName: activeEntry != nil ? "bookmark.fill" : "bookmark")
                                }
                            }
                            .buttonStyle(.borderless)
                            .disabled(isCollecting || !isLoaded)
                            .accessibilityLabel(
                                L10n.string(activeEntry != nil ? "vocab_unsave_context" : "vocab_save_context")
                            )
                        }
                    }
                }

                // Meanings, grouped by part of speech, shown in full.
                let senses = dict?.senses ?? []
                if senses.isEmpty {
                    Section {
                        Text(L10n.string("vocab_dict_unavailable")).foregroundStyle(.secondary)
                    }
                } else {
                    Section(L10n.string("vocab_senses")) {
                        ForEach(Array(senses.enumerated()), id: \.offset) { _, sense in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(sense.pos).font(.subheadline.weight(.semibold))
                                ForEach(sense.meanings, id: \.self) { meaning in
                                    Text(meaning).font(.body)
                                }
                            }
                        }
                    }
                }

                // Dictionary examples are optional; the section is omitted when
                // the entry has none.
                let examples = dict?.examples ?? []
                if !examples.isEmpty {
                    Section(L10n.string("vocab_examples")) {
                        ForEach(Array(examples.enumerated()), id: \.offset) { _, example in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(example.en)
                                if let zh = example.zh, !zh.isEmpty {
                                    Text(zh)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                // Hidden entirely while the word has no sources: an empty
                // "Sources" heading only adds noise to a lookup.
                if !entries.isEmpty {
                    Section {
                        ForEach(entries, id: \.entryId) { entry in
                            // Quote first, then its citation, so the sentence
                            // reads as coming from that book and chapter.
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .top, spacing: 10) {
                                    Rectangle()
                                        .fill(Color.accentColor.opacity(0.35))
                                        .frame(width: 2)
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(highlightedSentence(entry))
                                        Text(citation(for: entry))
                                            .font(.caption)
                                            .foregroundStyle(Color.accentColor.opacity(0.85))
                                    }
                                }
                                HStack {
                                    Spacer()
                                    // Small destructive action, tucked into the
                                    // corner so it does not compete with the quote.
                                    Button {
                                        deleteEntry(entry.entryId)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 13))
                                    }
                                    .buttonStyle(.borderless)
                                    .foregroundStyle(.red)
                                    .accessibilityLabel(L10n.string("vocab_action_delete"))
                                }
                            }
                        }
                    } header: {
                        Text(L10n.string("vocab_my_sources"))
                    }
                }

                if isLoaded && entries.isEmpty && senses.isEmpty {
                    Section {
                        Text(L10n.string("vocab_empty")).foregroundStyle(.secondary)
                    }
                }
            }
            // Title matches the read-aloud and settings sheets.
            .navigationTitle(L10n.string("vocab_card_title"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.string("action_done")) { dismiss() }
                }
            }
        }
        .task(id: reloadToken) {
            guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
            dict = try? await engine.vocabLookup(lemma: lemma)
            entries = (try? await engine.vocabEntries(lemma: lemma)) ?? []
            isLoaded = true
        }
    }
}
