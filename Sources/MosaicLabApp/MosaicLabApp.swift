import SwiftUI
#if os(macOS)
import AppKit
import UserNotifications

@MainActor
final class MosaicLabAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    weak var viewModel: MosaicViewModel?
    private var pendingOpenURL: URL?
    private var lastHandledURL: URL?
    private var lastHandledTime: TimeInterval = 0
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
    }
    
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
    
    func setViewModel(_ vm: MosaicViewModel) {
        self.viewModel = vm
        if let pending = pendingOpenURL {
            handleOpenURL(pending)
            pendingOpenURL = nil
        }
    }
    
    func handleOpenURL(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        guard ext == "mosaiclab" || ext == "macosaix" else { return }
        
        let now = ProcessInfo.processInfo.systemUptime
        if lastHandledURL == url && (now - lastHandledTime) < 1.5 {
            return
        }
        lastHandledURL = url
        lastHandledTime = now
        
        if let vm = viewModel {
            vm.requestOpenProject(from: url)
            NSApplication.shared.activate(ignoringOtherApps: true)
        } else {
            pendingOpenURL = url
        }
    }
    
    nonisolated func application(_ sender: NSApplication, openFiles filenames: [String]) {
        for filename in filenames {
            let url = URL(fileURLWithPath: filename)
            Task { @MainActor [weak self] in
                self?.handleOpenURL(url)
                sender.reply(toOpenOrPrint: .success)
            }
        }
    }
    
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            for window in sender.windows {
                window.makeKeyAndOrderFront(nil)
            }
        }
        sender.activate(ignoringOtherApps: true)
        return true
    }
    
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let vm = viewModel, vm.hasUnsavedChanges, vm.matchedTilesCount > 0 else {
            return .terminateNow
        }
        
        let alert = NSAlert()
        alert.messageText = "Save changes before quitting?"
        alert.informativeText = "Your mosaic has \(vm.matchedTilesCount) matched tiles that haven't been saved to a project file."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don't Save")
        alert.addButton(withTitle: "Cancel")
        
        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            vm.saveProject { saved in
                sender.reply(toApplicationShouldTerminate: saved)
            }
            return .terminateLater
        case .alertSecondButtonReturn:
            return .terminateNow
        default:
            return .terminateCancel
        }
    }
}
#else
import UIKit
import UserNotifications
import MosaicLabKit

@MainActor
final class MosaicLabIOSAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    weak var viewModel: MosaicViewModel?
    private var memoryWarningObserver: NSObjectProtocol?
    
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MosaicThumbnailCache.shared.clear()
            ApplePhotosSource.shared.clearCache()
            SourceCandidateCache.shared.clearRAM()
            Task { @MainActor [weak self] in
                self?.viewModel?.handleMemoryWarning()
            }
        }
        return true
    }
    
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
#endif

