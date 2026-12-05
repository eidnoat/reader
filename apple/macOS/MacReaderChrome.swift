import AppKit
import SwiftUI

struct MacReaderTopBarOverlay: View {
    let book: BookSummaryDto
    let currentSectionTitle: String
    let currentTocIndex: Int
    @ObservedObject var vm: ReaderViewModel
    @ObservedObject var windowHolder: MacWindowHolder
    let isPdf: Bool
    let isTtsActive: Bool
    let isDarkPalette: Bool
    let topInset: CGFloat
    let fgColor: Color
    let showHeaderTitle: Bool
    let forceControlsVisible: Bool
    @Binding var showTocPopover: Bool
    @Binding var showAnnotationsPopover: Bool
    @Binding var showSearchPopover: Bool
    @Binding var showTts: Bool
    var pdfZoomScale: CGFloat = 1.0
    var onPdfZoomIn: () -> Void = {}
    var onPdfZoomOut: () -> Void = {}
    var onCloseWindow: () -> Void
    var onMiniaturizeWindow: () -> Void
    var onZoomWindow: () -> Void
    var onEditNote: (BookNoteDto) -> Void
    var onCopyExported: (String) -> Void
    var onStartTtsFromCurrentPage: (TtsUserSettings) -> Void
    var onLocateTtsReading: () -> Void
    var onUserNavigate: () -> Void

    private var isFullscreen: Bool {
        windowHolder.isFullscreen
    }

    private var isWindowKey: Bool {
        windowHolder.isWindowKey
    }

    private var controlsVisible: Bool {
        forceControlsVisible || windowHolder.isTopBarHovered
    }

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

    var body: some View {
        ZStack(alignment: .top) {
            MacTopHoverTrackingStrip(windowHolder: windowHolder)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)

            // Centered 2-line Book Title & Chapter Title directly on paper (always visible when header enabled)
            VStack(spacing: 1) {
                Text(book.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(fgColor.opacity(controlsVisible ? 0.86 : 0.60))
                    .lineLimit(1)

                if !currentSectionTitle.isEmpty {
                    Text(currentSectionTitle)
                        .font(.system(size: 9.5, weight: .regular))
                        .foregroundStyle(fgColor.opacity(controlsVisible ? 0.62 : 0.44))
                        .lineLimit(1)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 440)
            .padding(.top, 9)
            .opacity(showHeaderTitle ? 1 : 0)
            .allowsHitTesting(false)
            .animation(.easeInOut(duration: 0.16), value: controlsVisible)
            .animation(.easeInOut(duration: 0.14), value: showHeaderTitle)

            // Single unified compositingGroup for traffic lights + ALL leading/trailing controls so every
            // control aligns horizontally to the exact pixel and fades as one single texture on every frame.
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    if !isFullscreen {
                        MacTrafficLightButtons(
                            isWindowKey: isWindowKey,
                            isDarkPalette: isDarkPalette,
                            controlsVisible: controlsVisible,
                            onClose: onCloseWindow,
                            onMiniaturize: onMiniaturizeWindow,
                            onZoom: onZoomWindow
                        )
                        .padding(.trailing, 10)
                    }

                    MacReaderTopBarButton(
                        systemName: "list.bullet",
                        tint: showTocPopover ? Color.accentColor : fgColor,
                        isActive: showTocPopover,
                        controlsVisible: controlsVisible
                    ) {
                        let next = !showTocPopover
                        closeOtherPopovers(keeping: "toc")
                        showTocPopover = next
                    }
                    .help(L10n.string("reader_hud_toc"))
                    .popover(isPresented: $showTocPopover, arrowEdge: .bottom) {
                        MacReaderTocPopover(
                            vm: vm,
                            currentTocIndex: currentTocIndex,
                            isPdf: isPdf,
                            isDarkPalette: isDarkPalette,
                            onUserNavigate: onUserNavigate,
                            onDismiss: { showTocPopover = false }
                        )
                    }

                    MacReaderTopBarButton(
                        systemName: "note.text",
                        tint: showAnnotationsPopover ? Color.accentColor : fgColor,
                        isActive: showAnnotationsPopover,
                        controlsVisible: controlsVisible
                    ) {
                        let next = !showAnnotationsPopover
                        closeOtherPopovers(keeping: "annotations")
                        showAnnotationsPopover = next
                    }
                    .help(L10n.string("reader_hud_annotations"))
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
                            onUserNavigate: onUserNavigate,
                            onDismiss: { showAnnotationsPopover = false }
                        )
                    }
                }
                .padding(.leading, 14)

