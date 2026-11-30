import SwiftUI
import UniformTypeIdentifiers

struct EditBookMetaSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    let book: BookSummaryDto
    let existingGroups: [String]
    var onPickCover: (URL) -> Void
    var onSave: (_ title: String, _ author: String, _ description: String?, _ groupName: String?) -> Void
    var onDismiss: () -> Void

    @State private var title: String
    @State private var author: String
    @State private var bookDescription: String
    @State private var groupName: String
    @State private var showCoverPicker = false

    init(
        book: BookSummaryDto,
        existingGroups: [String],
        onPickCover: @escaping (URL) -> Void,
        onSave: @escaping (_ title: String, _ author: String, _ description: String?, _ groupName: String?) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.book = book
        self.existingGroups = existingGroups
        self.onPickCover = onPickCover
        self.onSave = onSave
        self.onDismiss = onDismiss
        _title = State(initialValue: book.title)
        _author = State(initialValue: book.author)
        _bookDescription = State(initialValue: book.description ?? "")
        _groupName = State(initialValue: book.groupName ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        BookCoverView(book: book)
                            .frame(width: 66)
                        Button(L10n.string("edit_book_change_cover")) {
                            showCoverPicker = true
                        }
                        .buttonStyle(.bordered)
                    }
                }

                Section {
                    TextField(L10n.string("edit_book_name_label"), text: $title)
                    TextField(L10n.string("edit_book_author_label"), text: $author)
                    TextField(L10n.string("edit_book_group_label"), text: $groupName)

                    if !existingGroups.isEmpty {
                        FlowWrapLayout(spacing: 6) {
                            ForEach(existingGroups.prefix(8), id: \.self) { grp in
                                let selected = groupName == grp
                                Button {
                                    groupName = selected ? "" : grp
                                } label: {
                                    Text(grp)
                                        .font(.caption.weight(selected ? .bold : .regular))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(selected ? AppTheme.primary(colorScheme) : AppTheme.surfaceHigh(colorScheme))
                                        )
                                        .foregroundColor(selected ? AppTheme.onPrimary(colorScheme) : AppTheme.onSurface(colorScheme))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                Section(L10n.string("edit_book_description_label")) {
                    TextEditor(text: $bookDescription)
                        .frame(minHeight: 88, maxHeight: 150)
                        .font(.body)
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle(L10n.string("edit_book_title"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.string("action_cancel"), action: onDismiss)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("action_save")) {
                        onSave(title, author, bookDescription, groupName)
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .fileImporter(
                isPresented: $showCoverPicker,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let first = urls.first {
                    onPickCover(first)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 480)
        #endif
    }
}

struct DeleteBookSheet: View {
    let book: BookSummaryDto
    let showDeleteCloudOption: Bool
    var onConfirm: (_ deleteLocalFile: Bool, _ deleteCloudFile: Bool) -> Void
    var onDismiss: () -> Void

    @State private var deleteLocalFile: Bool
    @State private var deleteCloudFile = false

    init(
        book: BookSummaryDto,
        showDeleteCloudOption: Bool,
        onConfirm: @escaping (_ deleteLocalFile: Bool, _ deleteCloudFile: Bool) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.book = book
        self.showDeleteCloudOption = showDeleteCloudOption
        self.onConfirm = onConfirm
        self.onDismiss = onDismiss
        _deleteLocalFile = State(initialValue: book.hasLocalFile)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(L10n.format("delete_book_confirm_fmt", book.title))
                        .font(.body)
                }
                Section {
                    if book.hasLocalFile {
                        Toggle(L10n.string("delete_book_local_checkbox"), isOn: $deleteLocalFile)
                    }
                    if showDeleteCloudOption || book.hasFileOnRemote {
                        Toggle(L10n.string("delete_book_cloud_checkbox"), isOn: $deleteCloudFile)
                    }
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle(L10n.string("delete_book_title"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.string("action_cancel"), action: onDismiss)
                }
                ToolbarItem(placement: .destructiveAction) {
                    Button(L10n.string("action_remove"), role: .destructive) {
                        onConfirm(
                            book.hasLocalFile ? deleteLocalFile : false,
                            (showDeleteCloudOption || book.hasFileOnRemote) ? deleteCloudFile : false
                        )
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 240)
        #endif
    }
}

struct BookDetailView: View {
    @Environment(\.colorScheme) private var colorScheme
    let book: BookSummaryDto
    let toc: [TocItemDto]
    let snippet: String?
    let pdfData: (width: Int, height: Int, rgba: Data)?
    let isLoading: Bool
    let errorMessage: String?
    var onOpen: () -> Void
    var onEdit: (() -> Void)? = nil
    var onExport: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil
    var onDismiss: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    BookCoverView(book: book)
                        .frame(width: 86)

                    VStack(alignment: .leading, spacing: 5) {
                        Text(book.title)
                            .font(.headline)
                            .lineLimit(2)
                            #if os(macOS)
                            .padding(.trailing, 24)
                            #endif
                        Text(book.author)
                            .font(.subheadline)
                            .foregroundColor(AppTheme.onSurfaceVariant(colorScheme))

                        let countText = book.pageCount.map { count in
                            L10n.format(book.format.uppercased() == "PDF" ? "unit_pages_fmt" : "unit_sections_fmt", Int(count))
                        }
                        let metaSummary = [
                            book.format,
                            formatFileSize(Int64(book.fileSize)),
                            countText,
                        ].compactMap { $0 }.joined(separator: " · ")

                        Text(metaSummary)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(AppTheme.onSurface(colorScheme))

                        Text(L10n.format("book_progress_only_fmt", Int(book.progressFraction * 100)))
                            .font(.caption)
                            .foregroundColor(AppTheme.onSurfaceVariant(colorScheme))
                    }
                }

                FlowWrapLayout(spacing: 8) {
                    Button(L10n.string(book.hasLocalFile ? "book_continue_reading" : "book_download_and_read")) {
                        onOpen()
                    }
                    .buttonStyle(.borderedProminent)
                    #if os(iOS)
                    .tint(AppTheme.primary(colorScheme))
                    .foregroundColor(AppTheme.onPrimary(colorScheme))
                    #endif

                    if let onEdit {
                        Button(L10n.string("action_edit"), action: onEdit)
                            .buttonStyle(.bordered)
                    }
                    if let onExport {
                        Button(L10n.string("action_export"), action: onExport)
                            .buttonStyle(.bordered)
                    }
                    if let onDelete {
                        Button(L10n.string("action_remove"), action: onDelete)
                            .buttonStyle(.borderless)
                    }
                }

                if let desc = book.description?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.string("book_description_title"))
                            .font(.subheadline.weight(.semibold))
                        Text(desc)
                            .font(.caption)
                            .foregroundColor(AppTheme.onSurfaceVariant(colorScheme))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 100)
                } else if let errorMessage {
                    Text(L10n.format("book_preview_unavailable_fmt", errorMessage))
                        .font(.caption)
                        .foregroundColor(.red)
                } else {
                    if let pdfData, let cg = makeCGImageFromRgba(width: pdfData.width, height: pdfData.height, rgba: pdfData.rgba) {
                        Image(decorative: cg, scale: 1.0)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 240)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    if let snippet, !snippet.isEmpty {
                        Text(snippet)
                            .font(.caption)
                            .foregroundColor(AppTheme.onSurfaceVariant(colorScheme))
                            .lineLimit(6)
                    }
                }

                if !toc.isEmpty {
                    Divider()
                    Text(L10n.format("toc_title_count_fmt", toc.count))
                        .font(.subheadline.weight(.semibold))

                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(toc.prefix(60).enumerated()), id: \.offset) { _, item in
                            Text(item.title)
                                .font(.caption)
                                .lineLimit(1)
                                .padding(.leading, CGFloat(Int(item.level) * 10))
                        }
                    }
                }
            }
            .padding(16)
        }
        #if os(iOS)
        .navigationTitle(L10n.string("book_details_title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(L10n.string("action_close"), action: onDismiss)
            }
        }
        #else
        .overlay(alignment: .topTrailing) {
            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(L10n.string("book_details_close"))
            .padding(.top, 12)
            .padding(.trailing, 12)
        }
        #endif
    }
}
