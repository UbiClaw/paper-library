import AppKit
import AppUpdates
import SwiftUI

struct LibraryHeader<SearchField: View>: View {
    @ViewBuilder let searchField: SearchField
    @State private var showsSettings = false
    @State private var showsPromptEditor = false
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.colorScheme) private var appearance
    @State private var isShowingLibraryCommand = false

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "books.vertical.fill")
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(LibraryStyle.bookcloth)
                Text("Paper Library")
                    .font(.system(size: 23, design: .serif))
            }
                .lineLimit(1)
                .fixedSize()
                .overlay(WindowDragArea())

            searchField
                .frame(minWidth: 160, maxWidth: 360)
                .padding(.leading, 10)
                .layoutPriority(1)

            Spacer(minLength: 8)
                .overlay(WindowDragArea())

            automationAccessory

            Button {
                showsSettings.toggle()
            } label: {
                mastheadAction("AI Settings", icon: "slider.horizontal.3", selected: showsSettings)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("AI Settings")
            .help("Configure the AI provider, model, reasoning, language, and prompts")
            .disabled(!store.hasLibrary || store.isSettingUpAutomation)
            .popover(isPresented: $showsSettings) {
                OrganizerSettingsPopover {
                    showsSettings = false
                    Task { @MainActor in
                        await Task.yield()
                        showsPromptEditor = true
                    }
                }
                    .environmentObject(store)
                    .environment(\.colorScheme, appearance)
                    .productInterfaceScale()
            }

            Button {
                isShowingLibraryCommand.toggle()
            } label: {
                mastheadAction("Edit with \(store.organizerStatus.provider.name)", icon: "message.fill", selected: isShowingLibraryCommand)
            }
            .buttonStyle(.plain)
            .disabled(!store.isAutomationConfigured || store.isSettingUpAutomation)
            .help("Ask \(store.organizerStatus.provider.name) to correct metadata or reorganize papers.")
            .accessibilityLabel("Edit library with \(store.organizerStatus.provider.name)")
            .popover(isPresented: $isShowingLibraryCommand, arrowEdge: .top) {
                LibraryCommandPopover()
                    .environmentObject(store)
                    .environment(\.colorScheme, appearance)
                    .productInterfaceScale()
            }

            ProductSettingsButton("Paper Library", title: "Paper Library Settings", action: LibrarySettingsView.show)
                .buttonStyle(.plain)
                .font(.callout.weight(.medium))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .environment(\.colorScheme, .dark)
        .background(LibraryStyle.masthead)
        .sheet(isPresented: $showsPromptEditor) {
            if let library = store.libraryURL {
                LibraryPromptEditor(library: library) { showsPromptEditor = false }
                    .environment(\.colorScheme, appearance)
                    .productInterfaceScale()
            }
        }
    }

    @ViewBuilder
    private var automationAccessory: some View {
        if store.isAutomationConfigured {
            FinderStatusBadge(status: store.organizerStatus)
        } else {
            Button(action: store.presentAutomationSetup) {
                Label {
                    Text("Set Up Automation")
                } icon: {
                    Image(systemName: "bolt.fill")
                        .foregroundStyle(LibraryStyle.bookcloth)
                }
                .font(.callout.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                .fixedSize()
            }
            .buttonStyle(.plain)
            .disabled(store.isSettingUpAutomation)
            .help("Set up the organizer for PDFs added from Finder.")
        }
    }

    private func mastheadAction(_ title: String, icon: String, selected: Bool) -> some View {
        Label(title, systemImage: icon)
            .font(.callout.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(height: 34)
            .foregroundStyle(.white)
            .background(.white.opacity(selected ? 0.24 : 0.13), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct FinderStatusBadge: View {
    let status: OrganizerStatus

    var body: some View {
        let label = switch status.phase {
        case "processing": "Processing PDFs"
        case "editing": "Updating library"
        default: status.phaseLabel
        }
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
        }
        .padding(.horizontal, 4)
        .fixedSize(horizontal: true, vertical: false)
        .help(status.detailText)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Organizer status: \(status.phaseLabel)")
    }

    private var color: Color {
        guard status.hasRuntimeStatus else { return .gray }
        switch status.phase {
        case "error": return .red
        case "starting", "checking", "queued": return .orange
        case "processing", "editing": return .blue
        default: return .green
        }
    }
}

// AppKit's titlebar drag does not extend into the SwiftUI header. Keep the
// drag target on non-interactive regions so the setting menus remain clickable.
private struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}

    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

private struct LibraryCommandPopover: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var instruction = ""
    @State private var hasInteractedWithEditor = false
    @State private var focusRequest = 0

    private var canSend: Bool {
        !instruction.trimmed.isEmpty && !store.isRunningLibraryCommand && !store.isUpdatingCLI
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "message.fill")
                    .foregroundStyle(.tint)
                Text("Edit Library with \(store.organizerStatus.provider.name)")
                    .font(.headline)
            }

            Text("Describe a metadata correction or how papers should be reorganized. Write in any language.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ZStack(alignment: .topLeading) {
                LibraryCommandTextEditor(text: $instruction, focusRequest: focusRequest) {
                    hasInteractedWithEditor = true
                }
                if instruction.isEmpty && !hasInteractedWithEditor {
                    Text("For example: This paper was published at ICML, not arXiv.\nCreate a Speculative Decoding subcategory and move the relevant papers into it.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(11)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            hasInteractedWithEditor = true
                            focusRequest += 1
                        }
                }
            }
                .frame(height: 112)
                .background(LibraryStyle.navigation, in: RoundedRectangle(cornerRadius: 9))
                .overlay {
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(.secondary.opacity(0.35), lineWidth: 1)
                }

            if store.isRunningLibraryCommand {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("\(store.organizerStatus.activeProvider.name) is reviewing the library…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else if let message = store.libraryCommandMessage {
                ScrollView {
                    Label(message, systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.green)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxHeight: 120)
            } else if let error = store.libraryCommandError {
                ScrollView {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxHeight: 120)
            }

            HStack {
                Button(store.isRunningLibraryCommand ? "Close" : "Cancel") {
                    dismiss()
                }
                .buttonStyle(.bordered)
                Spacer()
                Button("Send") {
                    store.sendLibraryInstruction(instruction)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSend)
            }
        }
        .padding(16)
        .frame(width: 420)
        .background(LibraryStyle.catalogue)
        .tint(LibraryStyle.accent)
        .onAppear {
            store.clearLibraryCommandFeedback()
            hasInteractedWithEditor = !instruction.isEmpty
        }
    }
}

