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

private func localizedHighlightColorName(_ colorId: String) -> String {
    switch colorId {
    case "yellow": return L10n.string("highlight_color_yellow")
    case "green": return L10n.string("highlight_color_green")
    case "blue": return L10n.string("highlight_color_blue")
    case "pink": return L10n.string("highlight_color_pink")
    case "purple": return L10n.string("highlight_color_purple")
    default: return colorId.capitalized
    }
}

#if os(macOS)
struct MacSelectionContextMenuView: View {
    let containerColor: Color
    let contentColor: Color
    var hasOverlappingHighlight: Bool = false
    var onHighlightColor: (_ colorId: String, _ style: String) -> Void
    var onAddNote: () -> Void
    var onReadFromHere: (() -> Void)? = nil
    var onCopy: () -> Void
    var onDeleteHighlight: () -> Void = {}

    @State private var hoveredId: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(HIGHLIGHT_COLORS, id: \.id) { item in
                menuRow(id: "color_\(item.id)", action: { onHighlightColor(item.id, "highlight") }) {
                    Circle()
                        .fill(item.color)
                        .frame(width: 11, height: 11)
                        .overlay(Circle().stroke(Color.primary.opacity(0.18), lineWidth: 0.6))
                        .frame(width: 16, alignment: .center)
                    Text(localizedHighlightColorName(item.id))
                        .font(.system(size: 13))
                    Spacer(minLength: 0)
                }
            }

            menuRow(id: "underline", action: { onHighlightColor("pink", "underline") }) {
                Image(systemName: "underline")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(hoveredId == "underline" ? .white : Color(red: 0.88, green: 0.24, blue: 0.26))
                    .frame(width: 16, alignment: .center)
                Text(L10n.string("selection_underline"))
                    .font(.system(size: 13))
                Spacer(minLength: 0)
            }

            Divider()
                .padding(.vertical, 3)
                .padding(.horizontal, 6)

            menuRow(id: "note", action: onAddNote) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 12))
                    .frame(width: 16, alignment: .center)
                Text(L10n.string("selection_add_note"))
                    .font(.system(size: 13))
                Spacer(minLength: 0)
            }

            if hasOverlappingHighlight {
                menuRow(id: "delete", isDestructive: true, action: onDeleteHighlight) {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                        .frame(width: 16, alignment: .center)
                    Text(L10n.string("selection_delete_highlight"))
                        .font(.system(size: 13))
                    Spacer(minLength: 0)
                }
            }

            Divider()
                .padding(.vertical, 3)
                .padding(.horizontal, 6)

            menuRow(id: "copy", action: onCopy) {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 12))
                    .frame(width: 16, alignment: .center)
                Text(L10n.string("selection_copy"))
                    .font(.system(size: 13))
                Spacer(minLength: 0)
            }

            if let onReadFromHere {
                menuRow(id: "tts", action: onReadFromHere) {
                    Image(systemName: "speaker.wave.2")
                        .font(.system(size: 12))
                        .frame(width: 16, alignment: .center)
                    Text(L10n.string("selection_read_from_here"))
                        .font(.system(size: 13))
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 5)
        .frame(width: 184)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.regularMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.primary.opacity(0.14), lineWidth: 0.75)
                )
                .shadow(color: Color.black.opacity(0.24), radius: 14, y: 6)
        )
    }

    @ViewBuilder
    private func menuRow<Content: View>(
        id: String,
        isDestructive: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> Content
    ) -> some View {
        let isHovered = hoveredId == id
        Button(action: action) {
            HStack(spacing: 8) {
                label()
            }
            .foregroundColor(
                isHovered ? .white : (isDestructive ? .red : .primary)
            )
            .padding(.horizontal, 8)
            .padding(.vertical, 4.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isHovered ? Color.accentColor : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in
            hoveredId = over ? id : (hoveredId == id ? nil : hoveredId)
        }
    }
}
#endif

struct SelectionActionPillView: View {
    private enum MenuMode {
        case bar
        case colors
        case expanded
    }

    let containerColor: Color
    let contentColor: Color
    var hasOverlappingHighlight: Bool = false
    var onHighlightColor: (_ colorId: String, _ style: String) -> Void
    var onAddNote: () -> Void
    var onReadFromHere: (() -> Void)? = nil
    var onCopy: () -> Void
    var onDeleteHighlight: () -> Void = {}
    var onDismiss: () -> Void

    @State private var menuMode: MenuMode = .bar

    var body: some View {
        Group {
            switch menuMode {
            case .bar:
                HStack(spacing: 0) {
                    pillTextButton(L10n.string("selection_highlight")) {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            menuMode = .colors
                        }
                    }
                    pillDivider
                    pillTextButton(L10n.string("selection_add_note"), action: onAddNote)
                    pillDivider
                    pillTextButton(L10n.string("selection_copy"), action: onCopy)
                    pillDivider
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            menuMode = .expanded
                        }
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(contentColor)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.string("selection_more"))
                }
                .background(
                    Capsule(style: .continuous)
                        .fill(containerColor)
                        .overlay(Capsule(style: .continuous).stroke(contentColor.opacity(0.12), lineWidth: 0.75))
                        .shadow(color: Color.black.opacity(0.18), radius: 12, y: 4)
                )

