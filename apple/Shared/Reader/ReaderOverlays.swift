import SwiftUI

let HIGHLIGHT_COLORS: [(id: String, color: Color)] = [
    ("yellow", Color(hex: "#FFD54F")),
    ("green", Color(hex: "#81C784")),
    ("blue", Color(hex: "#64B5F6")),
    ("pink", Color(hex: "#F06292")),
    ("purple", Color(hex: "#BA68C8")),
]

struct ReaderTocSheet: View {
    let toc: [TocItemDto]
    let currentTocIndex: Int
    let isPdf: Bool
    var onSelect: (TocItemDto) -> Void
    var onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                if toc.isEmpty {
                    Text(L10n.string("toc_empty"))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        List {
                            ForEach(Array(toc.enumerated()), id: \.offset) { idx, item in
                                let isCurrent = idx == currentTocIndex
                                Button {
                                    onSelect(item)
                                } label: {
                                    HStack {
                                        Text(item.title)
                                            .font(.subheadline.weight(isCurrent ? .bold : .regular))
                                            .lineLimit(1)
                                            .padding(.leading, CGFloat(Int(item.level) * 14))
                                        Spacer()
                                        if let p = item.page {
                                            Text(isPdf ? "p.\(p + 1)" : "#\(p + 1)")
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(idx)
                            }
                        }
                        .onAppear {
                            if currentTocIndex >= 0 && currentTocIndex < toc.count {
                                proxy.scrollTo(currentTocIndex, anchor: .center)
                            }
                        }
                    }
                }
            }
            .navigationTitle(L10n.format("toc_title_count_fmt", toc.count))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("action_close"), action: onDismiss)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 500)
        #endif
    }
}

func resolveReaderSectionTitle(
    isPdf: Bool,
    format: String,
    sectionIndex: UInt32,
    epubSpine: [String],
    toc: [TocItemDto],
    tocRefs: [TocRef]
) -> String {
    let secIdx = Int(sectionIndex)
    let matchedIdx = findCurrentTocIndex(
        format: isPdf ? "PDF" : format,
        sectionIndex: secIdx,
        pdfPageIndex: secIdx,
        epubSpine: epubSpine,
        toc: tocRefs
    )
    let matchedTitle: String? = (matchedIdx >= 0 && matchedIdx < toc.count) ? toc[matchedIdx].title : nil
    if isPdf {
        let pageLabel = L10n.format("search_page_label_fmt", secIdx + 1)
        return formatPdfSectionTitle(pageLabel: pageLabel, chapterTitle: matchedTitle)
    }
    let trimmed = matchedTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !trimmed.isEmpty {
        return trimmed
    }
    return L10n.format("search_section_label_fmt", secIdx + 1)
}

