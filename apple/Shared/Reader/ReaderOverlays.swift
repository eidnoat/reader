import SwiftUI
#if os(macOS)
import AppKit
import ObjectiveC
#endif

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

private enum SelectionMenuMode: Equatable {
    case capsule
    case colors
    case expanded
}

struct SelectionActionPillView: View {
    let containerColor: Color
    let contentColor: Color
    var hasOverlappingHighlight: Bool = false
    var onHighlightColor: (_ colorId: String, _ style: String) -> Void
    var onAddNote: () -> Void
    var onSearch: () -> Void = {}
    var onReadFromHere: (() -> Void)? = nil
    var onCopy: () -> Void
    var onDeleteHighlight: () -> Void = {}
    var onDismiss: () -> Void = {}

    @State private var menuMode: SelectionMenuMode = .capsule
    @State private var underlineMode = false

    private var surfaceFill: Color {
        containerColor.opacity(0.62)
    }

    var body: some View {
        Group {
            switch menuMode {
            case .capsule:
                capsuleBar
            case .colors:
                colorSwatchBar
            case .expanded:
                expandedCard
            }
        }
        .foregroundColor(contentColor)
        .animation(.easeOut(duration: 0.16), value: menuMode)
    }

    @ViewBuilder
    private var capsuleBar: some View {
        HStack(spacing: 0) {
            capsuleButton(title: L10n.string("selection_highlight")) {
                menuMode = .colors
            }
            capsuleDivider
            capsuleButton(title: L10n.string("selection_add_note"), action: onAddNote)
            capsuleDivider
            capsuleButton(title: L10n.string("reader_hud_search"), action: onSearch)
            capsuleDivider
            capsuleButton(title: L10n.string("selection_copy"), action: onCopy)
            capsuleDivider
            Button {
                menuMode = .expanded
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 30, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.string("selection_more"))
        }
        .padding(.horizontal, 4)
        .background(
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(Capsule(style: .continuous).fill(surfaceFill))
                .overlay(Capsule(style: .continuous).stroke(contentColor.opacity(0.15), lineWidth: 0.75))
                .shadow(color: Color.black.opacity(0.20), radius: 10, y: 4)
        )
    }

    @ViewBuilder
    private var colorSwatchBar: some View {
        HStack(spacing: 8) {
            Button {
                menuMode = .capsule
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 26, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.string("selection_back"))

            capsuleDivider

            ForEach(HIGHLIGHT_COLORS, id: \.id) { item in
                Button {
                    onHighlightColor(item.id, underlineMode ? "underline" : "highlight")
                } label: {
                    VStack(spacing: 2) {
                        Circle()
                            .fill(item.color)
                            .frame(width: 22, height: 22)
                            .overlay(
                                Circle()
                                    .stroke(contentColor.opacity(0.20), lineWidth: 0.75)
                            )
                        if underlineMode {
                            Capsule()
                                .fill(item.color)
                                .frame(width: 14, height: 2.5)
                        }
                    }
                    .frame(height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            capsuleDivider

            Button {
                underlineMode.toggle()
            } label: {
                Image(systemName: "underline")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 30, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(underlineMode ? contentColor.opacity(0.16) : Color.clear)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.string("selection_underline"))

            if hasOverlappingHighlight {
                Button(role: .destructive, action: onDeleteHighlight) {
                    Image(systemName: "trash")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.red)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.string("selection_delete_highlight"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(Capsule(style: .continuous).fill(surfaceFill))
                .overlay(Capsule(style: .continuous).stroke(contentColor.opacity(0.15), lineWidth: 0.75))
                .shadow(color: Color.black.opacity(0.20), radius: 10, y: 4)
        )
    }

    @ViewBuilder
    private var expandedCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            expandedRow(
                title: L10n.string("selection_highlight"),
                systemImage: "highlighter"
            ) {
                menuMode = .colors
            }
            rowDivider
            expandedRow(
                title: L10n.string("selection_add_note"),
                systemImage: "square.and.pencil",
                action: onAddNote
            )
            if hasOverlappingHighlight {
                rowDivider
                expandedRow(
                    title: L10n.string("selection_delete_highlight"),
                    systemImage: "trash",
                    tint: .red,
                    action: onDeleteHighlight
                )
            }

            Rectangle()
                .fill(contentColor.opacity(0.10))
                .frame(height: 6)

            expandedRow(
                title: L10n.string("selection_copy"),
                systemImage: "doc.on.doc",
                action: onCopy
            )
            rowDivider
            expandedRow(
                title: L10n.string("reader_hud_search"),
                systemImage: "magnifyingglass",
                action: onSearch
            )
            if let onReadFromHere {
                rowDivider
                expandedRow(
                    title: L10n.string("selection_read_from_here"),
                    systemImage: "speaker.wave.2",
                    action: onReadFromHere
                )
            }

            Rectangle()
                .fill(contentColor.opacity(0.10))
                .frame(height: 6)

            expandedRow(
                title: L10n.string("selection_back"),
                systemImage: "chevron.left"
            ) {
                menuMode = .capsule
            }
        }
        .frame(width: 224)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(surfaceFill))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(contentColor.opacity(0.15), lineWidth: 0.75))
                .shadow(color: Color.black.opacity(0.22), radius: 14, y: 6)
        )
    }