@main
struct MosaicLabApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(MosaicLabAppDelegate.self) private var appDelegate
    #else
    @UIApplicationDelegateAdaptor(MosaicLabIOSAppDelegate.self) private var appDelegate
    #endif
    @StateObject private var viewModel = MosaicViewModel()
    
    var body: some Scene {
        #if os(macOS)
        Window("MosaicLab", id: "main") {
            MainWindowView()
                .environmentObject(viewModel)
                .frame(minWidth: 960, minHeight: 650)
                .navigationTitle(viewModel.currentProjectURL?.lastPathComponent ?? "MosaicLab")
                .onAppear {
                    appDelegate.setViewModel(viewModel)
                }
                .onOpenURL { url in
                    appDelegate.handleOpenURL(url)
                }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About MosaicLab") {
                    viewModel.isAboutPresented = true
                }
            }
            
            CommandGroup(replacing: .newItem) {
                Button("New Project") {
                    viewModel.requestNewProject()
                }
                .keyboardShortcut("n", modifiers: [.command])
                .disabled(viewModel.isExporting || viewModel.isLoadingProject)
                
                Button("Open Project...") {
                    viewModel.requestOpenProjectPrompt()
                }
                .keyboardShortcut("o", modifiers: [.command])
                .disabled(viewModel.isExporting || viewModel.isLoadingProject)
                
                Menu("Open Recent") {
                    if viewModel.recentProjectURLs.isEmpty {
                        Button("No Recent Projects") {}
                            .disabled(true)
                    } else {
                        ForEach(viewModel.recentProjectURLs, id: \.self) { url in
                            Button(url.lastPathComponent) {
                                viewModel.requestOpenProject(from: url)
                            }
                            .disabled(viewModel.isExporting || viewModel.isLoadingProject)
                        }
                        Divider()
                        Button("Clear Menu") {
                            viewModel.clearRecentProjects()
                        }
                    }
                }
                
                Divider()
                
                Button("Save Project") {
                    viewModel.saveProject()
                }
                .keyboardShortcut("s", modifiers: [.command])
                .disabled(viewModel.targetCGImage == nil || viewModel.isExporting || viewModel.isLoadingProject)
                
                Button("Save Project As...") {
                    viewModel.saveProjectAsPrompt()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(viewModel.targetCGImage == nil || viewModel.isExporting || viewModel.isLoadingProject)
                
                Divider()
                
                Button("Export Mosaic...") {
                    viewModel.isExportSheetPresented = true
                }
                .keyboardShortcut("e", modifiers: [.command])
                .disabled(!viewModel.hasCompletedTiles || viewModel.isExporting || viewModel.isLoadingProject)
                
                Divider()
                
                Button("Copy CLI Command") {
                    viewModel.copyCLICommandToClipboard()
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(viewModel.targetImageURL == nil)
                
                Button("Export CLI Config (.toml)...") {
                    viewModel.exportCLIConfigPrompt()
                }
                .disabled(viewModel.targetImageURL == nil)
            }
            
            CommandGroup(after: .toolbar) {
                Button("Zoom In") {
                    viewModel.zoomIn()
                }
                .keyboardShortcut("=", modifiers: [.command])
                .disabled(viewModel.targetCGImage == nil)
                
                Button("Zoom Out") {
                    viewModel.zoomOut()
                }
                .keyboardShortcut("-", modifiers: [.command])
                .disabled(viewModel.targetCGImage == nil)
                
                Button("Zoom to Fit") {
                    viewModel.zoomToFit()
                }
                .keyboardShortcut("0", modifiers: [.command])
                .disabled(viewModel.targetCGImage == nil)
                
                Divider()
                
                Toggle("Show Tile Outlines", isOn: $viewModel.showTileOutlines)
                    .keyboardShortcut("'", modifiers: [.command])
                    .disabled(viewModel.strokeWidth <= 0)
                
                Divider()
                
                Button("Refresh Canvas Preview") {
                    viewModel.refreshPreview()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(viewModel.isRunning || viewModel.engine == nil)
            }
            
            CommandGroup(replacing: .help) {
                Button("MosaicLab User Manual") {
                    if let url = URL(string: "https://github.com/carlomontec/MosaicLab/blob/main/MANUAL.md") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
        
        Settings {
            SettingsView()
                .environmentObject(viewModel)
        }
        #else
        WindowGroup {
            MainWindowView()
                .environmentObject(viewModel)
                .onAppear {
                    appDelegate.viewModel = viewModel
                }
                .onOpenURL { url in
                    let ext = url.pathExtension.lowercased()
                    if ext == "mosaiclab" || ext == "macosaix" || ext == "json" {
                        viewModel.requestOpenProject(from: url)
                    } else {
                        viewModel.proposeLayoutChange(description: "Open Image (\(url.lastPathComponent))") {
                            viewModel.importTargetImageFromFiles(url)
                        }
                    }
                }
        }
        #endif
    }
}
