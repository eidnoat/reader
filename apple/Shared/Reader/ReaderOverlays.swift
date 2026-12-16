import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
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
    var showInlineHeader: Bool = true

    var body: some View {
        VStack(spacing: 0) {
            if showInlineHeader {
                PanelTitle(L10n.string("panel_title_toc"), background: PanelSurface.plain)
            }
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
                    #if os(iOS)
                    .listStyle(.plain)
                    .noTopScrollBleed()
                    #endif
                    .onAppear {
                        if currentTocIndex >= 0 && currentTocIndex < toc.count {
                            proxy.scrollTo(currentTocIndex, anchor: .center)
                        }
                    }
                }
            }
        }
        .background(PanelSurface.plain)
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
        VStack(spacing: 0) {
            PanelTitle(L10n.string("search_in_book_title"), background: PanelSurface.plain)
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
                .padding(.top, 10)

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
                    #if os(iOS)
                    .listStyle(.plain)
                    .noTopScrollBleed()
                    #endif
                }
            }
        }
        .background(PanelSurface.plain)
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
    var onJump: (BookNoteDto) -> Void
    var onEdit: (BookNoteDto) -> Void = { _ in }
    var onDelete: (BookNoteDto) -> Void
    var onAddPageNote: (() -> Void)? = nil
    var onDismiss: () -> Void
    var showInlineHeader: Bool = true

    // No "All" tab: the three real filters cover every kind of entry, and All only
    // repeated what the list already showed.
    @State private var filterTab: String = "highlights"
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
        case "notes":
            return notes.filter { ($0.noteText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) }
        case "bookmarks":
            return notes.filter { $0.noteType == "bookmark" }
        default:
            return notes.filter { $0.noteType != "bookmark" }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if showInlineHeader {
                PanelTitle(L10n.string("panel_title_notes"), background: PanelSurface.plain)
            }
            VStack(spacing: 0) {
                Picker("", selection: $filterTab) {
                    Text(L10n.format("notes_filter_highlights_fmt", highlightCount)).tag("highlights")
                    Text(L10n.format("notes_filter_notes_fmt", noteCount)).tag("notes")
                    Text(L10n.format("notes_filter_bookmarks_fmt", bookmarkCount)).tag("bookmarks")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                if isPdf, let onAddPageNote {
                    Button(action: onAddPageNote) {
                        Label(L10n.string("reader_add_page_note"), systemImage: "square.and.pencil")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.primary)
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
                                            .foregroundStyle(.secondary)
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
                    #if os(iOS)
                    .listStyle(.plain)
                    .noTopScrollBleed()
                    #endif
                }
            }
        }
        .background(PanelSurface.plain)
        .readerToast(message: $localToast, duration: 2.2, bottomPadding: 18)
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 500)
        #endif
    }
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
    var onTranslate: (() -> Void)? = nil
    var onOpenWordCard: (() -> Void)? = nil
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

            menuRow(id: "copy", action: onCopy) {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 12))
                    .frame(width: 16, alignment: .center)
                Text(L10n.string("selection_copy"))
                    .font(.system(size: 13))
                Spacer(minLength: 0)
            }

            if let onTranslate {
                menuRow(id: "translate", action: onTranslate) {
                    Image(systemName: "character.bubble")
                        .font(.system(size: 12))
                        .frame(width: 16, alignment: .center)
                    Text(L10n.string("selection_translate"))
                        .font(.system(size: 13))
                    Spacer(minLength: 0)
                }
            }

            if let onOpenWordCard {
                menuRow(id: "vocab", action: onOpenWordCard) {
                    Image(systemName: "book")
                        .font(.system(size: 12))
                        .frame(width: 16, alignment: .center)
                    Text(L10n.string("selection_word_card"))
                        .font(.system(size: 13))
                    Spacer(minLength: 0)
                }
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

private struct SelectionPillAction: Identifiable {
    let id: String
    let icon: String
    let title: String
    var isDestructive: Bool = false
    let action: () -> Void
}

internal struct SelectionActionsCardLayout: Equatable {
    let originX: CGFloat
    let originY: CGFloat
    let cardWidth: CGFloat
    let maxCardHeight: CGFloat

    static func compute(
        viewportSize: CGSize,
        pillRect: CGRect,
        cardWidth: CGFloat = 224,
        estimatedCardHeight: CGFloat,
        margin: CGFloat = 12
    ) -> SelectionActionsCardLayout {
        let vw = max(1, viewportSize.width)
        let vh = max(1, viewportSize.height)
        let effectiveW = min(cardWidth, max(160, vw - margin * 2))
        let maxCardH = max(120, vh - margin * 2)
        let clampedEstH = min(maxCardH, max(80, estimatedCardHeight))

        let maxX = max(margin, vw - effectiveW - margin)
        let preferredX: CGFloat = pillRect.width > 0
            ? (pillRect.maxX - effectiveW)
            : ((vw - effectiveW) / 2)
        let originX = min(max(margin, preferredX), maxX)

        let maxY = max(margin, vh - clampedEstH - margin)
        let pillTop = min(max(margin, pillRect.minY), max(margin, vh - margin))
        let pillBottom = min(max(pillTop, pillRect.maxY), max(pillTop, vh - margin))
        let downwardY = pillTop
        let upwardY = pillBottom - clampedEstH

        let originY: CGFloat
        if downwardY + clampedEstH <= vh - margin {
            originY = min(maxY, max(margin, downwardY))
        } else if upwardY >= margin {
            originY = min(maxY, max(margin, upwardY))
        } else {
            let centeredOnPill = ((pillTop + pillBottom) / 2) - clampedEstH / 2
            originY = min(maxY, max(margin, centeredOnPill))
        }

        return SelectionActionsCardLayout(
            originX: originX,
            originY: originY,
            cardWidth: effectiveW,
            maxCardHeight: maxCardH
        )
    }
}

struct SelectionActionPillView: View {
    let containerColor: Color
    let contentColor: Color
    var hasOverlappingHighlight: Bool = false
    var translationAvailable: Bool = false
    var onQuickHighlight: () -> Void
    var onAddNote: () -> Void
    var onReadFromHere: (() -> Void)? = nil
    var onCopy: () -> Void
    var onTranslate: () -> Void = {}
    var onDeleteHighlight: () -> Void = {}
    /// Non-nil only when the selection is a dictionary word; opens its card.
    var onOpenWordCard: (() -> Void)? = nil
    var onDismiss: () -> Void
    var onShowAllActions: () -> Void = {}

    /// Order: Highlight, Note, Translate, Copy, Word, Read Aloud.
    private var orderedActions: [SelectionPillAction] {
        var list: [SelectionPillAction] = []
        list.append(SelectionPillAction(id: "highlight", icon: "highlighter", title: L10n.string("selection_highlight"), action: onQuickHighlight))
        list.append(SelectionPillAction(id: "note", icon: "square.and.pencil", title: L10n.string("selection_add_note"), action: onAddNote))
        if translationAvailable {
            list.append(SelectionPillAction(id: "translate", icon: "character.bubble", title: L10n.string("selection_translate"), action: onTranslate))
        }
        list.append(SelectionPillAction(id: "copy", icon: "doc.on.doc", title: L10n.string("selection_copy"), action: onCopy))
        if let onOpenWordCard {
            list.append(
                SelectionPillAction(
                    id: "vocab",
                    icon: "book",
                    title: L10n.string("selection_word_card"),
                    action: onOpenWordCard
                )
            )
        }
        if let onReadFromHere {
            list.append(SelectionPillAction(id: "tts", icon: "speaker.wave.2", title: L10n.string("selection_read_from_here"), action: onReadFromHere))
        }
        return list
    }

    var body: some View {
        let actions = orderedActions
        let hasOverflow = actions.count > 4
        let primaryActions = Array(actions.prefix(4))

        HStack(spacing: 0) {
            ForEach(Array(primaryActions.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    pillDivider
                }
                pillActionButton(
                    icon: item.icon,
                    title: item.title,
                    isDestructive: item.isDestructive,
                    action: item.action
                )
            }
            if hasOverflow {
                pillDivider
                Button(action: onShowAllActions) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(contentColor.opacity(0.85))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.string("selection_more"))
            }
        }
        .background(
            Capsule(style: .continuous)
                .fill(containerColor)
                .overlay(Capsule(style: .continuous).stroke(contentColor.opacity(0.12), lineWidth: 0.75))
                .shadow(color: Color.black.opacity(0.18), radius: 12, y: 4)
        )
        .foregroundColor(contentColor)
    }

    private var pillDivider: some View {
        Rectangle()
            .fill(contentColor.opacity(0.14))
            .frame(width: 0.75, height: 18)
    }

    private func pillActionButton(
        icon: String,
        title: String,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(role: isDestructive ? .destructive : nil, action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .medium))
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundColor(isDestructive ? .red : contentColor)
            .padding(.horizontal, 8.5)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SelectionFullActionsCardView: View {
    let containerColor: Color
    let contentColor: Color
    var hasOverlappingHighlight: Bool = false
    var translationAvailable: Bool = false
    var onQuickHighlight: () -> Void
    var onAddNote: () -> Void
    var onReadFromHere: (() -> Void)? = nil
    var onCopy: () -> Void
    var onTranslate: () -> Void = {}
    var onOpenWordCard: (() -> Void)? = nil
    var onDeleteHighlight: () -> Void = {}
    var cardWidth: CGFloat = 224
    var maxHeight: CGFloat = 380

    static func estimatedHeight(actionCount: Int) -> CGFloat {
        CGFloat(max(1, actionCount)) * 42 + 12
    }

    /// Order: Highlight, Note, Translate, Copy, Word, Read Aloud.
    private var actions: [SelectionPillAction] {
        var list: [SelectionPillAction] = [
            SelectionPillAction(id: "highlight", icon: "highlighter", title: L10n.string("selection_highlight"), action: onQuickHighlight),
        ]
        list.append(SelectionPillAction(id: "note", icon: "square.and.pencil", title: L10n.string("selection_add_note"), action: onAddNote))
        if translationAvailable {
            list.append(SelectionPillAction(id: "translate", icon: "character.bubble", title: L10n.string("selection_translate"), action: onTranslate))
        }
        list.append(SelectionPillAction(id: "copy", icon: "doc.on.doc", title: L10n.string("selection_copy"), action: onCopy))
        if let onOpenWordCard {
            list.append(
                SelectionPillAction(
                    id: "vocab",
                    icon: "book",
                    title: L10n.string("selection_word_card"),
                    action: onOpenWordCard
                )
            )
        }
        if let onReadFromHere {
            list.append(SelectionPillAction(id: "tts", icon: "speaker.wave.2", title: L10n.string("selection_read_from_here"), action: onReadFromHere))
        }
        return list
    }

    @ViewBuilder
    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(actions) { item in
                Button(role: item.isDestructive ? .destructive : nil, action: item.action) {
                    HStack(spacing: 12) {
                        Image(systemName: item.icon)
                            .font(.system(size: 15, weight: .medium))
                            .frame(width: 22, alignment: .center)
                        Text(item.title)
                            .font(.system(size: 15, weight: .regular))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .foregroundColor(item.isDestructive ? .red : contentColor)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11.5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    var body: some View {
        ClampedHeightLayout(maxHeight: max(120, maxHeight - 12)) {
            ViewThatFits(in: .vertical) {
                cardContent
                    .fixedSize(horizontal: false, vertical: true)

                ScrollView(.vertical, showsIndicators: true) {
                    cardContent
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 6)
        .frame(width: cardWidth)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(containerColor)
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(contentColor.opacity(0.14), lineWidth: 0.75))
                .shadow(color: Color.black.opacity(0.22), radius: 16, y: 6)
        )
        .foregroundColor(contentColor)
    }
}

struct QuickHighlightColorBarView: View {
    let containerColor: Color
    let contentColor: Color
    let selectedColor: String
    var onSelectColor: (String) -> Void
    var onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.red)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.string("selection_delete_highlight"))

            Rectangle()
                .fill(contentColor.opacity(0.14))
                .frame(width: 0.75, height: 18)

            ForEach(HIGHLIGHT_COLORS, id: \.id) { item in
                let isSelected = item.id == selectedColor
                Button {
                    onSelectColor(item.id)
                } label: {
                    Circle()
                        .fill(item.color)
                        .frame(width: isSelected ? 24 : 20, height: isSelected ? 24 : 20)
                        .overlay(
                            Circle().stroke(
                                contentColor.opacity(isSelected ? 0.82 : 0.15),
                                lineWidth: isSelected ? 2.0 : 0.75
                            )
                        )
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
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
    }
}

struct NoteEditorSheet: View {
    let quote: String?
    let existingNote: BookNoteDto?
    var isPageNote: Bool = false
    var defaultTitle: String? = nil
    var defaultColor: String = "yellow"
    var onSave: (_ title: String?, _ color: String, _ style: String, _ noteText: String?) -> Void
    var onDeleteExisting: (() -> Void)? = nil
    var onDismiss: () -> Void

    @State private var titleText: String = ""
    @State private var noteText: String = ""
    @State private var color: String = "yellow"
    @State private var style: String = "highlight"
    @FocusState private var isNoteFocused: Bool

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
                    HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(selectedAccentColor)
                            .frame(width: 3.5)
                        ScrollView(.vertical, showsIndicators: true) {
                            Text(q)
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        #if os(macOS)
                        .frame(maxHeight: 136)
                        #else
                        .frame(maxHeight: 118)
                        #endif
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.045))
                    )
                }

                let hint = L10n.string(isPageNote ? "note_editor_page_note_hint" : "note_editor_hint")
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $noteText)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .focused($isNoteFocused)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                    if noteText.isEmpty && !isNoteFocused {
                        Text(hint)
                            .font(.body)
                            .foregroundColor(.secondary.opacity(0.55))
                            #if os(macOS)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            #else
                            .padding(.horizontal, 13)
                            .padding(.vertical, 16)
                            #endif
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

                    #if os(macOS)
                    Button(L10n.string("action_cancel"), action: onDismiss)
                        .keyboardShortcut(.cancelAction)

                    Button(L10n.string("action_save")) {
                        onSave(isPageNote ? titleText : nil, color, style, noteText)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    #endif
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .navigationTitle(L10n.string(existingNote == nil ? "note_editor_new" : "note_editor_edit"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .opaqueNavigationBar(grouped: false)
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
            #endif
            .onAppear {
                if isPageNote {
                    titleText = existingNote?.quoteText ?? ""
                }
                noteText = existingNote?.noteText ?? ""
                color = existingNote?.color ?? defaultColor
                style = existingNote?.style ?? "highlight"
            }
        }
        #if os(iOS)
        .tint(.primary)
        #endif
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 640, minHeight: 480, idealHeight: 540)
        #else
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #endif
    }
}

