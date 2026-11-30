import AppKit
import SwiftUI

struct MacReaderToolbarModifier: ViewModifier {
    let book: BookSummaryDto
    let currentSectionTitle: String
    let currentTocIndex: Int
    @ObservedObject var vm: ReaderViewModel
    let isPdf: Bool
    let isTtsActive: Bool
    let isDarkPalette: Bool
    let fgColor: Color
    let showHeaderTitle: Bool
    let controlsVisible: Bool
    @Binding var showTocPopover: Bool
    @Binding var showAnnotationsPopover: Bool
    @Binding var showSearchPopover: Bool
    @Binding var showTts: Bool
    var onEditNote: (BookNoteDto) -> Void
    var onCopyExported: (String) -> Void
    var onStartTtsFromCurrentPage: (TtsUserSettings) -> Void

    private var isBookmarked: Bool {
        let sec = UInt32(max(0, isPdf ? vm.pdfPageIndex : vm.sectionIndex))
        return vm.notes.contains { $0.noteType == "bookmark" && $0.sectionIndex == sec && $0.locator == vm.currentLocator }
    }

    private func closeOtherPopovers(keeping: String) {
        if keeping != "toc" { showTocPopover = false }
        if keeping != "annotations" { showAnnotationsPopover = false }
        if keeping != "search" { showSearchPopover = false }
        if keeping != "tts" { showTts = false }
        if keeping != "settings" { vm.showSettings = false }
    }