struct ReaderSearchSheet: View {
    let query: String
    let results: [SearchHitDto]
    let isSearching: Bool
    let isPdf: Bool
    let toc: [TocItemDto]
    var format: String = "EPUB"
    var epubSpine: [String] = []
    var onQueryChange: (String) -> Void
    var onSelectHit: (SearchHitDto) -> Void
    var onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                    TextField(
                        L10n.string("search_keyword_placeholder"),
                        text: Binding(get: { query }, set: onQueryChange)
                    )
                    .textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button {
                            onQueryChange("")
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
                .padding(.horizontal, 16)
                .padding(.top, 8)

                if isSearching {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && results.isEmpty {
                    Text(L10n.string("search_no_results"))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        let tocRefs = toc.map { TocRef(index: Int($0.index), href: $0.href, page: $0.page.map { Int($0) }) }
                        let effectiveFormat = isPdf ? "PDF" : format
                        ForEach(Array(results.enumerated()), id: \.offset) { _, hit in
                            let secTitle = resolveReaderSectionTitle(
                                isPdf: isPdf,
                                format: effectiveFormat,
                                sectionIndex: hit.sectionIndex,
                                epubSpine: epubSpine,
                                toc: toc,
                                tocRefs: tocRefs
                            )

                            Button {
                                onSelectHit(hit)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(secTitle)
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(.secondary)
                                    Text(highlightedSnippet(hit.snippet, query: query))
                                        .font(.footnote)
                                        .lineLimit(3)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle(L10n.string("search_in_book_title"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("action_close"), action: onDismiss)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #endif
    }

    private func highlightedSnippet(_ snippet: String, query: String) -> AttributedString {
        var attr = AttributedString(snippet)
        let ranges = findSearchMatchRanges(snippet, query: query)
        for r in ranges {
            if let low = AttributedString.Index(r.lowerBound, within: attr),
               let high = AttributedString.Index(r.upperBound, within: attr)
            {
                attr[low..<high].font = .footnote.bold()
                attr[low..<high].backgroundColor = Color.primary.opacity(0.16)
            }
        }
        return attr
    }
}

struct ReaderNotesSheet: View {
    let notes: [BookNoteDto]
    let toc: [TocItemDto]
    let isPdf: Bool
    var format: String = "EPUB"
    var epubSpine: [String] = []
    @Binding var exportedMarkdown: String?
    var onJump: (BookNoteDto) -> Void
    var onEdit: (BookNoteDto) -> Void = { _ in }
    var onDelete: (BookNoteDto) -> Void
    var onAddPageNote: (() -> Void)? = nil
    var onExportMarkdown: () -> Void
    var onCopyExported: (String) -> Void = { _ in }
    var onDismiss: () -> Void

    @State private var filterTab: String = "all"
    @State private var localToast: String? = nil

    private var highlightCount: Int {
        notes.filter { $0.noteType != "bookmark" }.count
    }

    private var noteCount: Int {
        notes.filter { ($0.noteText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) }.count
    }

    private var bookmarkCount: Int {
        notes.filter { $0.noteType == "bookmark" }.count
    }

    private var filteredNotes: [BookNoteDto] {
        switch filterTab {
        case "highlights":
            return notes.filter { $0.noteType != "bookmark" }
        case "notes":
            return notes.filter { ($0.noteText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) }
        case "bookmarks":
            return notes.filter { $0.noteType == "bookmark" }
        default:
            return notes
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $filterTab) {
                    Text(L10n.format("notes_filter_all_fmt", notes.count)).tag("all")
                    Text(L10n.format("notes_filter_highlights_fmt", highlightCount)).tag("highlights")
                    Text(L10n.format("notes_filter_notes_fmt", noteCount)).tag("notes")
                    Text(L10n.format("notes_filter_bookmarks_fmt", bookmarkCount)).tag("bookmarks")
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                if isPdf, let onAddPageNote {
                    Button(action: onAddPageNote) {
                        Label(L10n.string("reader_add_page_note"), systemImage: "square.and.pencil")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                }

                if filteredNotes.isEmpty {
                    VStack(spacing: 12) {
                        Text(L10n.string("notes_empty_hint"))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        let tocRefs = toc.map { TocRef(index: Int($0.index), href: $0.href, page: $0.page.map { Int($0) }) }
                        let effectiveFormat = isPdf ? "PDF" : format
                        ForEach(filteredNotes, id: \.noteId) { note in
                            let secTitle = resolveReaderSectionTitle(
                                isPdf: isPdf,
                                format: effectiveFormat,
                                sectionIndex: note.sectionIndex,
                                epubSpine: epubSpine,
                                toc: toc,
                                tocRefs: tocRefs
                            )
                            let swatchColor = HIGHLIGHT_COLORS.first(where: { $0.id == note.color })?.color ?? Color(hex: "#FFD54F")

                            HStack(alignment: .top, spacing: 8) {
                                Button {
                                    onJump(note)
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            if note.noteType == "bookmark" {
                                                Image(systemName: "bookmark.fill")
                                                    .font(.caption2)
                                                    .foregroundColor(.secondary)
                                            } else if note.style == "underline" {
                                                RoundedRectangle(cornerRadius: 1.5)
                                                    .fill(swatchColor)
                                                    .frame(width: 14, height: 3)
                                            } else {
                                                Circle()
                                                    .fill(swatchColor)
                                                    .frame(width: 10, height: 10)
                                            }
                                            let headerText: String = {
                                                if note.noteType == "bookmark" {
                                                    return L10n.format("notes_bookmark_prefix_fmt", secTitle)
                                                }
                                                if note.locator.hasPrefix("page:") {
                                                    return "\(L10n.string("note_type_label")) · \(secTitle)"
                                                }
                                                let kind = L10n.string(
                                                    note.style == "underline" ? "note_editor_style_underline" : "note_editor_style_highlight"
                                                )
                                                return "\(kind) · \(secTitle)"
                                            }()
                                            Text(headerText)
                                                .font(.caption.weight(.semibold))
                                                .foregroundColor(.secondary)
                                                .lineLimit(1)
                                        }

                                        if let quote = note.quoteText, !quote.isEmpty {
                                            Text(quote)
                                                .font(.footnote)
                                                .lineLimit(2)
                                        }
                                        if let body = note.noteText, !body.isEmpty {
                                            Text(L10n.format("notes_body_prefix_fmt", body))
                                                .font(.footnote.weight(.medium))
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if note.noteType != "bookmark" {
                                    Button {
                                        onEdit(note)
                                    } label: {
                                        Image(systemName: "pencil")
                                            .font(.caption)
                                    }
                                    .buttonStyle(.borderless)
                                    .help(L10n.string("action_edit"))
                                }

                                Button(role: .destructive) {
                                    onDelete(note)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.caption)
                                }
                                .buttonStyle(.borderless)
                                .help(L10n.string("action_delete"))
                            }
                        }
                    }
                }
            }
            .navigationTitle(L10n.format("notes_title_count_fmt", notes.count))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.string("notes_export_markdown")) {
                        if notes.isEmpty {
                            localToast = L10n.string("notes_export_empty")
                        } else {
                            onExportMarkdown()
                        }
                    }
                    .foregroundStyle(notes.isEmpty ? Color.secondary : Color.accentColor)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("action_close"), action: onDismiss)
                }
            }
        }
        .readerToast(message: $localToast, duration: 2.2, bottomPadding: 18)
        .sheet(item: Binding(
            get: { exportedMarkdown.map { ExportedNotesSheetItem($0) } },
            set: { if $0 == nil { exportedMarkdown = nil } }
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
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L10n.string("selection_copy")) {
                            onCopyExported(wrap.value)
                            exportedMarkdown = nil
                            localToast = L10n.string("notes_export_copied")
                        }
                    }
                    ToolbarItemGroup(placement: .confirmationAction) {
                        ShareLink(item: wrap.value) {
                            Image(systemName: "square.and.arrow.up")
                        }
                        Button(L10n.string("action_close")) {
                            exportedMarkdown = nil
                        }
                    }
                }
            }
            #if os(macOS)
            .frame(minWidth: 460, minHeight: 500)
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 500)
        #endif
    }
}