internal struct TranslationCardLayout: Equatable {
    enum Placement: Equatable {
        case below
        case above
        case fallback
    }

    let cardWidth: CGFloat
    let startX: CGFloat
    let placement: Placement
    let topPad: CGFloat
    let bottomPad: CGFloat
    let maxBodyHeight: CGFloat

    static func compute(
        viewportSize: CGSize,
        anchorX: Float,
        anchorTopY: Float,
        anchorBottomY: Float,
        measuredTextWidth: CGFloat?,
        margin: CGFloat = 16,
        gap: CGFloat,
        horizontalPadding: CGFloat = 28,
        textWidthBuffer: CGFloat = 12,
        minCardWidthCap: CGFloat = 240,
        maxCardWidthCap: CGFloat = 380,
        headerOverhead: CGFloat = 76,
        minPreferredSpace: CGFloat = 188,
        minViableSpace: CGFloat = 132
    ) -> TranslationCardLayout {
        let vw = max(1, viewportSize.width)
        let vh = max(1, viewportSize.height)
        let availableMaxW = max(160, vw - margin * 2)
        let maxCardW = min(maxCardWidthCap, availableMaxW)
        let minCardW = min(maxCardW, minCardWidthCap)

        let cardWidth: CGFloat
        if let w = measuredTextWidth, w > 0 {
            cardWidth = min(maxCardW, max(minCardW, ceil(w) + horizontalPadding + textWidthBuffer))
        } else {
            cardWidth = minCardW
        }

        let ax = CGFloat(min(1, max(0, anchorX))) * vw
        let startX = min(max(margin, ax - cardWidth / 2), max(margin, vw - cardWidth - margin))

        let clampedTop = CGFloat(min(1, max(0, anchorTopY)))
        let clampedBottom = CGFloat(min(1, max(Float(clampedTop), anchorBottomY)))
        let anchorTop = clampedTop * vh
        let anchorBottom = clampedBottom * vh

        let spaceBelow = max(0, vh - margin - (anchorBottom + gap))
        let spaceAbove = max(0, (anchorTop - gap) - margin)

        let placeBelow = spaceBelow >= minPreferredSpace || (spaceBelow >= minViableSpace && spaceBelow >= spaceAbove)
        let placeAbove = !placeBelow && spaceAbove >= minViableSpace

        let bodyCapByViewport = vh >= 700 ? min(260, floor(vh * 0.40)) : min(240, floor(vh * 0.38))
        let maxBodyCap = max(72, bodyCapByViewport)

        if placeBelow {
            let topPad = min(max(margin, anchorBottom + gap), max(margin, vh - margin - minViableSpace))
            let bottomPad = margin
            let availableH = max(0, vh - topPad - bottomPad)
            let maxBodyHeight = max(44, min(maxBodyCap, availableH - headerOverhead))
            return TranslationCardLayout(
                cardWidth: cardWidth,
                startX: startX,
                placement: .below,
                topPad: topPad,
                bottomPad: bottomPad,
                maxBodyHeight: maxBodyHeight
            )
        } else if placeAbove {
            let bottomEdge = min(max(margin + minViableSpace, anchorTop - gap), max(margin + minViableSpace, vh - margin))
            let bottomPad = max(margin, vh - bottomEdge)
            let topPad = margin
            let availableH = max(0, vh - topPad - bottomPad)
            let maxBodyHeight = max(44, min(maxBodyCap, availableH - headerOverhead))
            return TranslationCardLayout(
                cardWidth: cardWidth,
                startX: startX,
                placement: .above,
                topPad: topPad,
                bottomPad: bottomPad,
                maxBodyHeight: maxBodyHeight
            )
        } else {
            let topPad = margin
            let bottomPad = margin
            let availableH = max(0, vh - topPad - bottomPad)
            let maxBodyHeight = max(44, min(maxBodyCap, availableH - headerOverhead))
            return TranslationCardLayout(
                cardWidth: cardWidth,
                startX: startX,
                placement: .fallback,
                topPad: topPad,
                bottomPad: bottomPad,
                maxBodyHeight: maxBodyHeight
            )
        }
    }
}