    func body(content: Content) -> some View {
        content
            .navigationTitle("")
            .toolbarBackground(.hidden, for: .windowToolbar)
            .toolbar {
                // Leading buttons (right next to the 3 native traffic lights): Contents & Annotations
                ToolbarItemGroup(placement: .navigation) {
                    Button {
                        let next = !showTocPopover
                        closeOtherPopovers(keeping: "toc")
                        showTocPopover = next
                    } label: {
                        Image(systemName: "list.bullet")
                            .foregroundStyle(showTocPopover ? Color.accentColor : fgColor)
                    }
                    .help(L10n.string("reader_hud_toc"))
                    .opacity(controlsVisible ? 1 : 0)
                    .allowsHitTesting(controlsVisible)
                    .animation(.easeInOut(duration: 0.18), value: controlsVisible)
                    .popover(isPresented: $showTocPopover, arrowEdge: .bottom) {
                        MacReaderTocPopover(
                            vm: vm,
                            currentTocIndex: currentTocIndex,
                            isPdf: isPdf,
                            isDarkPalette: isDarkPalette,
                            onDismiss: { showTocPopover = false }
                        )
                    }

                    Button {
                        let next = !showAnnotationsPopover
                        closeOtherPopovers(keeping: "annotations")
                        showAnnotationsPopover = next
                    } label: {
                        Image(systemName: "note.text")
                            .foregroundStyle(showAnnotationsPopover ? Color.accentColor : fgColor)
                    }
                    .help(L10n.string("reader_hud_annotations"))
                    .opacity(controlsVisible ? 1 : 0)
                    .allowsHitTesting(controlsVisible)
                    .animation(.easeInOut(duration: 0.18), value: controlsVisible)
                    .popover(isPresented: $showAnnotationsPopover, arrowEdge: .bottom) {
                        MacReaderAnnotationsPopover(
                            vm: vm,
                            isPdf: isPdf,
                            isDarkPalette: isDarkPalette,
                            onEditNote: { note in
                                showAnnotationsPopover = false
                                onEditNote(note)
                            },
                            onCopyExported: onCopyExported,
                            onDismiss: { showAnnotationsPopover = false }
                        )
                    }
                }

                // Centered 2-line Book Title & Chapter Title directly on paper (always visible when header enabled)
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text(book.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(fgColor.opacity(controlsVisible ? 0.88 : 0.62))
                            .lineLimit(1)

                        if !currentSectionTitle.isEmpty {
                            Text(currentSectionTitle)
                                .font(.system(size: 10.5, weight: .regular))
                                .foregroundStyle(fgColor.opacity(controlsVisible ? 0.64 : 0.46))
                                .lineLimit(1)
                        }
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
                    .opacity(showHeaderTitle ? 1 : 0)
                    .allowsHitTesting(false)
                    .animation(.easeInOut(duration: 0.18), value: controlsVisible)
                    .animation(.easeInOut(duration: 0.14), value: showHeaderTitle)
                }

                // Trailing buttons: TTS, AA Appearance, Search, Bookmark (+ PDF Extract)
                ToolbarItemGroup(placement: .automatic) {
                    Button {
                        let next = !showTts
                        closeOtherPopovers(keeping: "tts")
                        showTts = next
                    } label: {
                        Image(systemName: isTtsActive ? "waveform" : "speaker.wave.2")
                            .foregroundStyle((isTtsActive || showTts) ? Color.accentColor : fgColor)
                    }
                    .help(L10n.string("reader_hud_tts"))
                    .opacity(controlsVisible ? 1 : 0)
                    .allowsHitTesting(controlsVisible)
                    .animation(.easeInOut(duration: 0.18), value: controlsVisible)
                    .popover(isPresented: $showTts, arrowEdge: .bottom) {
                        TtsPanelView(
                            bookId: book.bookId,
                            bookTitle: book.title,
                            section: isPdf ? vm.pdfPageIndex : vm.sectionIndex,
                            onStartFromCurrentPage: onStartTtsFromCurrentPage,
                            onDismiss: { showTts = false }
                        )
                        .frame(width: 440, height: 520)
                    }

                    Button {
                        let next = !vm.showSettings
                        closeOtherPopovers(keeping: "settings")
                        vm.showSettings = next
                    } label: {
                        Image(systemName: "textformat.size")
                            .foregroundStyle(vm.showSettings ? Color.accentColor : fgColor)
                    }
                    .help(L10n.string("reader_hud_settings"))
                    .opacity(controlsVisible ? 1 : 0)
                    .allowsHitTesting(controlsVisible)
                    .animation(.easeInOut(duration: 0.18), value: controlsVisible)
                    .popover(isPresented: $vm.showSettings, arrowEdge: .bottom) {
                        ViewSettingsEditor(
                            settings: vm.settings,
                            customFonts: vm.customFonts,
                            customTextures: vm.customTextures,
                            isGlobalDefaultMode: false,
                            isTablet: vm.isTablet,
                            hasBookOverride: vm.hasBookOverride,
                            isTxt: book.format.caseInsensitiveCompare("TXT") == .orderedSame,
                            isPdf: isPdf,
                            txtEncoding: vm.txtEncoding,
                            txtCustomRegex: vm.txtCustomRegex,
                            pdfFitWidth: vm.pdfFitWidth,
                            pdfKeepCoverSpread: vm.pdfKeepCoverSpread,
                            showInlineHeader: true,
                            onUpdateSettings: { vm.updateSettings($0) },
                            onResetToDefaults: { vm.resetToGlobalDefaults() },
                            onImportCustomAsset: { kind, url in vm.importCustomAsset(kind: kind, url: url) },
                            onDeleteCustomAsset: { vm.deleteCustomAsset($0) },
                            onTxtEncodingChange: { vm.setTxtEncoding($0) },
                            onTxtReindexRegex: { vm.reindexTxtWithRegex($0) },
                            onTogglePdfFitWidth: { vm.pdfFitWidth.toggle() },
                            onTogglePdfKeepCover: { vm.pdfKeepCoverSpread.toggle() },
                            onDismiss: { vm.showSettings = false }
                        )
                        .frame(width: 380, height: 520)
                        .toggleStyle(.switch)
                        .tint(.accentColor)
                    }

                    Button {
                        let next = !showSearchPopover
                        closeOtherPopovers(keeping: "search")
                        showSearchPopover = next
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(showSearchPopover ? Color.accentColor : fgColor)
                    }
                    .help(L10n.string("reader_hud_search"))
                    .opacity(controlsVisible ? 1 : 0)
                    .allowsHitTesting(controlsVisible)
                    .animation(.easeInOut(duration: 0.18), value: controlsVisible)
                    .popover(isPresented: $showSearchPopover, arrowEdge: .bottom) {
                        MacReaderSearchPopover(
                            vm: vm,
                            isPdf: isPdf,
                            isDarkPalette: isDarkPalette,
                            onDismiss: { showSearchPopover = false }
                        )
                    }

                    Button {
                        vm.toggleBookmark()
                    } label: {
                        Image(systemName: isBookmarked ? "bookmark.fill" : "bookmark")
                            .foregroundStyle(isBookmarked ? Color.orange : fgColor)
                    }
                    .help(L10n.string(isBookmarked ? "reader_hud_bookmark_remove" : "reader_hud_bookmark_add"))
                    .opacity(controlsVisible ? 1 : 0)
                    .allowsHitTesting(controlsVisible)
                    .animation(.easeInOut(duration: 0.18), value: controlsVisible)

                    if isPdf {
                        Button {
                            vm.extractCurrentPdfPageText()
                        } label: {
                            Image(systemName: "doc.text.viewfinder")
                                .foregroundStyle(fgColor)
                        }
                        .help(L10n.string("reader_hud_extract_text"))
                        .opacity(controlsVisible ? 1 : 0)
                        .allowsHitTesting(controlsVisible)
                        .animation(.easeInOut(duration: 0.18), value: controlsVisible)
                    }
                }
            }
    }
}