                // Dedicated non-overlapping center window drag & double-click zoom handle
                if !isFullscreen {
                    MacTitlebarDragArea()
                        .frame(minWidth: 16, maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Spacer(minLength: 16)
                }

                HStack(spacing: 6) {
                    if !isPdf {
                        MacReaderTopBarButton(
                            systemName: isTtsActive ? "waveform" : "speaker.wave.2",
                            tint: (isTtsActive || showTts) ? Color.accentColor : fgColor,
                            isActive: isTtsActive || showTts,
                            controlsVisible: controlsVisible
                        ) {
                            let next = !showTts
                            closeOtherPopovers(keeping: "tts")
                            showTts = next
                        }
                        .help(L10n.string("reader_hud_tts"))
                        .popover(isPresented: $showTts, arrowEdge: .bottom) {
                            TtsPanelView(
                                bookId: book.bookId,
                                bookTitle: book.title,
                                section: vm.sectionIndex,
                                onStartFromCurrentPage: onStartTtsFromCurrentPage,
                                onLocateReadingPosition: {
                                    showTts = false
                                    onLocateTtsReading()
                                },
                                onDismiss: { showTts = false }
                            )
                            .frame(width: 440, height: 520)
                        }
                    }

                    if isPdf {
                        MacReaderTopBarButton(
                            systemName: "square.and.pencil",
                            tint: fgColor,
                            isActive: false,
                            controlsVisible: controlsVisible
                        ) {
                            closeOtherPopovers(keeping: "")
                            vm.openPdfPageNoteEditor()
                        }
                        .help(L10n.string("reader_add_page_note"))

                        let minPdfZoom: CGFloat = 1.0
                        MacReaderTopBarButton(
                            systemName: "minus.magnifyingglass",
                            tint: fgColor,
                            isActive: false,
                            controlsVisible: controlsVisible
                        ) {
                            onPdfZoomOut()
                        }
                        .disabled(pdfZoomScale <= minPdfZoom + 0.01)
                        .opacity(pdfZoomScale <= minPdfZoom + 0.01 ? 0.45 : 1.0)
                        .help(L10n.string("reader_pdf_zoom_out"))

                        MacReaderTopBarButton(
                            systemName: "plus.magnifyingglass",
                            tint: fgColor,
                            isActive: false,
                            controlsVisible: controlsVisible
                        ) {
                            onPdfZoomIn()
                        }
                        .disabled(pdfZoomScale >= 3.99)
                        .opacity(pdfZoomScale >= 3.99 ? 0.45 : 1.0)
                        .help(L10n.string("reader_pdf_zoom_in"))

                        let hasCrop = !vm.activePdfCrop.isEmpty
                        MacReaderTopBarButton(
                            systemName: "crop",
                            tint: (hasCrop || vm.showPdfCropEditor) ? Color.accentColor : fgColor,
                            isActive: hasCrop || vm.showPdfCropEditor,
                            controlsVisible: controlsVisible
                        ) {
                            closeOtherPopovers(keeping: "crop")
                            vm.showPdfCropEditor = true
                        }
                        .help(L10n.string("reader_pdf_crop_title"))
                    }

                    MacReaderTopBarButton(
                        systemName: "textformat.size",
                        tint: vm.showSettings ? Color.accentColor : fgColor,
                        isActive: vm.showSettings,
                        controlsVisible: controlsVisible
                    ) {
                        let next = !vm.showSettings
                        closeOtherPopovers(keeping: "settings")
                        vm.showSettings = next
                    }
                    .help(L10n.string("reader_hud_settings"))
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

                    MacReaderTopBarButton(
                        systemName: "magnifyingglass",
                        tint: showSearchPopover ? Color.accentColor : fgColor,
                        isActive: showSearchPopover,
                        controlsVisible: controlsVisible
                    ) {
                        let next = !showSearchPopover
                        closeOtherPopovers(keeping: "search")
                        showSearchPopover = next
                    }
                    .help(L10n.string("reader_hud_search"))
                    .popover(isPresented: $showSearchPopover, arrowEdge: .bottom) {
                        MacReaderSearchPopover(
                            vm: vm,
                            isPdf: isPdf,
                            isDarkPalette: isDarkPalette,
                            onUserNavigate: onUserNavigate,
                            onDismiss: { showSearchPopover = false }
                        )
                    }

                    MacReaderTopBarButton(
                        systemName: isBookmarked ? "bookmark.fill" : "bookmark",
                        tint: isBookmarked ? Color.orange : fgColor,
                        isActive: isBookmarked,
                        controlsVisible: controlsVisible
                    ) {
                        vm.toggleBookmark()
                    }
                    .help(L10n.string(isBookmarked ? "reader_hud_bookmark_remove" : "reader_hud_bookmark_add"))
                }
                .padding(.trailing, 14)
            }
            .frame(height: 30)
            .padding(.top, 7)
            .compositingGroup()
            .opacity(controlsVisible ? 1 : 0)
            .allowsHitTesting(controlsVisible)
            .animation(.easeInOut(duration: 0.16), value: controlsVisible)
        }
        .frame(height: max(48, topInset), alignment: .top)
        .frame(maxWidth: .infinity, alignment: .top)
    }
}