private func measureTranslationLongestLineWidth(
    _ text: String,
    isError: Bool,
    stopThreshold: CGFloat
) -> CGFloat {
    guard !text.isEmpty else { return 0 }
    #if os(macOS)
    let font = NSFont.systemFont(ofSize: isError ? 12 : 14.5)
    #else
    let font = UIFont.preferredFont(forTextStyle: isError ? .footnote : .subheadline)
    #endif
    let attrs: [NSAttributedString.Key: Any] = [.font: font]
    var maxW: CGFloat = 0
    var measuredCount = 0
    for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
        let trimmedLine = rawLine.last == "\r" ? rawLine.dropLast() : rawLine
        if trimmedLine.isEmpty { continue }
        let sample = String(trimmedLine.prefix(120))
        let w = (sample as NSString).size(withAttributes: attrs).width
        if w > maxW {
            maxW = w
        }
        if maxW >= stopThreshold {
            return maxW
        }
        measuredCount += 1
        if measuredCount >= 20 {
            break
        }
    }
    return maxW
}

private struct ClampedHeightLayout: Layout {
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let safeMaxH = max(0, maxHeight)
        let cappedHeight: CGFloat = (proposal.height.flatMap { $0.isFinite ? $0 : nil })
            .map { max(0, min($0, safeMaxH)) } ?? safeMaxH
        let childSize = subview.sizeThatFits(ProposedViewSize(width: proposal.width, height: cappedHeight))
        return CGSize(
            width: childSize.width,
            height: max(0, min(ceil(childSize.height), cappedHeight))
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        subview.place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
        )
    }
}

