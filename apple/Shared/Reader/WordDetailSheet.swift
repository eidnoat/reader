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
    var onDeleteEntry: (String) -> Void = { _ in }
    /// Called after a successful save so the reader can repaint its marks.
    var onCollected: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var dict: VocabDictDto?
    @State private var entries: [VocabEntryDto] = []
    @State private var isLoaded = false
    @State private var isCollecting = false

    private var canCollectMore: Bool { entries.count < 3 }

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
                selectedText: source.quote,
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

    /// Citation line: 《Book》 · Chapter.
    private func citation(for entry: VocabEntryDto) -> String {
        let title = entry.bookTitle.isEmpty
            ? L10n.string("vocab_book_removed")
            : (entry.bookAvailable
                ? entry.bookTitle
                : L10n.format("vocab_book_removed_fmt", entry.bookTitle))
        let quoted = entry.bookTitle.isEmpty ? title : "《\(title)》"
        let chapter = entry.sectionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return chapter.isEmpty ? quoted : "\(quoted) · \(chapter)"
    }

    var body: some View {
        NavigationStack {
            List {
                if let source = pendingSource {
                    Section {
                        Button {
                            collect(source)
                        } label: {
                            HStack {
                                if isCollecting { ProgressView() }
                                Text(
                                    canCollectMore
                                        ? L10n.string("vocab_collect_this_word")
                                        : L10n.string("vocab_limit_reached")
                                )
                            }
                        }
                        .disabled(isCollecting || !canCollectMore || !isLoaded)
                    }
                }

                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(lemma)
                            .font(.title2.weight(.bold))
                        if let phonetic = dict?.phonetic, !phonetic.isEmpty {
                            Text(phonetic)
                                .font(.caption)
                                .foregroundStyle(.secondary)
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

                Section {
                    if !canCollectMore {
                        Text(L10n.string("vocab_limit_reached"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(entries, id: \.entryId) { entry in
                        // Quote first, then its citation, so the sentence reads as
                        // coming from that book and chapter.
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
                                Button(L10n.string("vocab_action_delete"), role: .destructive) {
                                    onDeleteEntry(entry.entryId)
                                    entries.removeAll { $0.entryId == entry.entryId }
                                }
                            }
                            .font(.footnote)
                            .buttonStyle(.borderless)
                        }
                    }
                } header: {
                    Text(L10n.string("vocab_my_sources"))
                }

                if isLoaded && entries.isEmpty && senses.isEmpty {
                    Section {
                        Text(L10n.string("vocab_empty")).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(lemma)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.string("action_done")) { dismiss() }
                }
            }
        }
        .task {
            guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
            dict = try? await engine.vocabLookup(lemma: lemma)
            entries = (try? await engine.vocabEntries(lemma: lemma)) ?? []
            isLoaded = true
        }
    }
}