private struct MacReaderTocPopover: View {
    @ObservedObject var vm: ReaderViewModel
    let currentTocIndex: Int
    let isPdf: Bool
    let isDarkPalette: Bool
    var onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Text(L10n.string("reader_hud_toc"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)

            Divider()

            if vm.toc.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(L10n.string("toc_empty"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(vm.toc.enumerated()), id: \.offset) { idx, item in
                                let isCurrent = idx == currentTocIndex
                                Button {
                                    vm.jumpToTocItem(item)
                                    onDismiss()
                                } label: {
                                    HStack(spacing: 8) {
                                        Text(item.title)
                                            .font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
                                            .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                            .padding(.leading, CGFloat(Int(item.level) * 12))
                                        Spacer(minLength: 6)
                                        if let p = item.page {
                                            Text(isPdf ? "\(p + 1)" : "#\(p + 1)")
                                                .font(.caption2)
                                                .foregroundStyle(.tertiary)
                                                .monospacedDigit()
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(isCurrent ? Color.primary.opacity(0.09) : Color.clear)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(idx)
                            }
                        }
                        .padding(8)
                    }
                    .onAppear {
                        if currentTocIndex >= 0 && currentTocIndex < vm.toc.count {
                            proxy.scrollTo(currentTocIndex, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(width: 300, height: 520)
        .preferredColorScheme(isDarkPalette ? .dark : .light)
    }
}

private struct MacReaderAnnotationsPopover: View {
    @ObservedObject var vm: ReaderViewModel
    let isPdf: Bool
    let isDarkPalette: Bool
    var onEditNote: (BookNoteDto) -> Void
    var onCopyExported: (String) -> Void
    var onDismiss: () -> Void

    @State private var annotationFilter: String = "all"
    @State private var localToast: String? = nil

    private var highlightCount: Int {
        vm.notes.filter { $0.noteType != "bookmark" }.count
    }

    private var noteCount: Int {
        vm.notes.filter { ($0.noteText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) }.count
    }

    private var bookmarkCount: Int {
        vm.notes.filter { $0.noteType == "bookmark" }.count
    }

    private var filteredNotes: [BookNoteDto] {
        switch annotationFilter {
        case "highlights":
            return vm.notes.filter { $0.noteType != "bookmark" }
        case "notes":
            return vm.notes.filter { ($0.noteText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) }
        case "bookmarks":
            return vm.notes.filter { $0.noteType == "bookmark" }
        default:
            return vm.notes
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(L10n.string("reader_hud_annotations"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)

            Divider()

            HStack(spacing: 6) {
                Picker("", selection: $annotationFilter) {
                    Text(L10n.format("notes_filter_all_fmt", vm.notes.count)).tag("all")
                    Text(L10n.format("notes_filter_highlights_fmt", highlightCount)).tag("highlights")
                    Text(L10n.format("notes_filter_notes_fmt", noteCount)).tag("notes")
                    Text(L10n.format("notes_filter_bookmarks_fmt", bookmarkCount)).tag("bookmarks")
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)

                Spacer()

                Button {
                    if vm.notes.isEmpty {
                        localToast = L10n.string("notes_export_empty")
                    } else {
                        vm.exportNotesMarkdown()
                    }
                } label: {
                    Label(L10n.string("notes_export_markdown"), systemImage: "square.and.arrow.up")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(vm.notes.isEmpty ? Color.secondary : Color.accentColor)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if filteredNotes.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "highlighter")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(L10n.string("notes_empty_hint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(filteredNotes, id: \.noteId) { note in
                            MacAnnotationRow(
                                note: note,
                                sectionTitle: sectionTitle(for: note.sectionIndex),
                                onJump: {
                                    vm.jumpToNote(note)
                                    onDismiss()
                                },
                                onEdit: { onEditNote(note) },
                                onDelete: { vm.deleteNote(note) }
                            )
                        }
                    }
                    .padding(10)
                }
            }
        }
        .frame(width: 340, height: 520)
        .preferredColorScheme(isDarkPalette ? .dark : .light)
        .readerToast(message: $localToast, duration: 2.0, bottomPadding: 14)
        .sheet(item: Binding(
            get: { vm.exportedMarkdown.map { MacExportedMarkdownItem($0) } },
            set: { if $0 == nil { vm.exportedMarkdown = nil } }
        )) { wrap in
            NavigationStack {
                ScrollView {
                    Text(wrap.value)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
                .navigationTitle(L10n.string("notes_export_markdown"))
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L10n.string("selection_copy")) {
                            onCopyExported(wrap.value)
                            vm.exportedMarkdown = nil
                            localToast = L10n.string("notes_export_copied")
                        }
                    }
                    ToolbarItemGroup(placement: .confirmationAction) {
                        ShareLink(item: wrap.value) {
                            Image(systemName: "square.and.arrow.up")
                        }
                        Button(L10n.string("action_close")) {
                            vm.exportedMarkdown = nil
                        }
                    }
                }
            }
            .frame(minWidth: 460, minHeight: 500)
        }
    }

    private func sectionTitle(for sectionIndex: UInt32) -> String {
        if isPdf {
            return L10n.format("search_page_label_fmt", Int(sectionIndex) + 1)
        }
        return vm.toc.first(where: { $0.index == sectionIndex })?.title
            ?? L10n.format("search_section_label_fmt", Int(sectionIndex) + 1)
    }
}

private struct MacReaderSearchPopover: View {
    @ObservedObject var vm: ReaderViewModel
    let isPdf: Bool
    let isDarkPalette: Bool
    var onDismiss: () -> Void

    @FocusState private var searchFieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                TextField(
                    "",
                    text: Binding(
                        get: { vm.searchQuery },
                        set: { vm.runSearch($0) }
                    ),
                    prompt: Text(L10n.string("search_keyword_placeholder"))
                )
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($searchFieldFocused)

                if !vm.searchQuery.isEmpty {
                    Button {
                        vm.runSearch("")
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.primary.opacity(0.10), lineWidth: 0.5)
                    )
            )
            .padding(12)

            Divider()

            if vm.isSearching {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !vm.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && vm.searchResults.isEmpty {
                Text(L10n.string("search_no_results"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(vm.searchResults.enumerated()), id: \.offset) { _, hit in
                            Button {
                                vm.jumpToSearchHit(hit)
                                onDismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(sectionTitle(for: hit.sectionIndex))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Text(highlightedSnippet(hit.snippet, query: vm.searchQuery))
                                        .font(.caption)
                                        .foregroundStyle(.primary)
                                        .lineLimit(3)
                                        .multilineTextAlignment(.leading)
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(Color.primary.opacity(0.04))
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(10)
                }
            }
        }
        .frame(width: 340, height: 500)
        .preferredColorScheme(isDarkPalette ? .dark : .light)
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                searchFieldFocused = true
            }
        }
    }

    private func sectionTitle(for sectionIndex: UInt32) -> String {
        if isPdf {
            return L10n.format("search_page_label_fmt", Int(sectionIndex) + 1)
        }
        return vm.toc.first(where: { $0.index == sectionIndex })?.title
            ?? L10n.format("search_section_label_fmt", Int(sectionIndex) + 1)
    }

    private func highlightedSnippet(_ snippet: String, query: String) -> AttributedString {
        var attr = AttributedString(snippet)
        let ranges = findSearchMatchRanges(snippet, query: query)
        for r in ranges {
            if let low = AttributedString.Index(r.lowerBound, within: attr),
               let high = AttributedString.Index(r.upperBound, within: attr)
            {
                attr[low..<high].font = .caption.bold()
                attr[low..<high].backgroundColor = Color.accentColor.opacity(0.24)
            }
        }
        return attr
    }
}

private struct MacAnnotationRow: View {
    let note: BookNoteDto
    let sectionTitle: String
    var onJump: () -> Void
    var onEdit: () -> Void
    var onDelete: () -> Void