private struct ExportedNotesSheetItem: Identifiable {
    let value: String
    var id: String { value }
    init(_ value: String) { self.value = value }
}

struct SelectionActionPillView: View {
    let containerColor: Color
    let contentColor: Color
    var hasOverlappingHighlight: Bool = false
    var onHighlightColor: (_ colorId: String, _ style: String) -> Void
    var onAddNote: () -> Void
    var onReadFromHere: (() -> Void)? = nil
    var onCopy: () -> Void
    var onDeleteHighlight: () -> Void = {}
    var onDismiss: () -> Void

    @State private var underlineMode = false

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                ForEach(HIGHLIGHT_COLORS, id: \.id) { item in
                    Button {
                        onHighlightColor(item.id, underlineMode ? "underline" : "highlight")
                    } label: {
                        Circle()
                            .fill(item.color)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    underlineMode.toggle()
                } label: {
                    Text(L10n.string("selection_underline"))
                        .font(.caption.weight(underlineMode ? .bold : .regular))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(underlineMode ? contentColor.opacity(0.16) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 14) {
                if let onReadFromHere {
                    Button(action: onReadFromHere) {
                        Image(systemName: "speaker.wave.2")
                    }
                    .buttonStyle(.plain)
                    .help(L10n.string("selection_read_from_here"))
                }

                Button(action: onAddNote) {
                    Image(systemName: "square.and.pencil")
                }
                .buttonStyle(.plain)
                .help(L10n.string("selection_add_note"))

                Button(action: onCopy) {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.plain)
                .help(L10n.string("selection_copy"))

                if hasOverlappingHighlight {
                    Button(role: .destructive, action: onDeleteHighlight) {
                        Image(systemName: "trash")
                            .foregroundColor(.red)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.string("selection_delete_highlight"))
                }

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .help(L10n.string("selection_clear"))
            }
        }
        .foregroundColor(contentColor)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(containerColor)
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(contentColor.opacity(0.16), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.22), radius: 8, y: 3)
        )
    }
}

