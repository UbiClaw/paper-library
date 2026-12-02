import AppUpdates
import SwiftUI

enum CatalogSort: String, CaseIterable, Identifiable {
    case dateAdded = "Date Added"
    case title = "Title"
    case field = "Field"
    case year = "Year"
    case venue = "Venue"
    case presentation = "Presentation"

    var id: String { rawValue }
    static let preferenceKey = "catalogSort"
}

private enum SidebarSelection: Hashable {
    case allPapers
    case category(String)
    case subcategory(category: String, name: String)
}

private enum PaperAction {
    case delete([Paper])
    case summarize([Paper])

    var confirmationTitle: String {
        switch self {
        case .delete:
            "Delete from Library?"
        case .summarize(let papers):
            if papers.count > 1 {
                "Summarize \(papers.count) Papers?"
            } else if papers.first?.summary.trimmed.isEmpty == false {
                "Summarize Again?"
            } else {
                "Summarize Paper?"
            }
        }
    }
}

struct ContentView: View {
    private enum Columns {
        static let sidebar: CGFloat = 190
        static let maximumSidebar: CGFloat = 222
        static let catalog: CGFloat = 310
        static let defaultCatalog: CGFloat = 350
        static let maximumCatalog: CGFloat = 412
        static let detail: CGFloat = 400
        static let divider: CGFloat = 1
        static let dividerHitWidth: CGFloat = 8
        static let minimumWidth = sidebar + catalog + detail + divider * 2
    }

    private enum ResizableColumn {
        case sidebar, catalog

        var resizeLabel: LocalizedStringKey {
            switch self {
            case .sidebar: "Resize collections"
            case .catalog: "Resize paper list"
            }
        }
    }

    @EnvironmentObject private var store: LibraryStore

    @State private var selectedCategory = ""
    @State private var selectedSubcategory = ""
    @State private var expandedCategory: String?
    @State private var selectedFile: String?
    @State private var searchText = ""
    @State private var venueFilter = ""
    @State private var yearFilter = ""
    @State private var trackFilter = ""
    @State private var presentationFilter = ""
    @AppStorage(CatalogSort.preferenceKey) private var sort = CatalogSort.dateAdded
    @AppStorage(ProductInterfaceSize.preferenceKey) private var interfaceSize = ProductInterfaceSize.standard
    @State private var showsFilters = false
    @State private var editingPaper: Paper?
    @State private var previewedFigure: ArXivFigure?
    @State private var isSelecting = false
    @State private var selection: Set<String> = []
    @State private var pendingPaperAction: PaperAction?
    @State private var preferredSidebarWidth = Columns.maximumSidebar
    @State private var preferredCatalogWidth = Columns.defaultCatalog
    @GestureState private var columnDrag: (column: ResizableColumn, offset: CGFloat)?
    @Namespace private var columnResizeSpace

    private var venues: [String] {
        unique(store.papers.map(\.venue))
    }

    private var years: [String] {
        unique(store.papers.map(\.year)).sorted { (Int($0) ?? 0) > (Int($1) ?? 0) }
    }

    private var presentations: [String] {
        let order = ["Oral", "Spotlight", "Poster", "Preprint"]
        return unique(store.papers.map(\.presentationLabel)).sorted {
            (order.firstIndex(of: $0) ?? order.count) < (order.firstIndex(of: $1) ?? order.count)
        }
    }

    private var tracks: [String] {
        unique(store.papers.map(\.track))
    }