private struct MacTrafficLightButtons: View {
    let isWindowKey: Bool
    let isDarkPalette: Bool
    let controlsVisible: Bool
    var onClose: () -> Void
    var onMiniaturize: () -> Void
    var onZoom: () -> Void

    @State private var isHoveringGroup = false

    private var showActiveColors: Bool {
        isWindowKey || isHoveringGroup
    }

    private var inactiveFill: Color {
        Color.primary.opacity(isDarkPalette ? 0.22 : 0.16)
    }

    private var inactiveStroke: Color {
        Color.primary.opacity(isDarkPalette ? 0.12 : 0.10)
    }

    var body: some View {
        HStack(spacing: 8) {
            MacTrafficLightDot(
                fill: showActiveColors ? Color(hex: "#FF5F57") : inactiveFill,
                stroke: showActiveColors ? Color(hex: "#E0443E") : inactiveStroke,
                glyphColor: Color(hex: "#4D0000").opacity(0.75),
                symbolName: "xmark",
                showGlyph: isHoveringGroup,
                action: onClose
            )
            MacTrafficLightDot(
                fill: showActiveColors ? Color(hex: "#FEBC2E") : inactiveFill,
                stroke: showActiveColors ? Color(hex: "#D89E24") : inactiveStroke,
                glyphColor: Color(hex: "#6B4200").opacity(0.75),
                symbolName: "minus",
                showGlyph: isHoveringGroup,
                action: onMiniaturize
            )
            MacTrafficLightDot(
                fill: showActiveColors ? Color(hex: "#28C840") : inactiveFill,
                stroke: showActiveColors ? Color(hex: "#1AAB29") : inactiveStroke,
                glyphColor: Color(hex: "#004D00").opacity(0.75),
                symbolName: "arrow.up.left.and.arrow.down.right",
                showGlyph: isHoveringGroup,
                action: onZoom
            )
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onHover { isHoveringGroup = $0 }
        .onChange(of: controlsVisible) { _, visible in
            if !visible {
                isHoveringGroup = false
            }
        }
    }
}

private struct MacTrafficLightDot: View {
    let fill: Color
    let stroke: Color
    let glyphColor: Color
    let symbolName: String
    let showGlyph: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(fill)
                    .overlay(
                        Circle()
                            .strokeBorder(stroke, lineWidth: 0.5)
                    )
                if showGlyph {
                    Image(systemName: symbolName)
                        .font(.system(size: symbolName == "arrow.up.left.and.arrow.down.right" ? 6.5 : 7.0, weight: .bold))
                        .foregroundStyle(glyphColor)
                }
            }
            .frame(width: 12, height: 12)
            .contentShape(Circle().inset(by: -2))
        }
        .buttonStyle(MacTrafficLightPressStyle())
    }
}