private struct LibraryCommandTextEditor: NSViewRepresentable {
    @Binding var text: String
    let focusRequest: Int
    let onInteraction: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true

        let textView = InteractionTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = false
        textView.drawsBackground = false
        textView.font = .systemFont(ofSize: NSFont.systemFontSize)
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.textContainerInset = NSSize(width: 7, height: 9)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.onInteraction = onInteraction
        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? InteractionTextView else { return }
        textView.onInteraction = onInteraction
        if textView.string != text {
            textView.string = text
        }
        guard context.coordinator.lastFocusRequest != focusRequest else { return }
        context.coordinator.lastFocusRequest = focusRequest
        DispatchQueue.main.async { [weak textView] in
            guard let textView else { return }
            textView.window?.makeFirstResponder(textView)
            textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
            textView.scrollRangeToVisible(textView.selectedRange())
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding private var text: String
        var lastFocusRequest = 0

        init(text: Binding<String>) {
            _text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            text = textView.string
        }
    }

    final class InteractionTextView: NSTextView {
        var onInteraction: (() -> Void)?

        override var undoManager: UndoManager? { nil }

        override func mouseDown(with event: NSEvent) {
            super.mouseDown(with: event)
            DispatchQueue.main.async { [weak self] in
                self?.onInteraction?()
            }
        }
    }
}