    private var filteredPapers: [Paper] {
        let query = searchText.trimmed.foldedForSearch
        let filtered = store.papers.filter { paper in
            (selectedCategory.isEmpty || paper.category == selectedCategory) &&
            (selectedSubcategory.isEmpty || paper.subcategory == selectedSubcategory) &&
            (venueFilter.isEmpty || paper.venue == venueFilter) &&
            (yearFilter.isEmpty || paper.year == yearFilter) &&
            (trackFilter.isEmpty || paper.track == trackFilter) &&
            (presentationFilter.isEmpty || paper.presentationLabel == presentationFilter) &&
            (query.isEmpty || paper.searchableText.contains(query))
        }
        return filtered.sorted { left, right in
            switch sort {
            case .dateAdded:
                return left.addedAt == right.addedAt
                    ? left.title.localizedCaseInsensitiveCompare(right.title) == .orderedAscending
                    : left.addedAt > right.addedAt
            case .title:
                return left.title.localizedCaseInsensitiveCompare(right.title) == .orderedAscending
            case .field:
                return left.category == right.category
                    ? left.title.localizedCaseInsensitiveCompare(right.title) == .orderedAscending
                    : left.category.localizedCaseInsensitiveCompare(right.category) == .orderedAscending
            case .year:
                return left.year == right.year
                    ? left.title.localizedCaseInsensitiveCompare(right.title) == .orderedAscending
                    : (Int(left.year) ?? 0) > (Int(right.year) ?? 0)
            case .venue:
                return left.venue == right.venue
                    ? left.title.localizedCaseInsensitiveCompare(right.title) == .orderedAscending
                    : left.venue.localizedCaseInsensitiveCompare(right.venue) == .orderedAscending
            case .presentation:
                let order = ["Oral", "Spotlight", "Poster", "Preprint"]
                let leftRank = order.firstIndex(of: left.presentationLabel) ?? order.count
                let rightRank = order.firstIndex(of: right.presentationLabel) ?? order.count
                return leftRank == rightRank
                    ? left.title.localizedCaseInsensitiveCompare(right.title) == .orderedAscending
                    : leftRank < rightRank
            }
        }
    }

    private var selectedPaper: Paper? {
        guard let effectiveSelectedFile else { return nil }
        return store.papers.first(where: { $0.file == effectiveSelectedFile })
    }

    private var effectiveSelectedFile: String? {
        if let selectedFile, filteredPapers.contains(where: { $0.file == selectedFile }) {
            return selectedFile
        }
        return filteredPapers.first?.file
    }

    private var listSelection: Binding<String?> {
        Binding(
            get: { effectiveSelectedFile },
            set: { selectedFile = $0 }
        )
    }

    private var sidebarSelection: Binding<SidebarSelection?> {
        Binding(
            get: {
                if selectedCategory.isEmpty {
                    return .allPapers
                }
                if selectedSubcategory.isEmpty {
                    return .category(selectedCategory)
                }
                return .subcategory(category: selectedCategory, name: selectedSubcategory)
            },
            set: { selection in
                guard let selection else { return }
                switch selection {
                case .allPapers:
                    clearFilters()
                case let .category(category):
                    selectedCategory = category
                    selectedSubcategory = ""
                    expandedCategory = category
                case let .subcategory(category, subcategory):
                    selectedCategory = category
                    selectedSubcategory = subcategory
                    expandedCategory = category
                }
            }
        )
    }

