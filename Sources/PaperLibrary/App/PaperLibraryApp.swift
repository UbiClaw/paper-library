import AppUpdates
import SwiftUI

@main
struct PaperLibraryApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = LibraryStore.shared
    @StateObject private var updateController = UpdateController.shared

    var body: some Scene {
        WindowGroup("") {
            ContentView()
                .environmentObject(store)
                .task {
                    store.prepareManagedLibraryIfNeeded()
                }
        }
        .defaultSize(width: 1280, height: 780)
        .windowResizability(.contentMinSize)
        .commands {
            ProductCommands(slug: "paper-library", settings: LibrarySettingsView.show,
                            check: updateController.checkForUpdates)

            CommandGroup(after: .newItem) {
                Button("Reload Catalog") {
                    store.reload()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!store.hasLibrary)

                Button("Set Up Automation…") {
                    store.presentAutomationSetup()
                }
                .disabled(!store.hasLibrary || store.isSettingUpAutomation)

                Divider()

                Button("Show PDF Folder") {
                    store.revealPapers()
                }

                Button("Show App Storage") {
                    store.revealStorage()
                }

                Button("Show Recently Deleted") {
                    store.revealRecentlyDeleted()
                }
                .disabled(!store.hasLibrary || store.isChangingLibraryFolder)
            }
        }
    }
}

struct LibrarySettingsView: View {
    private static let settingsWindow = ProductSettingsWindow()

    static func show() {
        settingsWindow.show("Paper Library") {
            LibrarySettingsView().environmentObject(LibraryStore.shared)
        }
    }

    @EnvironmentObject private var store: LibraryStore
    @StateObject private var updates = UpdateController.shared
    @AppStorage(LibraryAppearance.preferenceKey) private var prefersDark: Bool?
    @AppStorage(CatalogSort.preferenceKey) private var sort = CatalogSort.dateAdded
    @AppStorage("showKeyFigure") private var showKeyFigure = true
    @State private var showsPrompts = false

    var body: some View {
        ProductSettings("Paper Library", slug: "paper-library",
                        automatic: Binding(get: { updates.automaticallyChecksForUpdates }, set: updates.setAutomaticChecks),
                        available: updates.isPackagedApp, check: updates.checkForUpdates,
                        permissionKeywords: "라이브러리 파일 폴더 접근 Documents",
                        restoreGeneral: { prefersDark = nil }, panes: [
            ProductSettingsPane("library", "라이브러리", symbol: "books.vertical.fill",
                                summary: "논문 저장 폴더, 목록 정렬, 대표 그림 표시를 관리합니다.",
                                keywords: "저장 폴더 논문 목록 정렬 Figure 대표 그림 Finder", restore: {
                    sort = .dateAdded
                    showKeyFigure = true
                }) { librarySettings },
            ProductSettingsPane("ai", "AI 설정", symbol: "sparkles",
                                summary: "논문을 정리하고 요약하는 AI 모델과 프롬프트를 설정합니다.",
                                keywords: "Codex Claude 프롬프트 모델 추론 강도 요약 언어 CLI 자동 정리") {
                ProductSettingsGroup { OrganizerSettingsPopover(inSettings: true) { showsPrompts = true } }
            },
        ]) {
            ProductSettingsGroup {
                ProductAppearancePicker(dark: $prefersDark, lightPreview: LibraryStyle.preview(.light),
                                        darkPreview: LibraryStyle.preview(.dark))
                    .onChange(of: prefersDark) { _, dark in LibraryAppearance.apply(dark: dark) }
            }
        } permissions: {
            PermissionGuide("라이브러리 폴더 접근", reason: "선택한 폴더에 논문 PDF와 카탈로그를 읽고 쓰는 데 필요해요.") {
                ProductSettingsStatus(store.hasLibrary ? "저장 폴더 사용 가능" : store.needsDocumentsPermission ? "허용 필요" : "저장 위치 확인 필요",
                                      state: store.hasLibrary ? .ready : .needsAttention)
            } actions: {
                Button("시스템 설정 열기", action: store.openDocumentsSettings)
            }
        }
        .sheet(isPresented: $showsPrompts) {
            if let library = store.libraryURL {
                LibraryPromptEditor(library: library) { showsPrompts = false }
            }
        }
    }

    private var librarySettings: some View {
        Group {
            ProductSettingsGroup("저장 위치") {
                if let folder = store.libraryFolder {
                    Text(folder.path(percentEncoded: false)).font(.callout).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                }
                HStack {
                    Button("폴더 선택…", action: store.chooseLibraryFolder)
                    Button("Finder에서 열기", action: store.openLibraryFolder).disabled(!store.hasLibrary)
                    Spacer()
                    Button("최근 삭제 보기", action: store.revealRecentlyDeleted).disabled(!store.hasLibrary)
                }
                if store.isChangingLibraryFolder {
                    ProgressView("라이브러리 폴더 준비 중…").controlSize(.small)
                } else if let error = store.libraryFolderError {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
            }
            ProductSettingsGroup("논문 보기") {
                Picker("목록 정렬", selection: $sort) {
                    ForEach(CatalogSort.allCases) { option in Text(option.rawValue).tag(option) }
                }
                ProductSettingsSwitch("대표 그림 표시", isOn: $showKeyFigure)
            }
        }
    }
}

@MainActor
enum LibraryWindowFactory {
    static func make(store: LibraryStore) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        let hosting = NSHostingView(rootView: ContentView().environmentObject(store))
        hosting.sizingOptions = [.minSize]
        window.contentView = hosting
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }
}