struct NoteEditorSheet: View {
    let quote: String?
    let existingNote: BookNoteDto?
    var isPageNote: Bool = false
    var defaultTitle: String? = nil
    var onSave: (_ title: String?, _ color: String, _ style: String, _ noteText: String?) -> Void
    var onDeleteExisting: (() -> Void)? = nil
    var onDismiss: () -> Void

    @State private var titleText: String = ""
    @State private var noteText: String = ""
    @State private var color: String = "yellow"
    @State private var style: String = "highlight"

    private var selectedHighlightColor: Color {
        HIGHLIGHT_COLORS.first(where: { $0.id == color })?.color ?? Color(hex: "#FFD54F")
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                if isPageNote {
                    let titlePrompt = defaultTitle ?? L10n.string("note_editor_title_hint")
                    #if os(macOS)
                    TextField("", text: $titleText, prompt: Text(titlePrompt))
                        .textFieldStyle(.roundedBorder)
                    #else
                    TextField(titlePrompt, text: $titleText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.primary.opacity(0.04))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                        )
                    #endif
                } else if let q = existingNote?.quoteText ?? quote, !q.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(selectedHighlightColor)
                            .frame(width: 3)
                        ScrollView {
                            Text(q)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(minHeight: 40, maxHeight: 120)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.primary.opacity(0.04))
                    )
                }

                let hint = L10n.string(isPageNote ? "note_editor_page_note_hint" : "note_editor_hint")
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $noteText)
                        .scrollContentBackground(.hidden)
                        .font(.body)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 6)
                    if noteText.isEmpty {
                        Text(hint)
                            .font(.body)
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 14)
                            .allowsHitTesting(false)
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.primary.opacity(0.035))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.primary.opacity(0.14), lineWidth: 1)
                )
                #if os(macOS)
                .frame(maxWidth: .infinity, minHeight: 240, maxHeight: .infinity)
                #else
                .frame(maxWidth: .infinity, minHeight: 160, maxHeight: .infinity)
                #endif

                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(HIGHLIGHT_COLORS, id: \.id) { item in
                            Button {
                                color = item.id
                            } label: {
                                Circle()
                                    .fill(item.color)
                                    .frame(width: color == item.id ? 24 : 20, height: color == item.id ? 24 : 20)
                                    .overlay(
                                        Circle().stroke(Color.primary.opacity(color == item.id ? 0.8 : 0.0), lineWidth: 2)
                                    )
                                    .frame(width: 26, height: 26)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Spacer(minLength: 8)

                    if !isPageNote {
                        Picker("", selection: $style) {
                            Text(L10n.string("note_editor_style_highlight")).tag("highlight")
                            Text(L10n.string("note_editor_style_underline")).tag("underline")
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        #if os(macOS)
                        .controlSize(.small)
                        #endif
                        .fixedSize()
                    }
                }
                .padding(.top, 2)

                #if os(iOS)
                if let onDeleteExisting {
                    Button(role: .destructive, action: onDeleteExisting) {
                        Label(L10n.string("action_delete"), systemImage: "trash")
                            .font(.subheadline)
                            .frame(maxWidth: .infinity)
                    }
                    .padding(.top, 2)
                }
                #endif
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .navigationTitle(L10n.string(existingNote == nil ? "note_editor_new" : "note_editor_edit"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if os(macOS)
                if let onDeleteExisting {
                    ToolbarItem(placement: .destructiveAction) {
                        Button(L10n.string("action_delete"), role: .destructive, action: onDeleteExisting)
                    }
                }
                #endif
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.string("action_cancel"), action: onDismiss)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("action_save")) {
                        onSave(isPageNote ? titleText : nil, color, style, noteText)
                    }
                }
            }
            .onAppear {
                if isPageNote {
                    titleText = existingNote?.quoteText ?? ""
                }
                noteText = existingNote?.noteText ?? ""
                color = existingNote?.color ?? "yellow"
                style = existingNote?.style ?? "highlight"
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 460, idealHeight: 500)
        #else
        .presentationDetents([.large])
        #endif
    }
}