    var body: some View {
        Group {
            if !store.hasLibrary {
                storageUnavailableView
            } else {
                libraryView
            }
        }
        .tint(LibraryStyle.accent)
        .disabled(store.isChangingLibraryFolder || previewedFigure != nil)
        .allowsHitTesting(previewedFigure == nil)
        .accessibilityHidden(previewedFigure != nil)
        .blur(radius: previewedFigure == nil ? 0 : 3)
        .overlay {
            if store.isChangingLibraryFolder {
                ProgressView("Preparing library folder…")
                    .padding(18)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .onChange(of: store.libraryURL) {
            clearFilters()
            selectedFile = nil
            editingPaper = nil
            previewedFigure = nil
            pendingPaperAction = nil
            selection.removeAll()
            isSelecting = false
        }
        .alert("Paper Library", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("OK") { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
        .sheet(isPresented: $store.isShowingAutomationSetup) {
            AutomationSetupView()
                .environmentObject(store)
                .productInterfaceScale()
        }
        .overlay(alignment: .bottom) {
            if let notice = store.noticeMessage {
                Text(notice)
                    .font(.callout)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(radius: 8, y: 3)
                    .padding(.bottom, 18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .onTapGesture { store.noticeMessage = nil }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.noticeMessage)
        .overlay {
            if let previewedFigure {
                PaperFigureLightbox(figure: previewedFigure) { self.previewedFigure = nil }
            }
        }
        .onChange(of: store.noticeMessage) { _, message in
            guard message != nil else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(4))
                store.noticeMessage = nil
            }
        }
        .task(id: store.libraryURL) {
            guard store.libraryURL != nil else { return }
            while !Task.isCancelled {
                store.refreshOrganizerStatus()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.retryDocumentsAfterSettings()
        }
        .productInterfaceScale()
        .productMinimumWindowSize(width: max(980, store.hasLibrary ? Columns.minimumWidth * interfaceSize.factor : 0),
                                  height: 640)
    }

    private var storageUnavailableView: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 36, weight: .medium))
                .foregroundStyle(LibraryStyle.accent)
            Text(store.storageAccessError == nil ? "Choose your library folder" : "Library folder unavailable")
                .font(.system(size: 28, weight: .semibold))
            if let message = store.libraryFolderError ?? store.storageAccessError?.localizedDescription {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Button("Choose Folder…", action: store.chooseLibraryFolder)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                if store.needsDocumentsPermission {
                    Button("Open System Settings", action: store.openDocumentsSettings)
                }
                if store.storageAccessError != nil {
                    Button("Try Again", action: store.allowLibraryAccess)
                }
            }
            .controlSize(.large)
        }
        .padding(36).frame(maxWidth: 580, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LibraryStyle.paper)
    }

    private var libraryView: some View {
        VStack(spacing: 0) {
            LibraryHeader { searchField }
            Divider()
            libraryColumns
        }
        .onChange(of: effectiveSelectedFile) { _, file in
            previewedFigure = nil
            if editingPaper?.file != file {
                editingPaper = nil
            }
        }
        .onChange(of: Set(filteredPapers.map(\.file))) { _, visibleFiles in
            selection.formIntersection(visibleFiles)
        }
        .alert(pendingPaperAction?.confirmationTitle ?? "", isPresented: Binding(
            get: { pendingPaperAction != nil },
            set: { if !$0 { pendingPaperAction = nil } }
        ), presenting: pendingPaperAction) { action in
            switch action {
            case .delete(let papers):
                Button("Delete", role: .destructive) {
                    let deleted = store.delete(papers)
                    selection.subtract(deleted)
                    if let file = editingPaper?.file, deleted.contains(file) { editingPaper = nil }
                    if isSelecting, !deleted.isEmpty, selection.isEmpty { isSelecting = false }
                }
            case .summarize(let papers):
                Button("Summarize") { store.summarize(papers) }
                    .keyboardShortcut(.defaultAction)
            }
            Button("Cancel", role: .cancel) {}
        } message: { action in
            switch action {
            case .delete(let papers):
                if papers.count == 1, let paper = papers.first {
                    Text("“\(paper.title)” will be removed from the catalog. Its PDF will go to the Trash or Recently Deleted.")
                } else {
                    Text("\(papers.count) papers will be removed from the catalog. Their PDFs will go to the Trash or Recently Deleted.")
                }
            case .summarize(let papers):
                let provider = store.organizerStatus.provider.name
                if papers.count == 1, let paper = papers.first {
                    Text("\(provider) will update the summary, metadata, and any available key figure for “\(paper.title)”.")
                } else {
                    Text("\(provider) will update the summaries, metadata, and any available key figures for the selected papers.")
                }
            }
        }
    }

    private var libraryColumns: some View {
        GeometryReader { geometry in
            let available = geometry.size.width - 2 * Columns.divider - Columns.detail
            let sidebarMaximum = min(Columns.maximumSidebar, max(Columns.sidebar, available - Columns.catalog))
            let sidebarRange = Columns.sidebar...sidebarMaximum
            let sidebarWidth = columnWidth(.sidebar, preferred: preferredSidebarWidth, range: sidebarRange)
            let catalogMaximum = min(Columns.maximumCatalog, max(Columns.catalog, available - sidebarWidth))
            let catalogRange = Columns.catalog...catalogMaximum
            let catalogWidth = columnWidth(.catalog, preferred: preferredCatalogWidth, range: catalogRange)
            HStack(spacing: 0) {
                sidebar.frame(width: sidebarWidth)
                columnDivider(.sidebar, width: sidebarWidth, preferred: $preferredSidebarWidth, range: sidebarRange)
                    .zIndex(1)
                paperList.frame(width: catalogWidth)
                columnDivider(.catalog, width: catalogWidth, preferred: $preferredCatalogWidth, range: catalogRange)
                    .zIndex(1)
                paperDetail
            }
            .coordinateSpace(name: columnResizeSpace)
        }
    }

    private func columnWidth(_ column: ResizableColumn, preferred: CGFloat, range: ClosedRange<CGFloat>) -> CGFloat {
        let initialWidth = min(preferred, range.upperBound)
        guard let columnDrag, columnDrag.column == column else { return initialWidth }
        return min(range.upperBound, max(range.lowerBound, initialWidth + columnDrag.offset))
    }

    private func columnDivider(_ column: ResizableColumn, width: CGFloat, preferred: Binding<CGFloat>,
                               range: ClosedRange<CGFloat>) -> some View {
        let initialWidth = min(preferred.wrappedValue, range.upperBound)
        return Divider().frame(width: Columns.divider)
            .overlay {
                ColumnResizeTarget()
                    .frame(width: Columns.dividerHitWidth)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named(columnResizeSpace))
                        .updating($columnDrag) { value, drag, _ in
                            drag = (column, value.translation.width)
                        }
                        .onEnded { value in
                            let proposed = initialWidth + value.translation.width
                            preferred.wrappedValue = min(range.upperBound, max(range.lowerBound, proposed))
                        }
                    )
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(column.resizeLabel)
                    .accessibilityValue(Text("\(Int(width.rounded())) points"))
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: preferred.wrappedValue = min(range.upperBound, width + 16)
                        case .decrement: preferred.wrappedValue = max(range.lowerBound, width - 16)
                        @unknown default: break
                        }
                    }
            }
    }

    private var paperDetail: some View {
        Group {
            if let selectedPaper {
                if let editingPaper, editingPaper.file == selectedPaper.file {
                    PaperEditorView(
                        paper: editingPaper,
                        onSave: { edited in
                            let saved = store.save(edited)
                            if saved {
                                self.editingPaper = nil
                                selectedFile = edited.file
                            }
                            return saved
                        },
                        onCancel: { self.editingPaper = nil },
                        onDelete: { pendingPaperAction = .delete([selectedPaper]) }
                    )
                } else {
                    PaperDetailView(
                        paper: selectedPaper,
                        edit: { editingPaper = selectedPaper },
                        delete: { pendingPaperAction = .delete([selectedPaper]) },
                        summarize: { pendingPaperAction = .summarize([selectedPaper]) },
                        enlargeFigure: { previewedFigure = $0 }
                    )
                }
            } else {
                ContentUnavailableView(
                    "Select a Paper",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("Choose a paper from the catalog to see its summary and metadata.")
                )
            }
        }
        .background(LibraryStyle.paper)
        .frame(minWidth: Columns.detail, maxWidth: .infinity, maxHeight: .infinity)
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search titles, authors, and key ideas", text: $searchText, prompt: Text("Search papers"))
                .textFieldStyle(.plain)
                .font(.callout)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear Search")
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 13)
        .frame(height: 42)
        .background(.quaternary.opacity(0.42), in: RoundedRectangle(cornerRadius: 11))
        .overlay {
            RoundedRectangle(cornerRadius: 11)
                .stroke(.separator.opacity(0.55), lineWidth: 1)
        }
    }

    private var catalogControls: some View {
        HStack(spacing: 7) {
            Button {
                showsFilters.toggle()
            } label: {
                Label(filterCount == 0 ? "Filters" : "Filters (\(filterCount))",
                      systemImage: "line.3.horizontal.decrease")
            }
            .buttonStyle(LibraryActionStyle(prominent: filterCount > 0))
            .popover(isPresented: $showsFilters) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Filter papers").font(.headline)
                        Spacer()
                        Button("Done") { showsFilters = false }
                    }
                    Divider()
                    filterPicker("Venue", selection: $venueFilter, options: venues)
                    filterPicker("Year", selection: $yearFilter, options: years)
                    filterPicker("Track", selection: $trackFilter, options: tracks)
                    filterPicker("Presentation", selection: $presentationFilter, options: presentations)
                }
                .padding(18)
                .frame(width: 290)
                .productInterfaceScale()
            }

            Menu {
                Picker("Sort by", selection: $sort) {
                    ForEach(CatalogSort.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Label(sort.rawValue, systemImage: "arrow.up.arrow.down")
                    .font(.callout)
                    .padding(.horizontal, 6)
                    .frame(height: 30)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Sort papers")
            Spacer(minLength: 0)
        }
    }

    private var filterCount: Int {
        [venueFilter, yearFilter, trackFilter, presentationFilter].filter { !$0.isEmpty }.count
    }

    private func filterPicker(_ title: String, selection: Binding<String>, options: [String]) -> some View {
        LabeledContent(title) {
            Menu {
                Picker(title, selection: selection) {
                    Text("All").tag("")
                    ForEach(options, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Text(selection.wrappedValue.isEmpty ? "All" : selection.wrappedValue)
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .frame(maxWidth: 145, alignment: .trailing)
            .accessibilityLabel(title)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Collections")
                .font(.system(size: 21, weight: .regular, design: .serif))
                .padding(.horizontal, 15).padding(.top, 20).padding(.bottom, 12)
            List(selection: sidebarSelection) {
                Label {
                    HStack {
                        Text("All Papers")
                        Spacer()
                        Text("\(store.papers.count)").foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "books.vertical")
                        .foregroundStyle(LibraryStyle.accent)
                }
                .tag(SidebarSelection.allPapers)

                ForEach(store.categories, id: \.name) { category in
                    let subcategories = store.subcategories(in: category.name)

                    HStack(spacing: 7) {
                        Image(systemName: expandedCategory == category.name ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 9)
                            .opacity(subcategories.isEmpty ? 0 : 1)
                        Image(systemName: expandedCategory == category.name && !subcategories.isEmpty ? "folder.fill" : "folder")
                            .foregroundStyle(LibraryStyle.accent)
                        Text(category.name)
                        Spacer()
                        Text("\(category.count)")
                            .foregroundStyle(.secondary)
                    }
                    .tag(SidebarSelection.category(category.name))

                    if expandedCategory == category.name {
                        ForEach(subcategories, id: \.name) { subcategory in
                            HStack(spacing: 7) {
                                Image(systemName: "folder")
                                Text(subcategory.name)
                                Spacer()
                                Text("\(subcategory.count)")
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.leading, 24)
                            .tag(SidebarSelection.subcategory(
                                category: category.name,
                                name: subcategory.name
                            ))
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .frame(maxHeight: .infinity)

            LibrarySidebarFooter(hasPendingEdit: editingPaper != nil)
        }
        .background(LibraryStyle.navigation)
        .onChange(of: selectedCategory) { _, _ in
            selectedFile = filteredPapers.first?.file
        }
        .onChange(of: selectedSubcategory) { _, _ in
            selectedFile = filteredPapers.first?.file
        }
    }

    private var paperList: some View {
        let processingPapers = store.organizerStatus.processingPapers

        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .firstTextBaseline) {
                    Text(selectedSubcategory.isEmpty
                         ? (selectedCategory.isEmpty ? "All papers" : selectedCategory)
                         : selectedSubcategory)
                        .font(.system(size: 18, design: .serif))
                        .lineLimit(2)
                    Spacer()
                    Text(isSelecting ? "\(selection.count) selected" : "\(filteredPapers.count)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(isSelecting ? "\(selection.count) selected" : "\(filteredPapers.count) papers")
                    Button(isSelecting ? "Done" : "Select") {
                        isSelecting.toggle()
                        selection.removeAll()
                    }
                    .buttonStyle(LibraryActionStyle(prominent: isSelecting))
                    .disabled(!isSelecting && filteredPapers.isEmpty)
                }
                if isSelecting {
                    selectionControls
                } else {
                    catalogControls
                }
            }
            .padding(.horizontal, 17)
            .padding(.top, 18).padding(.bottom, 14)
            Divider()
            if filteredPapers.isEmpty && processingPapers.isEmpty {
                if store.papers.isEmpty, !hasActiveFilters {
                    ContentUnavailableView {
                        Label("Add your first paper", systemImage: "doc.badge.plus")
                    } description: {
                        Text("In Finder, right-click a PDF and choose Services → Move to Paper Library. The PDF moves into your waiting queue.")
                    } actions: {
                        if !store.isAutomationConfigured {
                            Button("Set Up Automation") { store.presentAutomationSetup() }
                                .buttonStyle(.borderedProminent)
                        } else {
                            Button("Open Finder") { NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser) }
                                .buttonStyle(.bordered)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView {
                        Label("No matching papers", systemImage: "magnifyingglass")
                    } description: {
                        Text("Try a different search or clear the filters to see your library.")
                    } actions: {
                        Button("Clear Search and Filters") { clearFilters() }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if isSelecting {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(filteredPapers) { paper in
                            let selected = selection.contains(paper.file)
                            Button {
                                if selected { selection.remove(paper.file) }
                                else { selection.insert(paper.file) }
                            } label: {
                                HStack(alignment: .center, spacing: 10) {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 16, weight: .medium))
                                        .foregroundStyle(selected ? LibraryStyle.accent : Color.secondary)
                                        .accessibilityHidden(true)
                                    PaperRowView(paper: paper)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(selected ? LibraryStyle.accent.opacity(0.10) : .clear,
                                            in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(paper.title)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
            } else {
                List(selection: listSelection) {
                    if !processingPapers.isEmpty {
                        Section("Processing") {
                            ForEach(processingPapers) { processingPaper in
                                ProcessingPaperRowView(paper: processingPaper)
                            }
                        }
                    }

                    ForEach(filteredPapers) { paper in
                        PaperRowView(paper: paper)
                            .contextMenu {
                                Button("Open PDF") { store.openPDF(paper) }
                                Button("Show in Finder") { store.revealPDF(paper) }
                                Divider()
                                Button("Edit Metadata…") {
                                    selectedFile = paper.file
                                    editingPaper = paper
                                }
                            }
                            .tag(paper.file)
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }
        }
        .background(LibraryStyle.catalogue)
    }

    private var selectionControls: some View {
        let papers = filteredPapers
        let selected = papers.filter { selection.contains($0.file) }
        let allSelected = !papers.isEmpty && selected.count == papers.count
        let isSummarizing = !store.summarizingFiles.isEmpty
        let actionWidth: CGFloat = 128

        let selectAll = Button(allSelected ? "Deselect All" : "Select All",
                               systemImage: allSelected ? "checkmark.circle.fill" : "checkmark.circle") {
            selection = allSelected ? [] : Set(papers.map(\.file))
        }
        .buttonStyle(LibraryActionStyle())
        .disabled(papers.isEmpty)
        .fixedSize(horizontal: true, vertical: false)

        let actions = HStack(spacing: 8) {
            Button(isSummarizing ? "Summarizing…" : "Summarize", systemImage: "sparkles") {
                pendingPaperAction = .summarize(selected)
            }
            .buttonStyle(LibraryActionStyle(width: actionWidth, tint: LibraryStyle.citation))
            .help("Update the summaries, metadata, and key figures for the selected papers with \(store.organizerStatus.provider.name)")
            .disabled(selected.isEmpty || store.isOrganizerWorking || store.isUpdatingCLI)
            Button("Delete", systemImage: "trash", role: .destructive) {
                pendingPaperAction = .delete(selected)
            }
            .buttonStyle(LibraryActionStyle(width: actionWidth))
            .disabled(selected.isEmpty || isSummarizing)
        }

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                selectAll
                Spacer(minLength: 0)
                actions
            }
            VStack(alignment: .leading, spacing: 8) {
                selectAll
                actions.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private var hasActiveFilters: Bool {
        !searchText.isEmpty || !selectedCategory.isEmpty || !selectedSubcategory.isEmpty || !venueFilter.isEmpty ||
            !yearFilter.isEmpty || !trackFilter.isEmpty || !presentationFilter.isEmpty
    }

    private func clearFilters() {
        searchText = ""
        selectedCategory = ""
        selectedSubcategory = ""
        expandedCategory = nil
        venueFilter = ""
        yearFilter = ""
        trackFilter = ""
        presentationFilter = ""
    }

    private func unique(_ values: [String]) -> [String] {
        Array(Set(values.filter { !$0.isEmpty }))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}

private struct ColumnResizeTarget: View {
    var body: some View {
        let target = Color.clear.contentShape(Rectangle())
        if #available(macOS 15, *) {
            target.pointerStyle(.columnResize)
        } else {
            target.onHover { hovering in
                (hovering ? NSCursor.resizeLeftRight : .arrow).set()
            }
        }
    }
}

private struct LibrarySidebarFooter: View {
    @EnvironmentObject private var store: LibraryStore
    let hasPendingEdit: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                if let folder = store.libraryFolder {
                    HStack(spacing: 0) {
                        Button(action: store.openLibraryFolder) {
                            folderLabel(folder)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open Library Folder in Finder")
                        .accessibilityValue(folder.path)
                        .help("Open in Finder\n\(folder.path)")

                        Rectangle()
                            .fill(LibraryStyle.accent.opacity(0.18))
                            .frame(width: 1, height: 22)
                            .accessibilityHidden(true)

                        Button(action: chooseFolder) {
                            Image(systemName: "arrow.left.arrow.right")
                                .font(.callout.weight(.medium))
                                .foregroundStyle(LibraryStyle.accent)
                                .frame(width: 32, height: 38)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Change Library Folder")
                        .help("Change Library Folder…")
                    }
                    .background(LibraryStyle.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                } else {
                    Button("Choose Library Folder…", systemImage: "folder", action: chooseFolder)
                        .buttonStyle(LibraryActionStyle())
                }
                if let message = store.libraryFolderError {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .help(message)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func chooseFolder() {
        if hasPendingEdit {
            store.errorMessage = "Save or cancel the paper edit before changing folders."
        } else {
            store.chooseLibraryFolder()
        }
    }

    private func folderLabel(_ folder: URL) -> some View {
        let parentPath = (folder.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        return HStack(spacing: 8) {
            Image(systemName: "folder")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(LibraryStyle.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(folder.path == "/" ? folder.path : folder.lastPathComponent)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                if folder.path != "/" {
                    Text(parentPath)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "arrow.up.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(LibraryStyle.accent)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}