    @ViewBuilder
    private func capsuleButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var capsuleDivider: some View {
        Rectangle()
            .fill(contentColor.opacity(0.16))
            .frame(width: 0.75, height: 18)
    }

    @ViewBuilder
    private var rowDivider: some View {
        Rectangle()
            .fill(contentColor.opacity(0.12))
            .frame(height: 0.5)
    }

    @ViewBuilder
    private func expandedRow(
        title: String,
        systemImage: String,
        tint: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundColor(tint ?? contentColor)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(tint ?? contentColor.opacity(0.82))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

#if os(macOS)
private var macMenuTargetAssocKey: UInt8 = 0

@MainActor
private final class MacSelectionMenuTarget: NSObject {
    var handlers: [Int: () -> Void] = [:]
    private var nextTag = 1

    func register(_ handler: @escaping () -> Void) -> Int {
        let tag = nextTag
        nextTag += 1
        handlers[tag] = handler
        return tag
    }

    @objc func handleAction(_ sender: NSMenuItem) {
        handlers[sender.tag]?()
    }
}

@MainActor
enum MacSelectionMenuBuilder {
    private static let colorEntries: [(id: String, nameKey: String, hex: String)] = [
        ("yellow", "highlight_color_yellow", "#FFD54F"),
        ("green", "highlight_color_green", "#81C784"),
        ("blue", "highlight_color_blue", "#64B5F6"),
        ("pink", "highlight_color_pink", "#F06292"),
        ("purple", "highlight_color_purple", "#BA68C8"),
    ]

    private static func nsColor(hex: String) -> NSColor {
        let rgb = parseRgbHex(hex) ?? (1.0, 0.84, 0.31)
        return NSColor(srgbRed: CGFloat(rgb.r), green: CGFloat(rgb.g), blue: CGFloat(rgb.b), alpha: 1.0)
    }

    private static func circleSwatchImage(hex: String) -> NSImage {
        let size = NSSize(width: 14, height: 14)
        let img = NSImage(size: size)
        img.lockFocus()
        let rect = NSRect(x: 1, y: 1, width: 12, height: 12)
        nsColor(hex: hex).setFill()
        NSBezierPath(ovalIn: rect).fill()
        NSColor.black.withAlphaComponent(0.18).setStroke()
        let stroke = NSBezierPath(ovalIn: rect)
        stroke.lineWidth = 0.75
        stroke.stroke()
        img.unlockFocus()
        img.isTemplate = false
        return img
    }

    private static func underlineSwatchImage(hex: String) -> NSImage {
        let size = NSSize(width: 14, height: 14)
        let img = NSImage(size: size)
        img.lockFocus()
        let lineRect = NSRect(x: 1, y: 2, width: 12, height: 3)
        nsColor(hex: hex).setFill()
        NSBezierPath(roundedRect: lineRect, xRadius: 1.5, yRadius: 1.5).fill()
        img.unlockFocus()
        img.isTemplate = false
        return img
    }

    private static func makeSymbolImage(_ name: String) -> NSImage? {
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        img?.isTemplate = true
        return img
    }

    static func build(
        hasOverlappingHighlight: Bool,
        onHighlightColor: @escaping (_ colorId: String, _ style: String) -> Void,
        onAddNote: @escaping () -> Void,
        onSearch: @escaping () -> Void,
        onCopy: @escaping () -> Void,
        onReadFromHere: (() -> Void)?,
        onDeleteHighlight: @escaping () -> Void
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let target = MacSelectionMenuTarget()
        objc_setAssociatedObject(menu, &macMenuTargetAssocKey, target, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

        func addActionItem(to parent: NSMenu, title: String, symbolName: String? = nil, image: NSImage? = nil, handler: @escaping () -> Void) {
            let item = NSMenuItem(
                title: title,
                action: #selector(MacSelectionMenuTarget.handleAction(_:)),
                keyEquivalent: ""
            )
            item.target = target
            item.tag = target.register(handler)
            item.image = image ?? symbolName.flatMap { makeSymbolImage($0) }
            parent.addItem(item)
        }

        // 1. Highlight > (colored circles + separator + Underline >)
        let highlightRoot = NSMenuItem(title: L10n.string("selection_highlight"), action: nil, keyEquivalent: "")
        highlightRoot.image = makeSymbolImage("highlighter")
        let highlightSubmenu = NSMenu(title: L10n.string("selection_highlight"))
        highlightSubmenu.autoenablesItems = false
        for entry in colorEntries {
            addActionItem(
                to: highlightSubmenu,
                title: L10n.string(entry.nameKey),
                image: circleSwatchImage(hex: entry.hex)
            ) {
                onHighlightColor(entry.id, "highlight")
            }
        }
        highlightSubmenu.addItem(.separator())

        let underlineRoot = NSMenuItem(title: L10n.string("selection_underline"), action: nil, keyEquivalent: "")
        underlineRoot.image = makeSymbolImage("underline")
        let underlineSubmenu = NSMenu(title: L10n.string("selection_underline"))
        underlineSubmenu.autoenablesItems = false
        for entry in colorEntries {
            addActionItem(
                to: underlineSubmenu,
                title: L10n.string(entry.nameKey),
                image: underlineSwatchImage(hex: entry.hex)
            ) {
                onHighlightColor(entry.id, "underline")
            }
        }
        underlineRoot.submenu = underlineSubmenu
        highlightSubmenu.addItem(underlineRoot)
        highlightRoot.submenu = highlightSubmenu
        menu.addItem(highlightRoot)

        // 2. Add Note
        addActionItem(to: menu, title: L10n.string("selection_add_note"), symbolName: "square.and.pencil", handler: onAddNote)

        // 3. Remove Highlight (conditional)
        if hasOverlappingHighlight {
            addActionItem(to: menu, title: L10n.string("selection_delete_highlight"), symbolName: "trash", handler: onDeleteHighlight)
        }

        menu.addItem(.separator())

        // 4. Copy
        addActionItem(to: menu, title: L10n.string("selection_copy"), symbolName: "doc.on.doc", handler: onCopy)

        // 5. Search
        addActionItem(to: menu, title: L10n.string("reader_hud_search"), symbolName: "magnifyingglass", handler: onSearch)

        // 6. Read from Here (Reflow only)
        if let onReadFromHere {
            addActionItem(to: menu, title: L10n.string("selection_read_from_here"), symbolName: "speaker.wave.2", handler: onReadFromHere)
        }

        return menu
    }
}
#endif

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

    private var activeSwatchColor: Color {
        HIGHLIGHT_COLORS.first(where: { $0.id == color })?.color ?? Color(hex: "#FFD54F")
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button(L10n.string("action_cancel"), action: onDismiss)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Text(L10n.string(existingNote == nil ? "note_editor_new" : "note_editor_edit"))
                    .font(.headline)
                Spacer()
                Button(L10n.string("action_save")) {
                    onSave(isPageNote ? titleText : nil, color, style, noteText)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()

            editorCoreContent
        }
        .frame(minWidth: 580, idealWidth: 660, maxWidth: 740, minHeight: 480, idealHeight: 560, maxHeight: 680)
        .onAppear(perform: populateInitialValues)
        #else
        NavigationStack {
            editorCoreContent
                .navigationTitle(L10n.string(existingNote == nil ? "note_editor_new" : "note_editor_edit"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L10n.string("action_cancel"), action: onDismiss)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.string("action_save")) {
                            onSave(isPageNote ? titleText : nil, color, style, noteText)
                        }
                        .fontWeight(.semibold)
                    }
                }
        }
        .onAppear(perform: populateInitialValues)
        #endif
    }