    @State private var isHovering = false

    var body: some View {
        let swatchColor = HIGHLIGHT_COLORS.first(where: { $0.id == note.color })?.color ?? Color(hex: "#FFD54F")
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if note.noteType == "bookmark" {
                    Image(systemName: "bookmark.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                } else if note.style == "underline" {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(swatchColor)
                        .frame(width: 14, height: 3)
                } else {
                    Circle()
                        .fill(swatchColor)
                        .frame(width: 9, height: 9)
                }

                Text(sectionTitle)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()

                if isHovering {
                    if note.noteType != "bookmark" {
                        Button(action: onEdit) {
                            Image(systemName: "pencil")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderless)
                        .help(L10n.string("action_edit"))
                    }
                    Button(role: .destructive, action: onDelete) {
                        Image(systemName: "trash")
                            .font(.caption2)
                    }
                    .buttonStyle(.borderless)
                    .help(L10n.string("action_delete"))
                }
            }

            if let quote = note.quoteText, !quote.isEmpty {
                Text(quote)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }

            if let body = note.noteText, !body.isEmpty {
                Text(body)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(isHovering ? 0.08 : 0.04))
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture(perform: onJump)
        .onHover { isHovering = $0 }
    }
}

struct MacReaderBottomScrubber: View {
    @ObservedObject var vm: ReaderViewModel
    let isPdf: Bool
    let isDarkPalette: Bool
    var onJumpFraction: (Double) -> Void
    var onPrevStep: () -> Void
    var onNextStep: () -> Void

