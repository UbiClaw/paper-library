import SwiftUI

struct PaperEditorView: View {
    @EnvironmentObject private var store: LibraryStore
    @State private var draft: Paper
    @State private var validationMessage: String?
    @FocusState private var titleFocused: Bool

    let paper: Paper
    let onSave: (Paper) -> Bool
    let onCancel: () -> Void
    let onDelete: () -> Void

    init(
        paper: Paper,
        onSave: @escaping (Paper) -> Bool,
        onCancel: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.paper = paper
        _draft = State(initialValue: paper)
        self.onSave = onSave
        self.onCancel = onCancel
        self.onDelete = onDelete
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    labeledField("Title") {
                        TextField("Title", text: $draft.title, axis: .vertical)
                            .font(.system(size: 17))
                            .lineLimit(2...8)
                            .focused($titleFocused)
                    }

                    labeledField("Authors") {
                        TextField("Authors", text: $draft.authors, axis: .vertical)
                            .font(.body)
                            .lineLimit(1...4)
                    }

                    HStack(alignment: .top, spacing: 10) {
                        labeledField("Field") {
                            TextField("Field", text: $draft.category)
                        }
                        labeledField("Subfolder") {
                            TextField("Optional", text: $draft.subcategory)
                        }
                    }

                    HStack(spacing: 10) {
                        Button("Open PDF", systemImage: "doc.richtext") {
                            store.openPDF(paper)
                        }
                        .buttonStyle(LibraryActionStyle(prominent: true))

                        if !paper.site.isEmpty {
                            Button("Site", systemImage: "safari") {
                                store.openSite(paper)
                            }
                        }

                        Button("Finder", systemImage: "folder") {
                            store.revealPDF(paper)
                        }

                    }

                    .buttonStyle(LibraryActionStyle())

                    if let validationMessage {
                        Label(validationMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }

                Divider()

                EditorSection(title: "Summary", systemImage: "text.alignleft") {
                    editor(text: $draft.summary)
                }

                EditorSection(title: "What’s new", systemImage: "sparkles") {
                    editor(text: $draft.novelty)
                }

                EditorSection(title: "Publication", systemImage: "building.columns") {
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                        editorRow("Venue", text: $draft.venue)
                        editorRow("Year", text: $draft.year)
                        editorRow("Track", text: $draft.track)
                        editorRow("Workshop", text: $draft.workshop)
                        GridRow {
                            rowLabel("Presentation")
                            Picker("Presentation", selection: $draft.presentation) {
                                Text("Not set").tag("")
                                ForEach(Paper.presentationOptions, id: \.self) { value in
                                    Text(value).tag(value)
                                }
                            }
                            .labelsHidden()
                        }
                    }
                }

                EditorSection(title: "Affiliations", systemImage: "person.3") {
                    editor(text: $draft.affiliation, minimumHeight: 70)
                }

                EditorSection(title: "Library", systemImage: "archivebox") {
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                        editorRow("Paper Site", text: $draft.site)
                        editorRow("Added", text: $draft.addedAt)
                        GridRow {
                            rowLabel("File")
                            Text(draft.file)
                                .textSelection(.enabled)
                        }
                    }
                }

                HStack {
                    Spacer()
                    Button("Delete", systemImage: "trash", role: .destructive, action: onDelete)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 27).padding(.vertical, 22)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                Text("Edit").font(.system(size: 22, design: .serif))
                Spacer()
                Button("Cancel", action: cancel)
                    .buttonStyle(LibraryActionStyle())
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .buttonStyle(LibraryActionStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
            .background(LibraryStyle.paper)
            .overlay(alignment: .bottom) { Divider() }
        }
        .onAppear { titleFocused = true }
    }

    private func save() {
        var cleaned = draft
        cleaned.cleanEditableValues()
        draft = cleaned
        if let error = cleaned.validationError() {
            validationMessage = error
            return
        }
        if onSave(cleaned) {
            validationMessage = nil
        }
    }

    private func cancel() {
        draft = paper
        validationMessage = nil
        onCancel()
    }

    private func editor(text: Binding<String>, minimumHeight: CGFloat = 90) -> some View {
        TextEditor(text: text)
            .font(.body)
            .frame(minHeight: minimumHeight)
            .scrollContentBackground(.hidden)
            .padding(8)
            .background(.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(.separator.opacity(0.65), lineWidth: 1)
            }
    }

    @ViewBuilder
    private func labeledField<Content: View>(
        _ label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
                .textFieldStyle(.plain)
                .padding(8)
                .background(.background, in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.secondary.opacity(0.32)) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func editorRow(_ label: String, text: Binding<String>) -> some View {
        GridRow {
            rowLabel(label)
            TextField(label, text: text)
                .labelsHidden()
                .textFieldStyle(.plain)
                .padding(8)
                .background(.background, in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.secondary.opacity(0.32)) }
        }
    }

    private func rowLabel(_ label: String) -> some View {
        Text(label)
            .font(.callout.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}

private struct EditorSection<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 19, design: .serif))
                .foregroundStyle(LibraryStyle.citation)
            content
        }
    }
}