struct OrganizerSettingsPopover: View {
    @EnvironmentObject private var store: LibraryStore
    var inSettings = false
    let editPrompts: () -> Void

    private var isBusy: Bool { store.isRefreshingModels || store.isUpdatingCLI }
    private var provider: OrganizerProvider { store.organizerStatus.provider }
    private var readiness: OrganizerCLIReadiness { store.cliReadiness(provider) }
    private var models: [String] {
        let catalog = store.modelCatalog?.models.map(\.id) ?? []
        return provider == .claude ? [provider.modelDefault] + catalog : catalog
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if !inSettings { Text("AI Settings").font(.headline) }
                Spacer()
                Button(action: store.refreshModels) {
                    Label("Refresh models", systemImage: "arrow.clockwise")
                }
                .disabled(isBusy || !store.isAutomationConfigured || readiness.readyPath == nil)
                .help("Reload available models and check for a \(provider.name) CLI update.")
            }
            Text("Used for summaries, new PDFs, and library edits.")
                .font(.callout)
                .foregroundStyle(.secondary)

            if store.isAutomationConfigured {
                OrganizerProviderPicker(selection: Binding(get: { provider }, set: store.selectProvider))
                    .disabled(isBusy || store.isOrganizerWorking)
                if readiness.readyPath == nil {
                    OrganizerCLIStatusView(provider: provider)
                }
            } else {
                Button("Set Up Automation", systemImage: "bolt", action: store.presentAutomationSetup)
                    .buttonStyle(LibraryActionStyle())
            }

            Divider()
            VStack(spacing: 8) {
                SettingMenu(title: "Model", value: store.organizerStatus.model, choices: models,
                            displayName: store.modelDisplayName) {
                    store.updateOrganizerSetting(.model, to: $0)
                }
                SettingMenu(title: "Reasoning", value: store.organizerStatus.reasoning,
                            choices: store.availableReasoningEfforts,
                            displayName: { value in
                                switch value {
                                case "": "Default"
                                case "xhigh": "Extra High"
                                default: value.capitalized
                                }
                            }) {
                    store.updateOrganizerSetting(.reasoning, to: $0)
                }
                SettingMenu(title: "Language", value: store.organizerStatus.language,
                            choices: OrganizerSetting.language.allowedValues, displayName: { $0.capitalized }) {
                    store.updateOrganizerSetting(.language, to: $0)
                }
            }
            .disabled(isBusy || !store.isAutomationConfigured)

            Divider()
            Button("Prompts", systemImage: "text.alignleft", action: editPrompts)
                .buttonStyle(LibraryActionStyle())

            if store.isRefreshingModels || store.isUpdatingCLI {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(store.isUpdatingCLI ? "Updating \(provider.name) CLI…" : "Loading models and checking \(provider.name) CLI…")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }

