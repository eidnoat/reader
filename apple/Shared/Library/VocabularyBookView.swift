import SwiftUI
#if os(macOS)
import AppKit
#endif

private enum VocabFilterMode: String, CaseIterable {
    case all
    case learning
    case mastered

    var titleKey: String {
        switch self {
        case .all: return "vocab_status_all"
        case .learning: return "vocab_status_learning"
        case .mastered: return "vocab_status_mastered"
        }
    }
}

private enum VocabSortMode: String {
    case recent
    case alpha
}

/// Vocabulary book list: collected words plus the selected word's detail.
struct VocabularyBookView: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var words: [VocabWordDto] = []
    @State private var selected: String?
    @State private var detailLemma: String?
    @State private var detailReloadToken = 0
    /// Word waiting for a confirmation before every source is removed.
    @State private var confirmUnsaveLemma: String?
    @State private var isAvailable = true
    @State private var searchQuery = ""
    @State private var filterMode: VocabFilterMode = .all
    @State private var showSortPopover = false
    @AppStorage("vocab_sort_mode") private var sortModeRaw: String = VocabSortMode.recent.rawValue
    #if os(macOS)
    @AppStorage("mac_vocab_sidebar_width") private var sidebarWidth: Double = 250
    @State private var dragStartWidth: Double?
    #endif

    private var sortMode: VocabSortMode {
        VocabSortMode(rawValue: sortModeRaw) ?? .recent
    }

    private var displayedWords: [VocabWordDto] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = words.filter { word in
            let matchesQuery = q.isEmpty || word.lemma.lowercased().contains(q)
            let matchesFilter: Bool
            switch filterMode {
            case .all:
                matchesFilter = true
            case .learning:
                matchesFilter = word.masteredAt == nil
            case .mastered:
                matchesFilter = word.masteredAt != nil
            }
            return matchesQuery && matchesFilter
        }
        switch sortMode {
        case .recent:
            return filtered.sorted {
                if $0.lastCreatedAt != $1.lastCreatedAt {
                    return $0.lastCreatedAt > $1.lastCreatedAt
                }
                return $0.lemma.localizedCaseInsensitiveCompare($1.lemma) == .orderedAscending
            }
        case .alpha:
            return filtered.sorted {
                $0.lemma.localizedCaseInsensitiveCompare($1.lemma) == .orderedAscending
            }
        }
    }

    var body: some View {
        Group {
            if !isAvailable {
                placeholder(L10n.string("vocab_dict_unavailable_hint"), systemImage: "book.closed")
            } else if words.isEmpty {
                placeholder(L10n.string("vocab_empty"), systemImage: "bookmark")
            } else {
                #if os(macOS)
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        macControlsHeader
                        Divider()
                        if displayedWords.isEmpty {
                            placeholder(L10n.string("vocab_search_empty"), systemImage: "magnifyingglass")
                        } else {
                            List(displayedWords, id: \.lemma, selection: $selected) { word in
                                wordRow(word)
                                    .padding(.vertical, 2)
                                    .contentShape(Rectangle())
                                    .tag(word.lemma)
                            }
                            .listStyle(.sidebar)
                        }
                    }
                    .frame(width: min(max(sidebarWidth, 240), 380))

                    Divider()
                        .overlay {
                            Color.clear
                                .frame(width: 7)
                                .contentShape(Rectangle())
                                .onHover { inside in
                                    if inside {
                                        NSCursor.resizeLeftRight.set()
                                    } else {
                                        NSCursor.arrow.set()
                                    }
                                }
                                .onDisappear {
                                    NSCursor.arrow.set()
                                }
                                .gesture(
                                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                        .onChanged { value in
                                            let base = dragStartWidth ?? sidebarWidth
                                            if dragStartWidth == nil {
                                                dragStartWidth = base
                                            }
                                            sidebarWidth = min(max(base + value.translation.width, 240), 380)
                                        }
                                        .onEnded { _ in
                                            dragStartWidth = nil
                                        }
                                )
                        }

                    Group {
                        if let lemma = selected ?? displayedWords.first?.lemma {
                            WordDetailSheet(
                                lemma: lemma,
                                reloadToken: detailReloadToken,
                                onDeleteEntry: { _ in
                                    Task {
                                        await reload()
                                        detailReloadToken += 1
                                    }
                                },
                                onCollected: {
                                    Task { await reload() }
                                },
                                onUnsaveWord: { confirmUnsaveLemma = lemma },
                                embedded: true
                            )
                            .id(lemma)
                        } else {
                            placeholder(
                                L10n.string(displayedWords.isEmpty ? "vocab_search_empty" : "vocab_empty"),
                                systemImage: displayedWords.isEmpty ? "magnifyingglass" : "bookmark"
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                #else
                VStack(spacing: 0) {
                    iosFilterBar
                    Divider()
                    if displayedWords.isEmpty {
                        placeholder(L10n.string("vocab_search_empty"), systemImage: "magnifyingglass")
                    } else {
                        List(displayedWords, id: \.lemma, selection: $selected) { word in
                            wordRow(word)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selected = word.lemma
                                    detailLemma = word.lemma
                                }
                        }
                        .listStyle(.inset)
                    }
                }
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
        .onReceive(NotificationCenter.default.publisher(for: .readerVocabDidChange)) { notification in
            if (notification.object as? String) == "vocabBook" { return }
            Task {
                await reload()
                detailReloadToken += 1
            }
        }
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
                    onCollected: {
                        Task { await reload() }
                    },
                    onUnsaveWord: { confirmUnsaveLemma = lemma }
                )
                #if os(macOS)
                .frame(minWidth: 440, minHeight: 540)
                #else
                .presentationDragIndicator(.visible)
                .readerSheetAppearance(isDark: colorScheme == .dark, grouped: true)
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
                    let affectedBooks = Set(entries.map(\.bookId).filter { !$0.isEmpty })
                    for entry in entries {
                        _ = try? await engine.vocabRemoveEntry(entryId: entry.entryId)
                    }
                    for bookId in affectedBooks {
                        CloudSyncActions.triggerBookStateSync(bookId: bookId)
                    }
                    detailLemma = nil
                    NotificationCenter.default.post(name: .readerVocabDidChange, object: "vocabBook")
                    await reload()
                    detailReloadToken += 1
                }
            }
            Button(L10n.string("action_cancel"), role: .cancel) { confirmUnsaveLemma = nil }
        } message: {
            Text(L10n.string("vocab_unsave_confirm_body"))
        }
        .task { await reload() }
        .onChange(of: searchQuery) { _ in syncSelectionToDisplayed() }
        .onChange(of: filterMode) { _ in syncSelectionToDisplayed() }
        .onChange(of: sortModeRaw) { _ in syncSelectionToDisplayed() }
    }

    @ViewBuilder
    private func wordRow(_ word: VocabWordDto) -> some View {
        HStack(spacing: 6) {
            Text(word.lemma)
                .fontWeight(selected == word.lemma ? .semibold : .regular)
                .lineLimit(1)
            if word.masteredAt != nil {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.green)
                    .accessibilityLabel(L10n.string("vocab_status_mastered"))
            }
            Spacer(minLength: 4)
            CountBadge(count: word.count)
        }
        .contextMenu {
            let isMastered = word.masteredAt != nil
            Button {
                Task {
                    guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
                    if (try? await engine.vocabSetMastered(lemma: word.lemma, mastered: !isMastered)) == true {
                        CloudSyncActions.triggerVocabStatusSync()
                        NotificationCenter.default.post(name: .readerVocabDidChange, object: "vocabBook")
                        await reload()
                        detailReloadToken += 1
                    }
                }
            } label: {
                Label(
                    L10n.string(isMastered ? "vocab_unmark_mastered" : "vocab_mark_mastered"),
                    systemImage: isMastered ? "arrow.uturn.backward.circle" : "checkmark.circle"
                )
            }
            Divider()
            Button(role: .destructive) {
                confirmUnsaveLemma = word.lemma
            } label: {
                Label(L10n.string("vocab_unsave_word"), systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private var sortMenu: some View {
        #if os(macOS)
        Button {
            showSortPopover.toggle()
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .popover(isPresented: $showSortPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(
                    [(VocabSortMode.recent, "vocab_sort_recent_long"), (VocabSortMode.alpha, "vocab_sort_alpha_long")],
                    id: \.0.rawValue
                ) { mode, titleKey in
                    let isSelected = sortMode == mode
                    Button {
                        showSortPopover = false
                        sortModeRaw = mode.rawValue
                    } label: {
                        HStack(spacing: 12) {
                            Text(L10n.string(titleKey))
                                .font(.system(size: 13))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundColor(.accentColor)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(minWidth: 165, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(6)
        }
        .help(L10n.string(sortMode == .recent ? "vocab_sort_recent_tip" : "vocab_sort_alpha_tip"))
        #else
        Menu {
            Button {
                sortModeRaw = VocabSortMode.recent.rawValue
            } label: {
                if sortMode == .recent {
                    Label(L10n.string("vocab_sort_recent_long"), systemImage: "checkmark")
                } else {
                    Text(L10n.string("vocab_sort_recent_long"))
                }
            }
            Button {
                sortModeRaw = VocabSortMode.alpha.rawValue
            } label: {
                if sortMode == .alpha {
                    Label(L10n.string("vocab_sort_alpha_long"), systemImage: "checkmark")
                } else {
                    Text(L10n.string("vocab_sort_alpha_long"))
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        #endif
    }

    #if os(macOS)
    private var macControlsHeader: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                TextField(L10n.string("vocab_search_placeholder"), text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

            HStack(spacing: 6) {
                Picker("", selection: $filterMode) {
                    ForEach(VocabFilterMode.allCases, id: \.self) { mode in
                        Text(L10n.string(mode.titleKey)).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)

                sortMenu
            }
        }
        .padding(8)
    }
    #else
    private var iosFilterBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                TextField(L10n.string("vocab_search_placeholder"), text: $searchQuery)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            HStack(spacing: 8) {
                Picker("", selection: $filterMode) {
                    ForEach(VocabFilterMode.allCases, id: \.self) { mode in
                        Text(L10n.string(mode.titleKey)).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: .infinity)

                sortMenu
                    .frame(width: 32, height: 32)
                    .background(Color.secondary.opacity(0.12), in: Circle())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
    #endif

    private func syncSelectionToDisplayed() {
        let currentList = displayedWords
        if let selected, !currentList.contains(where: { $0.lemma == selected }) {
            self.selected = currentList.first?.lemma
        }
        #if os(macOS)
        if self.selected == nil {
            self.selected = currentList.first?.lemma
        }
        #endif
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
        syncSelectionToDisplayed()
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