struct TranslationCardView: View {
    let card: TranslationCardState
    let isOffline: Bool
    let viewportSize: CGSize
    let containerColor: Color
    let contentColor: Color
    var onSelectTargetLang: (String) -> Void
    var onCopy: (String) -> Void
    var onRetry: () -> Void
    var onDismiss: () -> Void
    @State private var showLangPopover = false

    /// Resolved once per body evaluation instead of once per menu row.
    private var isZhLocale: Bool {
        Locale.preferredLanguages.first?.hasPrefix("zh") ?? false
    }

    @ViewBuilder
    private func translationBodyText(_ text: String) -> some View {
        Text(text)
            #if os(macOS)
            .font(.system(size: 14.5))
            .lineSpacing(4)
            #else
            .font(.subheadline)
            #endif
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func errorBodyText(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundColor(.red)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        #if os(macOS)
        let gap: CGFloat = 12
        #else
        let gap: CGFloat = 16
        #endif

        let displayError = isOffline ? L10n.string("translation_offline_msg") : (card.errorMessage ?? "")
        let measureText: String = card.translatedText ?? (card.errorMessage != nil ? displayError : card.sourceText)
        let isErrorMeasure = (card.translatedText == nil && card.errorMessage != nil)
        let maxInnerW = max(1, min(380, max(160, max(1, viewportSize.width) - 32)) - 28)
        let measuredW = measureTranslationLongestLineWidth(
            measureText,
            isError: isErrorMeasure,
            stopThreshold: maxInnerW
        )
        let layout = TranslationCardLayout.compute(
            viewportSize: viewportSize,
            anchorX: card.anchorX,
            anchorTopY: card.anchorTopY,
            anchorBottomY: card.anchorBottomY,
            measuredTextWidth: measuredW > 0 ? measuredW : nil,
            gap: gap
        )

        // Non-modal & edge-anchored near the source text: the edge facing the selection never jumps across states.
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    showLangPopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Text(TranslationHelpers.targetLangDisplayName(card.targetLang, isZh: isZhLocale))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundColor(.accentColor)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(card.isLoading)
                .popover(isPresented: $showLangPopover, arrowEdge: .bottom) {
                    #if os(macOS)
                    let langFontSize: CGFloat = 13
                    let checkFontSize: CGFloat = 11.5
                    let rowPadH: CGFloat = 10
                    let rowPadV: CGFloat = 6
                    let minRowW: CGFloat = 132
                    #else
                    let langFontSize: CGFloat = 15
                    let checkFontSize: CGFloat = 13
                    let rowPadH: CGFloat = 12
                    let rowPadV: CGFloat = 9
                    let minRowW: CGFloat = 148
                    #endif
                    let langRows = VStack(alignment: .leading, spacing: 2) {
                        ForEach(TranslationHelpers.commonTargetLangs, id: \.self) { code in
                            let isCurrent = code == card.targetLang
                            Button {
                                showLangPopover = false
                                if !isCurrent {
                                    onSelectTargetLang(code)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    Text(TranslationHelpers.targetLangDisplayName(code, isZh: isZhLocale))
                                        .font(.system(size: langFontSize))
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    Spacer(minLength: 8)
                                    if isCurrent {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: checkFontSize, weight: .semibold))
                                            .foregroundColor(.accentColor)
                                    }
                                }
                                .padding(.horizontal, rowPadH)
                                .padding(.vertical, rowPadV)
                                .frame(minWidth: minRowW, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    let maxPopoverH = min(300, max(160, viewportSize.height * 0.42))
                    let popoverBody = ClampedHeightLayout(maxHeight: maxPopoverH) {
                        ViewThatFits(in: .vertical) {
                            langRows
                                .fixedSize(horizontal: false, vertical: true)
                            ScrollView(.vertical, showsIndicators: true) {
                                langRows
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(6)

                    #if os(iOS)
                    if #available(iOS 16.4, *) {
                        popoverBody.presentationCompactAdaptation(.popover)
                    } else {
                        popoverBody
                    }
                    #else
                    popoverBody
                    #endif
                }

                Spacer()

                if let text = card.translatedText {
                    Button {
                        onCopy(text)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.caption.weight(.medium))
                            .foregroundColor(contentColor.opacity(0.8))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.string("selection_copy"))
                }

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(contentColor.opacity(0.72))
                }
                .buttonStyle(.plain)
                #if os(macOS)
                .keyboardShortcut(.cancelAction)
                #endif
                .accessibilityLabel(L10n.string("action_close"))
            }

            Divider()

            if card.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
            } else if card.errorMessage != nil {
                VStack(alignment: .leading, spacing: 8) {
                    ClampedHeightLayout(maxHeight: max(44, layout.maxBodyHeight - 36)) {
                        ViewThatFits(in: .vertical) {
                            errorBodyText(displayError)
                                .fixedSize(horizontal: false, vertical: true)

                            ScrollView(.vertical, showsIndicators: true) {
                                errorBodyText(displayError)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .id(card.requestId)
                    Button(L10n.string("translation_retry_btn"), action: onRetry)
                        .font(.footnote.weight(.semibold))
                        .disabled(isOffline)
                }
            } else if let translated = card.translatedText {
                ClampedHeightLayout(maxHeight: layout.maxBodyHeight) {
                    ViewThatFits(in: .vertical) {
                        translationBodyText(translated)
                            .fixedSize(horizontal: false, vertical: true)

                        ScrollView(.vertical, showsIndicators: true) {
                            translationBodyText(translated)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .id(card.requestId)
            }
        }
        .foregroundColor(contentColor)
        .padding(14)
        .frame(width: layout.cardWidth)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(containerColor)
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(contentColor.opacity(0.16), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.24), radius: 10, y: 4)
        )
        .modifier(TranslationCardPlacementModifier(layout: layout))
    }
}

private struct TranslationCardPlacementModifier: ViewModifier {
    let layout: TranslationCardLayout

    func body(content: Content) -> some View {
        switch layout.placement {
        case .below:
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.leading, layout.startX)
                .padding(.top, layout.topPad)
                .padding(.bottom, layout.bottomPad)
        case .above, .fallback:
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(.leading, layout.startX)
                .padding(.top, layout.topPad)
                .padding(.bottom, layout.bottomPad)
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