            if let update = store.cliUpdate, !isBusy {
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(provider.name) CLI update available").font(.callout.weight(.medium))
                        Text("\(update.current) → \(update.latest)")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Update CLI", action: store.updateCLI)
                        .buttonStyle(.borderedProminent)
                        .disabled(store.isOrganizerWorking)
                }
                if store.isOrganizerWorking {
                    Text("The update is available after Paper Organizer finishes.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            if let error = store.modelCatalogError {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if store.isAutomationConfigured, readiness.readyPath != nil, !isBusy,
                      store.modelCatalog == nil || !models.contains(store.organizerStatus.model) {
                Text(store.modelCatalog == nil
                     ? "Refresh models to load the list from \(provider.name) CLI."
                     : "The saved model is unavailable in this CLI. Update \(provider.name) CLI or choose another model.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let message = store.cliUpdateMessage {
                Label(message, systemImage: "checkmark.circle")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(inSettings ? 0 : 18)
        .frame(width: inSettings ? nil : 400)
        .background(inSettings ? Color.clear : LibraryStyle.catalogue)
        .tint(LibraryStyle.accent)
        .task(id: provider) {
            if store.isAutomationConfigured { store.checkCLI(provider) }
        }
        .onChange(of: readiness) {
            if readiness.readyPath != nil && store.modelCatalog == nil { store.refreshModels() }
        }
    }
}

struct LibraryPromptEditor: View {
    let library: URL
    let close: () -> Void

    @State private var selected: LibraryPrompt = .summary
    @State private var defaults: [LibraryPrompt: String] = [:]
    @State private var saved: [LibraryPrompt: String] = [:]
    @State private var drafts: [LibraryPrompt: String] = [:]
    @State private var error: String?
    @State private var didSave = false

    private var canSave: Bool {
        !defaults.isEmpty && drafts != saved && LibraryPrompt.allCases.allSatisfy { kind in
            guard let text = drafts[kind]?.trimmed, !text.isEmpty else { return false }
            return text.utf16.count <= LibraryPrompt.maxLength && !text.contains("\0")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button(drafts == saved ? "Close" : "Cancel", systemImage: "xmark", action: close)
                    .buttonStyle(LibraryActionStyle())
                Spacer()
                Text("Prompts").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(drafts[selected]?.trimmed == defaults[selected] ? "Default" : "Custom")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Prompt", selection: $selected) {
                ForEach(LibraryPrompt.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            TextEditor(text: Binding(
                get: { drafts[selected] ?? "" },
                set: { drafts[selected] = $0; didSave = false }
            ))
            .id(selected)
            .font(.system(.body, design: .monospaced))
            .autocorrectionDisabled()
            .padding(8)
            .scrollContentBackground(.hidden)
            .background(LibraryStyle.paper, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(.secondary.opacity(0.2))
                    .allowsHitTesting(false)
            }
            .frame(height: 300)
            .disabled(defaults.isEmpty)
            .accessibilityLabel(selected.title + " prompt")
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            } else if (drafts[selected]?.utf16.count ?? 0) > LibraryPrompt.maxLength {
                Text("A prompt can be up to 20,000 characters.").font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button("Restore Default") {
                    drafts[selected] = defaults[selected]
                    didSave = false
                }
                .buttonStyle(LibraryActionStyle())
                .disabled(defaults.isEmpty || drafts[selected] == defaults[selected])
                Spacer()
                if didSave {
                    Label("Saved", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                }
                Button("Save", action: save)
                    .buttonStyle(LibraryActionStyle(prominent: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSave)
            }
        }
        .padding(18)
        .frame(width: 620)
        .background(LibraryStyle.catalogue)
        .tint(LibraryStyle.accent)
        .onAppear(perform: load)
    }

    private func load() {
        do {
            let bundled = try LibraryPrompt.defaults()
            let current = try LibraryPrompt.load(in: library, defaults: bundled)
            defaults = bundled
            saved = current
            drafts = current
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() {
        do {
            let normalized = drafts.mapValues { $0.trimmed }
            try LibraryPrompt.save(normalized, defaults: defaults, in: library)
            drafts = normalized
            saved = normalized
            error = nil
            didSave = true
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct SettingMenu: View {
    let title: String
    let value: String
    let choices: [String]
    let displayName: (String) -> String
    let onSelect: (String) -> Void

    var body: some View {
        HStack {
            Text(title).font(.callout.weight(.medium))
            Spacer()
            Menu {
                ForEach(choices, id: \.self) { choice in
                    Button {
                        onSelect(choice)
                    } label: {
                        if choice == value {
                            Label(displayName(choice), systemImage: "checkmark")
                        } else {
                            Text(displayName(choice))
                        }
                    }
                }
            } label: {
                Text(displayName(value))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: 205)
            .menuStyle(.borderedButton)
            .disabled(choices.isEmpty)
            .accessibilityLabel(title)
            .accessibilityValue(displayName(value))
        }
    }
}
