import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif
import MosaicLabKit

public struct MainWindowView: View {
    @EnvironmentObject private var viewModel: MosaicViewModel
    #if !os(macOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    
    public init() {}
    
    public var body: some View {
        ZStack {
            #if os(macOS)
            HSplitView {
                SidebarView()
                    .frame(minWidth: 280, idealWidth: 320, maxWidth: 380)
                
                MosaicCanvasView()
                    .frame(minWidth: 500, minHeight: 450)
            }
            .toolbar {
                macOSToolbarContent
            }
            .popover(item: $viewModel.selectedTile) { tile in
                TileDetailPopover(tile: tile) {
                    viewModel.selectedTile = nil
                }
                .environmentObject(viewModel)
            }
            #else
            if horizontalSizeClass == .compact {
                compactNavigationBody
            } else {
                regularNavigationBody
            }
            #endif
        }
        .overlay {
            if viewModel.isExporting {
                ZStack {
                    Color.black.opacity(0.35)
                        .ignoresSafeArea()
                    
                    VStack(spacing: 14) {
                        Text(viewModel.statusMessage)
                            .font(.headline)
                            .multilineTextAlignment(.center)
                        
                        ProgressView(value: viewModel.exportProgress, total: 1.0)
                            .progressViewStyle(.linear)
                        
                        HStack {
                            Text("Rendering and writing mosaic to disk...")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                            Text("\(Int(viewModel.exportProgress * 100))%")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                        }
                        
                        Button("Cancel") {
                            viewModel.cancelExport()
                        }
                        .keyboardShortcut(.cancelAction)
                    }
                    .padding(24)
                    .frame(maxWidth: 360)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.platformWindowBackground)
                            .shadow(color: Color.black.opacity(0.2), radius: 10, y: 5)
                    )
                }
                .transition(.opacity)
                .allowsHitTesting(true)
            } else if viewModel.isLoadingProject {
                ZStack {
                    Color.black.opacity(0.4)
                        .ignoresSafeArea()
                    
                    VStack(spacing: 14) {
                        HStack(spacing: 12) {
                            ProgressView()
                                .controlSize(.regular)
                            
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Loading \(viewModel.loadingProjectName)...")
                                    .font(.headline)
                                    .foregroundColor(.primary)
                                Text("Reconstructing mosaic geometry & matching records")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                        }
                        
                        ProgressView(value: viewModel.projectLoadingProgress, total: 1.0)
                            .progressViewStyle(.linear)
                        
                        // Progress Logging Console
                        ScrollViewReader { proxy in
                            ScrollView {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(Array(viewModel.projectLoadingLogs.enumerated()), id: \.offset) { idx, log in
                                        LoadingLogRowView(
                                            idx: idx,
                                            log: log,
                                            isLast: idx == viewModel.projectLoadingLogs.count - 1,
                                            isLoading: viewModel.projectLoadingProgress < 1.0
                                        )
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                            }
                            .frame(height: 120)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color.platformControlBackground.opacity(0.85))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
                            )
                            .onChange(of: viewModel.projectLoadingLogs.count) { newCount in
                                if newCount > 0 {
                                    withAnimation {
                                        proxy.scrollTo(newCount - 1, anchor: .bottom)
                                    }
                                }
                            }
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: 460)
                    .background(
                        RoundedRectangle(cornerRadius: 14)
                            .fill(Color.platformWindowBackground)
                            .shadow(color: Color.black.opacity(0.25), radius: 14, y: 6)
                    )
                }
                .transition(.opacity)
                .allowsHitTesting(true)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: viewModel.isExporting)
        .animation(.easeInOut(duration: 0.2), value: viewModel.isLoadingProject)
        .sheet(isPresented: $viewModel.isExportSheetPresented) {
            ExportSheetView()
                .environmentObject(viewModel)
        }
        .sheet(isPresented: $viewModel.isAboutPresented) {
            AboutView()
        }
        .sheet(isPresented: $viewModel.isSettingsPresented) {
            SettingsView(showsDoneButton: true)
                .environmentObject(viewModel)
        }
        #if !os(macOS)
        .onChange(of: horizontalSizeClass) { newSize in
            if newSize != .compact {
                viewModel.isControlsSheetPresented = false
            }
        }
        #endif
        .alert("Clear Matched Tiles?", isPresented: Binding(
            get: {
                #if os(macOS)
                return viewModel.showingLayoutChangeWarning
                #else
                return viewModel.showingLayoutChangeWarning && !viewModel.isControlsSheetPresented
                #endif
            },
            set: { newValue in
                if !newValue { viewModel.showingLayoutChangeWarning = false }
            }
        )) {
            Button("Save As New Project...") {
                viewModel.saveAsBeforeLayoutChange()
            }
            Button("Discard Matches & Change", role: .destructive) {
                viewModel.confirmLayoutChange()
            }
            Button("Cancel", role: .cancel) {
                viewModel.cancelLayoutChange()
            }
        } message: {
            let matches = viewModel.matchedTilesCount
            let diskMsg = viewModel.currentProjectURL != nil ? "\n\nYour saved project file on disk (“\(viewModel.currentProjectURL!.lastPathComponent)”) will remain untouched unless you choose to overwrite it." : ""
            Text("Modifying \(viewModel.pendingLayoutDescription) will regenerate all tile shapes and discard \(matches) matched photos.\(diskMsg)")
        }
        .alert("Overwrite Existing Project?", isPresented: $viewModel.showingOverwriteSavedWarning) {
            Button("Save As New Project...") {
                viewModel.saveProjectAsPrompt()
            }
            Button("Overwrite", role: .destructive) {
                if let url = viewModel.currentProjectURL {
                    viewModel.hasDiscardedMatchesFromSavedFile = false
                    viewModel.saveProject(to: url)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let filename = viewModel.currentProjectURL?.lastPathComponent ?? "the file"
            Text("The project file “\(filename)” on disk has previously matched tiles, but your current workspace has regenerated tiles without matches.\n\nOverwriting will replace the file on disk with the current empty grid.")
        }
        .alert("Save Changes?", isPresented: $viewModel.showingUnsavedChangesAlert) {
            Button("Save") {
                viewModel.saveAndContinuePendingAction()
            }
            Button("Don't Save", role: .destructive) {
                viewModel.discardAndContinuePendingAction()
            }
            Button("Cancel", role: .cancel) {
                viewModel.cancelPendingUnsavedAction()
            }
        } message: {
            Text("Your mosaic has \(viewModel.matchedTilesCount) matched tiles that haven't been saved to a project file.")
        }
        #if !os(macOS)
        .background(
            Color.clear
                .fileImporter(
                    isPresented: $viewModel.isProjectImporterPresented,
                    allowedContentTypes: [.mosaicLabProjectType, UTType(filenameExtension: "macosaix"), .json, .zip].compactMap { $0 },
                    allowsMultipleSelection: false
                ) { result in
                    if case .success(let urls) = result, let url = urls.first {
                        viewModel.openProject(from: url)
                    }
                }
        )
        .background(
            Color.clear
                .fileExporter(
                    isPresented: $viewModel.isProjectExporterPresented,
                    document: viewModel.pendingProjectDocument,
                    contentType: .mosaicLabProjectType,
                    defaultFilename: viewModel.pendingProjectDefaultFilename
                ) { result in
                    viewModel.handleProjectExporterResult(result)
                }
                .onChange(of: viewModel.isProjectExporterPresented) { presented in
                    if !presented {
                        viewModel.handleProjectExporterDismissed()
                    }
                }
        )
        #endif
    }
    
    #if os(macOS)
    @ToolbarContentBuilder
    private var macOSToolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button(action: {
                viewModel.requestOpenProjectPrompt()
            }) {
                Image(systemName: "folder")
            }
            .help("Open Project (⌘O)")
            .disabled(viewModel.isExporting)
            
            Button(action: {
                viewModel.saveProject()
            }) {
                Image(systemName: "square.and.arrow.down")
            }
            .help("Save Project (⌘S)")
            .disabled(viewModel.targetCGImage == nil || viewModel.isExporting)
            
            Button(action: {
                viewModel.isAboutPresented = true
            }) {
                Image(systemName: "info.circle")
            }
            .help("About MosaicLab")
            .disabled(viewModel.isExporting || viewModel.isLoadingProject)
        }
        
