import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Vocabulary book list: collected words plus the selected word's detail.
struct VocabularyBookView: View {
    @State private var words: [VocabWordDto] = []
    @State private var selected: String?
    @State private var detailLemma: String?
    @State private var detailReloadToken = 0
    /// Word waiting for a confirmation before every source is removed.
    @State private var confirmUnsaveLemma: String?
    @State private var isAvailable = true
    #if os(macOS)
    @AppStorage("mac_vocab_sidebar_width") private var sidebarWidth: Double = 210
    @State private var dragStartWidth: Double?
    #endif

    var body: some View {
        Group {
            if !isAvailable {
                placeholder(L10n.string("vocab_dict_unavailable_hint"), systemImage: "book.closed")
            } else if words.isEmpty {
                placeholder(L10n.string("vocab_empty"), systemImage: "bookmark")
            } else {
                #if os(macOS)
                HStack(spacing: 0) {
                    List(words, id: \.lemma, selection: $selected) { word in
                        HStack {
                            Text(word.lemma)
                                .fontWeight(selected == word.lemma ? .semibold : .regular)
                            Spacer()
                            CountBadge(count: word.count)
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                        .tag(word.lemma)
                    }
                    .listStyle(.sidebar)
                    .frame(width: min(max(sidebarWidth, 160), 340))

                    Divider()
                        .overlay {
                            Color.clear
                                .frame(width: 7)
                                .contentShape(Rectangle())
                                .onHover { inside in
                                    if inside {
                                        NSCursor.resizeLeftRight.push()
                                    } else {
                                        NSCursor.pop()
                                    }
                                }
                                .gesture(
                                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                        .onChanged { value in
                                            let base = dragStartWidth ?? sidebarWidth
                                            if dragStartWidth == nil {
                                                dragStartWidth = base
                                            }
                                            sidebarWidth = min(max(base + value.translation.width, 160), 340)
                                        }
                                        .onEnded { _ in
                                            dragStartWidth = nil
                                        }
                                )
                        }

                    Group {
                        if let lemma = selected ?? words.first?.lemma {
                            WordDetailSheet(
                                lemma: lemma,
                                reloadToken: detailReloadToken,
                                onDeleteEntry: { _ in
                                    Task {
                                        await reload()
                                        detailReloadToken += 1
                                    }
                                },
                                onUnsaveWord: { confirmUnsaveLemma = lemma },
                                embedded: true
                            )
                            .id(lemma)
                        } else {
                            placeholder(L10n.string("vocab_empty"), systemImage: "bookmark")
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                #else
                List(words, id: \.lemma, selection: $selected) { word in
                    HStack {
                        Text(word.lemma)
                            .fontWeight(selected == word.lemma ? .bold : .regular)
                        Spacer()
                        CountBadge(count: word.count)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        selected = word.lemma
                        detailLemma = word.lemma
                    }
                }
                .listStyle(.inset)
                #endif
            }
        }
        #if os(iOS)
        .navigationTitle(L10n.string("nav_vocabulary_book"))
        .navigationBarTitleDisplayMode(.inline)
        #else
        .onReceive(NotificationCenter.default.publisher(for: .readerLibraryDidChange)) { _ in
            Task {
                await reload()
                detailReloadToken += 1
            }
        }
        #endif
        .sheet(
            isPresented: Binding(
                get: { detailLemma != nil },
                set: { if !$0 { detailLemma = nil } }
            )
        ) {
            if let lemma = detailLemma {
                WordDetailSheet(
                    lemma: lemma,
                    onDeleteEntry: { _ in
                        Task {
                            await reload()
                            if !words.contains(where: { $0.lemma == lemma }) {
                                detailLemma = nil
                            }
                        }
                    },
                    onUnsaveWord: { confirmUnsaveLemma = lemma }
                )
                #if os(macOS)
                .frame(minWidth: 440, minHeight: 540)
                #endif
            }
        }
        .confirmationDialog(
            L10n.string("vocab_unsave_confirm_title"),
            isPresented: Binding(
                get: { confirmUnsaveLemma != nil },
                set: { if !$0 { confirmUnsaveLemma = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(L10n.string("vocab_unsave_confirm_ok"), role: .destructive) {
                let target = confirmUnsaveLemma
                confirmUnsaveLemma = nil
                guard let target else { return }
                Task {
                    guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
                    let entries = (try? await engine.vocabEntries(lemma: target)) ?? []
                    for entry in entries {
                        _ = try? await engine.vocabRemoveEntry(entryId: entry.entryId)
                    }
                    detailLemma = nil
                    await reload()
                    detailReloadToken += 1
                }
            }
            Button(L10n.string("action_cancel"), role: .cancel) { confirmUnsaveLemma = nil }
        } message: {
            Text(L10n.string("vocab_unsave_confirm_body"))
        }
        .task { await reload() }
    }

    /// iOS 16 has no `ContentUnavailableView`, so the empty states are drawn by
    /// hand.
    private func placeholder(_ text: String, systemImage: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.body)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func reload() async {
        guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
        isAvailable = engine.vocabIsAvailable()
        words = (try? await engine.vocabList()) ?? []
        // Drop a stale selection once the word has no sources left.
        if let selected, !words.contains(where: { $0.lemma == selected }) {
            self.selected = words.first?.lemma
        }
        #if os(macOS)
        if self.selected == nil {
            self.selected = words.first?.lemma
        }
        #endif
    }
}

/// Numeric badge showing total saved sources for this word.
private struct CountBadge: View {
    let count: UInt32

    var body: some View {
        Text("\(count)")
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.14), in: Capsule())
            .foregroundStyle(Color.accentColor)
    }
}