private struct MacTrafficLightPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .brightness(configuration.isPressed ? -0.14 : 0.0)
    }
}

private struct MacReaderTopBarButton: View {
    let systemName: String
    let tint: Color
    let isActive: Bool
    let controlsVisible: Bool
    var action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 32, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            isActive
                                ? tint.opacity(0.14)
                                : (isHovering ? Color.primary.opacity(0.08) : Color.clear)
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .onChange(of: controlsVisible) { _, visible in
            if !visible {
                isHovering = false
            }
        }
    }
}

private struct MacReaderTocPopover: View {
    @ObservedObject var vm: ReaderViewModel
    let currentTocIndex: Int
    let isPdf: Bool
    let isDarkPalette: Bool
    var onUserNavigate: () -> Void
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
                                    onUserNavigate()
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
    var onUserNavigate: () -> Void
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

                if isPdf {
                    Button {
                        onDismiss()
                        vm.openPdfPageNoteEditor()
                    } label: {
                        Label(L10n.string("reader_add_page_note"), systemImage: "square.and.pencil")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Color.accentColor)
                }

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
                                    onUserNavigate()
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
        let tocRefs = vm.toc.map { TocRef(index: Int($0.index), href: $0.href, page: $0.page.map { Int($0) }) }
        return resolveReaderSectionTitle(
            isPdf: isPdf,
            format: isPdf ? "PDF" : (vm.book?.format ?? "EPUB"),
            sectionIndex: sectionIndex,
            epubSpine: vm.epubSpine,
            toc: vm.toc,
            tocRefs: tocRefs
        )
    }
}

private struct MacReaderSearchPopover: View {
    @ObservedObject var vm: ReaderViewModel
    let isPdf: Bool
    let isDarkPalette: Bool
    var onUserNavigate: () -> Void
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
                                onUserNavigate()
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
        let tocRefs = vm.toc.map { TocRef(index: Int($0.index), href: $0.href, page: $0.page.map { Int($0) }) }
        return resolveReaderSectionTitle(
            isPdf: isPdf,
            format: isPdf ? "PDF" : (vm.book?.format ?? "EPUB"),
            sectionIndex: sectionIndex,
            epubSpine: vm.epubSpine,
            toc: vm.toc,
            tocRefs: tocRefs
        )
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

struct MacReaderUndoPill: View {
    let label: String
    let isDarkPalette: Bool
    var onUndo: () -> Void
    var onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onUndo) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.caption2.weight(.semibold))
                    Text(L10n.format("reader_return_undo_fmt", label))
                        .font(.caption.weight(.medium))
                }
                .padding(.leading, 10)
                .padding(.vertical, 6)
            }
            .buttonStyle(.plain)

            Button(action: onDismiss) {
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
        .shadow(color: Color.black.opacity(isDarkPalette ? 0.30 : 0.14), radius: 8, y: 2)
        .preferredColorScheme(isDarkPalette ? .dark : .light)
    }
}

private struct MacExportedMarkdownItem: Identifiable {
    let value: String
    var id: String { value }
    init(_ value: String) { self.value = value }
}