    @State private var dragging = false
    @State private var dragFraction: Double = 0.0

    private var readoutText: String {
        if isPdf && vm.pdfPageCount > 0 {
            let p = Int((dragFraction * Double(vm.pdfPageCount - 1)).rounded()) + 1
            return "\(p) / \(vm.pdfPageCount)"
        }
        if vm.isExactPaginationReady && vm.pageTotal > 0 && !dragging {
            return "\(vm.pageCurrent) / \(vm.pageTotal) · \(Int((dragFraction * 100).rounded()))%"
        }
        return "\(Int((dragFraction * 100).rounded()))%"
    }

    var body: some View {
        VStack(spacing: 8) {
            if let snap = vm.undoSnapshot {
                HStack(spacing: 6) {
                    Button {
                        vm.undoLastJump()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.caption2.weight(.semibold))
                            Text(L10n.format("reader_return_undo_fmt", snap.label))
                                .font(.caption.weight(.medium))
                        }
                        .padding(.leading, 10)
                        .padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)

                    Button {
                        vm.dismissUndoJump()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.trailing, 8)
                    }
                    .buttonStyle(.plain)
                }
                .background(
                    Capsule(style: .continuous)
                        .fill(.regularMaterial)
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                        )
                )
                .shadow(color: Color.black.opacity(0.16), radius: 8, y: 2)
            }

            HStack(spacing: 10) {
                MacReaderToolbarIconButton(
                    systemName: "chevron.left",
                    isActive: false,
                    action: onPrevStep
                )
                .help(L10n.string(isPdf ? "reader_hud_prev_page" : "reader_hud_prev_chapter"))

                Slider(
                    value: $dragFraction,
                    in: 0.0...1.0,
                    onEditingChanged: { editing in
                        dragging = editing
                        if !editing {
                            onJumpFraction(dragFraction)
                        }
                    }
                )
                .controlSize(.small)

                Text(readoutText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .frame(minWidth: 44, alignment: .trailing)

                MacReaderToolbarIconButton(
                    systemName: "chevron.right",
                    isActive: false,
                    action: onNextStep
                )
                .help(L10n.string(isPdf ? "reader_hud_next_page" : "reader_hud_next_chapter"))
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
            .frame(maxWidth: 540)
            .background(
                Capsule(style: .continuous)
                    .fill(.regularMaterial)
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                    )
            )
            .shadow(color: Color.black.opacity(isDarkPalette ? 0.34 : 0.14), radius: 12, y: 4)
        }
        .preferredColorScheme(isDarkPalette ? .dark : .light)
        .onAppear {
            dragFraction = vm.overallFraction
        }
        .onChange(of: vm.overallFraction) { newVal in
            if !dragging { dragFraction = newVal }
        }
    }
}

private struct MacReaderToolbarIconButton: View {
    let systemName: String
    let isActive: Bool
    var activeColor: Color = .accentColor
    var action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15.5, weight: .medium))
                .foregroundStyle(isActive ? activeColor : Color.primary)
                .frame(width: 34, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            isActive
                                ? activeColor.opacity(0.14)
                                : (isHovering ? Color.primary.opacity(0.08) : Color.clear)
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

private struct MacExportedMarkdownItem: Identifiable {
    let value: String
    var id: String { value }
    init(_ value: String) { self.value = value }
}