struct InlineFootnotePopoverView: View {
    let popup: FootnotePopupState
    let viewportSize: CGSize
    let containerColor: Color
    let contentColor: Color
    var onDismiss: () -> Void

    private var cleanTitle: String {
        let trimmed = popup.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return L10n.string("footnote_default_title") }
        if trimmed.hasPrefix("#") { return "\(L10n.string("footnote_default_title")) \(trimmed)" }
        return trimmed
    }

    var body: some View {
        let cardWidth: CGFloat = min(330, max(220, viewportSize.width - 28))
        let anchorX = CGFloat(min(1, max(0, popup.anchorX))) * max(1, viewportSize.width)
        let topY = CGFloat(min(1, max(0, popup.anchorTopY))) * max(1, viewportSize.height)
        let bottomY = CGFloat(min(1, max(0, popup.anchorBottomY))) * max(1, viewportSize.height)
        let x = min(max(14, anchorX - cardWidth / 2), max(14, viewportSize.width - cardWidth - 14))
        let showBelow = bottomY + 210 <= viewportSize.height - 14 || topY < 160
        let y = showBelow ? min(max(14, bottomY + 10), max(14, viewportSize.height - 200)) : max(14, topY - 190)

        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.01)
                .ignoresSafeArea()
                .onTapGesture(perform: onDismiss)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(cleanTitle)
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                    Spacer()
                    Button(L10n.string("action_close"), action: onDismiss)
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.plain)
                }
                Divider()
                ScrollView {
                    Text(popup.body)
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 200)
            }
            .foregroundColor(contentColor)
            .padding(14)
            .frame(width: cardWidth)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(containerColor)
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(contentColor.opacity(0.16), lineWidth: 1))
                    .shadow(color: Color.black.opacity(0.24), radius: 10, y: 4)
            )
            .offset(x: x, y: y)
        }
    }
}

struct EpubImageLightboxSheet: View {
    let imageUrl: String
    let bookId: String
    var onDismiss: () -> Void

    @State private var image: Image?
    @State private var scale: CGFloat = 1.0

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.opacity(0.94).ignoresSafeArea()
                .onTapGesture(perform: onDismiss)

            if let image {
                image
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .gesture(
                        MagnificationGesture().onChanged { val in
                            scale = min(4.0, max(1.0, val))
                        }
                    )
            } else {
                ProgressView()
                    .tint(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title2)
                    .foregroundColor(.white)
                    .padding(18)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.string("image_lightbox_close"))
        }
        .task(id: imageUrl) {
            guard let url = URL(string: imageUrl) else { return }
            let prefix = "/book/\(bookId)/epub/"
            if url.path.hasPrefix(prefix) {
                let rawHref = String(url.path.dropFirst(prefix.count))
                let decoded = rawHref.removingPercentEncoding ?? rawHref
                if let res = try? await ReaderEngineHolder.shared.engine().readEpubResource(bookId: bookId, href: decoded) {
                    image = decodePlatformImage(data: res.bytes)
                }
            }
        }
    }
}