        ToolbarItem(placement: .principal) {
            statusPill
        }
        
        ToolbarItemGroup(placement: .primaryAction) {
            Button(action: {
                viewModel.isExportSheetPresented = true
            }) {
                Label("Export...", systemImage: "square.and.arrow.up")
            }
            .disabled(!viewModel.hasCompletedTiles || viewModel.isExporting || viewModel.isLoadingProject)
            .keyboardShortcut("e", modifiers: [.command])
            
            Button(action: {
                viewModel.toggleMatching()
            }) {
                Label(
                    viewModel.isRunning ? (viewModel.isPaused ? "Resume" : "Pause") : "Start",
                    systemImage: viewModel.isRunning ? (viewModel.isPaused ? "play.fill" : "pause.fill") : "play.fill"
                )
            }
            .disabled((!viewModel.canStart && !viewModel.isRunning) || viewModel.isStopping || viewModel.isExporting || viewModel.isLoadingProject)
            .keyboardShortcut("r", modifiers: [.command])

            if viewModel.isRunning {
                Button(action: {
                    viewModel.stopMatching()
                }) {
                    Label(viewModel.isStopping ? "Stopping..." : "Stop", systemImage: "stop.fill")
                }
                .keyboardShortcut(".", modifiers: [.command])
                .disabled(viewModel.isStopping || viewModel.isExporting || viewModel.isLoadingProject)
            }
        }
    }
    #endif
    
    @ViewBuilder
    private var statusPill: some View {
        HStack(spacing: 8) {
            if (viewModel.isRunning && !viewModel.isPaused) || viewModel.isExporting || viewModel.isLoadingProject {
                ProgressView()
                    .controlSize(.small)
            }
            Text(viewModel.statusMessage)
                .font(.callout)
                .fontWeight(.medium)
                .foregroundColor(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(Color.platformControlBackground.opacity(0.85))
                .shadow(color: Color.black.opacity(0.08), radius: 2, y: 1)
        )
    }
    
    #if !os(macOS)
    @ViewBuilder
    private var projectActionsMenu: some View {
        Menu {
            Button {
                viewModel.requestNewProject()
            } label: {
                Label("New Project", systemImage: "doc.badge.plus")
            }
            .disabled(viewModel.isExporting || viewModel.isLoadingProject)
            
            Button {
                viewModel.requestOpenProjectPrompt()
            } label: {
                Label("Open Project...", systemImage: "folder")
            }
            .disabled(viewModel.isExporting || viewModel.isLoadingProject)
            
            if !viewModel.recentProjectURLs.isEmpty {
                Menu("Open Recent") {
                    ForEach(viewModel.recentProjectURLs, id: \.self) { url in
                        Button(url.lastPathComponent) {
                            viewModel.requestOpenProject(from: url)
                        }
                    }
                    Divider()
                    Button("Clear Recent", role: .destructive) {
                        viewModel.clearRecentProjects()
                    }
                }
            }
            
            Divider()
            
            Button {
                viewModel.saveProject()
            } label: {
                Label("Save Project", systemImage: "square.and.arrow.down")
            }
            .disabled(viewModel.targetCGImage == nil || viewModel.isExporting || viewModel.isLoadingProject)
            
            Button {
                viewModel.saveProjectAsPrompt()
            } label: {
                Label("Save Project As...", systemImage: "square.and.arrow.down.on.square")
            }
            .disabled(viewModel.targetCGImage == nil || viewModel.isExporting || viewModel.isLoadingProject)
            
            Divider()
            
            Button {
                viewModel.isSettingsPresented = true
            } label: {
                Label("Cache Settings...", systemImage: "gearshape")
            }
            
            Button {
                viewModel.isAboutPresented = true
            } label: {
                Label("About MosaicLab", systemImage: "info.circle")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
    }
    
    @ViewBuilder
    private var compactNavigationBody: some View {
        NavigationStack {
            MosaicCanvasView()
                .navigationTitle(viewModel.currentProjectURL?.lastPathComponent ?? "MosaicLab")
                .navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .top) {
                    HStack(spacing: 8) {
                        statusPill
                        if viewModel.targetCGImage != nil && viewModel.candidateItems.isEmpty {
                            Button("Add Photos") {
                                viewModel.isControlsSheetPresented = true
                            }
                            .font(.caption)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                }
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button {
                            viewModel.isControlsSheetPresented = true
                        } label: {
                            Label("Controls", systemImage: "slider.horizontal.3")
                        }
                        .disabled(viewModel.isExporting || viewModel.isLoadingProject)
                    }
                    
                    ToolbarItemGroup(placement: .navigationBarTrailing) {
                        Button {
                            viewModel.toggleMatching()
                        } label: {
                            Image(systemName: viewModel.isRunning ? (viewModel.isPaused ? "play.fill" : "pause.fill") : "play.fill")
                        }
                        .disabled((!viewModel.canStart && !viewModel.isRunning) || viewModel.isStopping || viewModel.isExporting || viewModel.isLoadingProject)
                        
                        if viewModel.isRunning {
                            Button {
                                viewModel.stopMatching()
                            } label: {
                                Image(systemName: "stop.fill")
                            }
                            .disabled(viewModel.isStopping || viewModel.isExporting || viewModel.isLoadingProject)
                        }
                        
                        Button {
                            viewModel.isExportSheetPresented = true
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .disabled(!viewModel.hasCompletedTiles || viewModel.isExporting || viewModel.isLoadingProject)
                        
                        projectActionsMenu
                    }
                }
        }
        .sheet(isPresented: $viewModel.isControlsSheetPresented) {
            NavigationStack {
                SidebarView()
                    .navigationTitle("Mosaic Controls")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") {
                                viewModel.isControlsSheetPresented = false
                            }
                        }
                    }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .alert("Clear Matched Tiles?", isPresented: Binding(
                get: { viewModel.showingLayoutChangeWarning && viewModel.isControlsSheetPresented },
                set: { newValue in
                    if !newValue { viewModel.showingLayoutChangeWarning = false }
                }
            )) {
                Button("Save As New Project...") {
                    viewModel.saveAsBeforeLayoutChange()
                }
                Button("Discard Matches & Change", role: .destructive) {
                    viewModel.confirmLayoutChange()
                }
                Button("Cancel", role: .cancel) {
                    viewModel.cancelLayoutChange()
                }
            } message: {
                let matches = viewModel.matchedTilesCount
                let diskMsg = viewModel.currentProjectURL != nil ? "\n\nYour saved project file on disk (“\(viewModel.currentProjectURL!.lastPathComponent)”) will remain untouched unless you choose to overwrite it." : ""
                Text("Modifying \(viewModel.pendingLayoutDescription) will regenerate all tile shapes and discard \(matches) matched photos.\(diskMsg)")
            }
        }
        .sheet(item: $viewModel.selectedTile) { tile in
            TileDetailPopover(tile: tile) {
                viewModel.selectedTile = nil
            }
            .environmentObject(viewModel)
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
    }
    
    @ViewBuilder
    private var regularNavigationBody: some View {
        NavigationSplitView {
            SidebarView()
                .navigationTitle("MosaicLab")
                .navigationBarTitleDisplayMode(.inline)
        } detail: {
            MosaicCanvasView()
                .navigationTitle(viewModel.currentProjectURL?.lastPathComponent ?? "MosaicLab")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        projectActionsMenu
                    }
                    
                    ToolbarItem(placement: .principal) {
                        statusPill
                    }
                    
                    ToolbarItemGroup(placement: .navigationBarTrailing) {
                        Button {
                            viewModel.isExportSheetPresented = true
                        } label: {
                            Label("Export...", systemImage: "square.and.arrow.up")
                        }
                        .disabled(!viewModel.hasCompletedTiles || viewModel.isExporting || viewModel.isLoadingProject)
                        
                        Button {
                            viewModel.toggleMatching()
                        } label: {
                            Label(
                                viewModel.isRunning ? (viewModel.isPaused ? "Resume" : "Pause") : "Start",
                                systemImage: viewModel.isRunning ? (viewModel.isPaused ? "play.fill" : "pause.fill") : "play.fill"
                            )
                        }
                        .disabled((!viewModel.canStart && !viewModel.isRunning) || viewModel.isStopping || viewModel.isExporting || viewModel.isLoadingProject)
                        
                        if viewModel.isRunning {
                            Button {
                                viewModel.stopMatching()
                            } label: {
                                Label(viewModel.isStopping ? "Stopping..." : "Stop", systemImage: "stop.fill")
                            }
                            .disabled(viewModel.isStopping || viewModel.isExporting || viewModel.isLoadingProject)
                        }
                    }
                }
        }
        .popover(item: $viewModel.selectedTile) { tile in
            TileDetailPopover(tile: tile) {
                viewModel.selectedTile = nil
            }
            .environmentObject(viewModel)
        }
    }
    #endif
}

// Extension to allow MosaicTile in .popover(item:)
extension MosaicTile: Identifiable {
    public var id: Int {
        return self.geometry.tileIndex
    }
}

private struct LoadingLogRowView: View {
    let idx: Int
    let log: String
    let isLast: Bool
    let isLoading: Bool
    
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            if isLast && isLoading {
                Image(systemName: "arrow.right.circle.fill")
                    .foregroundColor(.accentColor)
                    .font(.caption2)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(.green)
                    .font(.caption2)
            }
            Text(log)
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(isLast ? .primary : .secondary)
        }
        .id(idx)
    }
}
