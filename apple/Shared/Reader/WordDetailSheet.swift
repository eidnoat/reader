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
    var onOpenSource: (_ bookId: String, _ sectionIndex: Int, _ locator: String) -> Void = { _, _, _ in }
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

    /// Title, annotated when the source book no longer exists.
    private func bookLabel(for entry: VocabEntryDto) -> String {
        if entry.bookTitle.isEmpty { return "书籍已移除" }
        return entry.bookAvailable ? entry.bookTitle : "\(entry.bookTitle)（书籍已移除）"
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
                                Text(canCollectMore ? "收藏这个单词" : "已达 3 条上限，删除后可添加")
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
                        Text("词典不可用").foregroundStyle(.secondary)
                    }
                } else {
                    Section("释义") {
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
                    Section("词典例句") {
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
                        Text("已达 3 条上限，删除后可添加")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(entries, id: \.entryId) { entry in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(entry.sentence)
                            Text(bookLabel(for: entry))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 12) {
                                Button("跳转") {
                                    onOpenSource(entry.bookId, Int(entry.sectionIndex), entry.locator)
                                    dismiss()
                                }
                                .disabled(!entry.bookAvailable)
                                Button("删除", role: .destructive) {
                                    onDeleteEntry(entry.entryId)
                                    entries.removeAll { $0.entryId == entry.entryId }
                                }
                            }
                            .font(.footnote)
                            .buttonStyle(.borderless)
                        }
                    }
                } header: {
                    Text("我的出处")
                }

                if isLoaded && entries.isEmpty && senses.isEmpty {
                    Section {
                        Text("暂无内容").foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(lemma)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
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