            case .colors:
                HStack(spacing: 10) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            menuMode = .bar
                        }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(contentColor.opacity(0.72))
                            .frame(width: 24, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    ForEach(HIGHLIGHT_COLORS, id: \.id) { item in
                        Button {
                            onHighlightColor(item.id, "highlight")
                        } label: {
                            Circle()
                                .fill(item.color)
                                .frame(width: 22, height: 22)
                                .overlay(Circle().stroke(contentColor.opacity(0.15), lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                    }

                    pillDivider

                    Button {
                        onHighlightColor("pink", "underline")
                    } label: {
                        Image(systemName: "underline")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(Color(red: 0.88, green: 0.24, blue: 0.26))
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.string("selection_underline"))

                    if hasOverlappingHighlight {
                        Button(role: .destructive, action: onDeleteHighlight) {
                            Image(systemName: "trash")
                                .font(.system(size: 14))
                                .foregroundColor(.red)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.string("selection_delete_highlight"))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Capsule(style: .continuous)
                        .fill(containerColor)
                        .overlay(Capsule(style: .continuous).stroke(contentColor.opacity(0.12), lineWidth: 0.75))
                        .shadow(color: Color.black.opacity(0.18), radius: 12, y: 4)
                )

            case .expanded:
                VStack(alignment: .leading, spacing: 0) {
                    expandedRow(icon: "highlighter", title: L10n.string("selection_highlight")) {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            menuMode = .colors
                        }
                    }
                    expandedRow(icon: "square.and.pencil", title: L10n.string("selection_add_note"), action: onAddNote)

                    Divider()
                        .padding(.horizontal, 14)

                    expandedRow(icon: "doc.on.doc", title: L10n.string("selection_copy"), action: onCopy)

                    if let onReadFromHere {
                        Divider()
                            .padding(.horizontal, 14)
                        expandedRow(icon: "speaker.wave.2", title: L10n.string("selection_read_from_here"), action: onReadFromHere)
                    }

                    if hasOverlappingHighlight {
                        Divider()
                            .padding(.horizontal, 14)
                        expandedRow(
                            icon: "trash",
                            title: L10n.string("selection_delete_highlight"),
                            isDestructive: true,
                            action: onDeleteHighlight
                        )
                    }
                }
                .padding(.vertical, 6)
                .frame(width: 204)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(containerColor)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(contentColor.opacity(0.12), lineWidth: 0.75)
                        )
                        .shadow(color: Color.black.opacity(0.20), radius: 16, y: 6)
                )
            }
        }
        .foregroundColor(contentColor)
    }

    private var pillDivider: some View {
        Rectangle()
            .fill(contentColor.opacity(0.14))
            .frame(width: 0.75, height: 18)
    }

    private func pillTextButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(contentColor)
                .padding(.horizontal, 13)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func expandedRow(
        icon: String,
        title: String,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15))
                    .frame(width: 20, alignment: .center)
                Text(title)
                    .font(.system(size: 15))
                Spacer(minLength: 0)
            }
            .foregroundColor(isDestructive ? .red : contentColor)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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

    private var selectedAccentColor: Color {
        HIGHLIGHT_COLORS.first(where: { $0.id == color })?.color ?? .yellow
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                if isPageNote {
                    TextField(
                        "",
                        text: $titleText,
                        prompt: Text(defaultTitle ?? L10n.string("note_editor_title_hint"))
                    )
                    .textFieldStyle(.plain)
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                    )
                } else if let q = existingNote?.quoteText ?? quote, !q.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(selectedAccentColor)
                            .frame(width: 3)
                        Text(q)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )
                }

                let hint = L10n.string(isPageNote ? "note_editor_page_note_hint" : "note_editor_hint")
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $noteText)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                    if noteText.isEmpty {
                        Text(hint)
                            .font(.body)
                            .foregroundColor(.secondary.opacity(0.6))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 14)
                            .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                        )
                )

                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(HIGHLIGHT_COLORS, id: \.id) { item in
                            Button {
                                color = item.id
                            } label: {
                                Circle()
                                    .fill(item.color)
                                    .frame(width: color == item.id ? 22 : 18, height: color == item.id ? 22 : 18)
                                    .overlay(
                                        Circle().stroke(Color.primary.opacity(color == item.id ? 0.78 : 0.0), lineWidth: 1.8)
                                    )
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Spacer(minLength: 4)

                    if !isPageNote {
                        Picker("", selection: $style) {
                            Text(L10n.string("note_editor_style_highlight")).tag("highlight")
                            Text(L10n.string("note_editor_style_underline")).tag("underline")
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(maxWidth: 180)
                    }

                    if let onDeleteExisting {
                        Button(role: .destructive, action: onDeleteExisting) {
                            Image(systemName: "trash")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(.red)
                                .frame(width: 28, height: 26)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color.red.opacity(0.10))
                                )
                        }
                        .buttonStyle(.plain)
                        .help(L10n.string("action_delete"))
                    }
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .navigationTitle(L10n.string(existingNote == nil ? "note_editor_new" : "note_editor_edit"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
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
        .frame(minWidth: 560, idealWidth: 640, minHeight: 480, idealHeight: 540)
        #else
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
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