    private func populateInitialValues() {
        if isPageNote {
            titleText = existingNote?.quoteText ?? ""
        }
        noteText = existingNote?.noteText ?? ""
        color = existingNote?.color ?? "yellow"
        style = existingNote?.style ?? "highlight"
    }

    @ViewBuilder
    private var editorCoreContent: some View {
        VStack(spacing: 0) {
            if isPageNote {
                TextField(defaultTitle ?? L10n.string("note_editor_title_hint"), text: $titleText)
                    .textFieldStyle(.plain)
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                    )
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
            } else if let q = (existingNote?.quoteText ?? quote)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !q.isEmpty
            {
                HStack(alignment: .top, spacing: 10) {
                    Capsule()
                        .fill(activeSwatchColor)
                        .frame(width: 3)
                        .padding(.vertical, 2)
                    Text(q)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.045))
                )
                .padding(.horizontal, 16)
                .padding(.top, 10)
            }

            let hint = L10n.string(isPageNote ? "note_editor_page_note_hint" : "note_editor_hint")
            ZStack(alignment: .topLeading) {
                TextEditor(text: $noteText)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(EdgeInsets(top: 8, leading: 6, bottom: 8, trailing: 6))
                if noteText.isEmpty {
                    Text(hint)
                        .font(.body)
                        .foregroundStyle(.tertiary)
                        .padding(EdgeInsets(top: 10, leading: 11, bottom: 8, trailing: 10))
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.03))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.primary.opacity(0.10), lineWidth: 1)
                    )
            )
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    ForEach(HIGHLIGHT_COLORS, id: \.id) { item in
                        let selected = color == item.id
                        Button {
                            color = item.id
                        } label: {
                            Circle()
                                .fill(item.color)
                                .frame(width: selected ? 22 : 20, height: selected ? 22 : 20)
                                .overlay(
                                    Circle()
                                        .stroke(Color.primary.opacity(selected ? 0.85 : 0.14), lineWidth: selected ? 2 : 0.75)
                                )
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if !isPageNote {
                    Picker("", selection: $style) {
                        Text(L10n.string("note_editor_style_highlight")).tag("highlight")
                        Text(L10n.string("note_editor_style_underline")).tag("underline")
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    #if os(macOS)
                    .fixedSize()
                    #else
                    .frame(maxWidth: 164)
                    #endif
                }

                Spacer(minLength: 4)

                if let onDeleteExisting {
                    #if os(macOS)
                    Button(role: .destructive, action: onDeleteExisting) {
                        Label(L10n.string("action_delete"), systemImage: "trash")
                            .font(.callout)
                    }
                    .buttonStyle(.borderless)
                    .foregroundColor(.red)
                    #else
                    Button(role: .destructive, action: onDeleteExisting) {
                        Image(systemName: "trash")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(.red)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.string("action_delete"))
                    #endif
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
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
