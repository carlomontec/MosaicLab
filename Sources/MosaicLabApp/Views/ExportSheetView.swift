import SwiftUI
import MosaicLabKit
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

public struct ExportSheetView: View {
    @EnvironmentObject private var viewModel: MosaicViewModel
    @Environment(\.dismiss) private var dismiss
    #if !os(macOS)
    @State private var isExportFileExporterPresented = false
    #endif
    
    public init() {}
    
    public var body: some View {
        #if os(macOS)
        macOSBody
        #else
        iOSBody
        #endif
    }
    
    #if os(macOS)
    private var macOSBody: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Export Photomosaic")
                .font(.headline)
            
            VStack(alignment: .leading, spacing: 8) {
                Text("Resolution Preset")
                    .font(.subheadline)
                    .fontWeight(.medium)
                
                Picker("Resolution", selection: $viewModel.exportPreset) {
                    Text("Standard HD (2400 px)").tag(2400)
                    Text("High Resolution (3000 px)").tag(3000)
                    Text("4K UHD (3840 px)").tag(3840)
                    Text("Print Poster (6000 px)").tag(6000)
                    Text("Custom...").tag(-1)
                }
                .pickerStyle(.radioGroup)
                .onChange(of: viewModel.exportPreset) { val in
                    viewModel.exportIsCustom = (val == -1)
                }
                
                if viewModel.exportIsCustom {
                    HStack {
                        Text("Custom Width:")
                            .font(.caption)
                        TextField("Pixels", value: $viewModel.exportCustomWidth, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                        Text("px")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.top, 4)
                }
            }
            
            VStack(alignment: .leading, spacing: 8) {
                Text("File Format")
                    .font(.subheadline)
                    .fontWeight(.medium)
                
                // Only formats this Mac can actually write are offered (AVIF encoding is not
                // available on every macOS version).
                Picker("Format", selection: $viewModel.exportFormat) {
                    ForEach(MosaicExportFormat.supported, id: \.self) { format in
                        Text(Self.label(for: format)).tag(format.rawValue)
                    }
                }
                .pickerStyle(.radioGroup)
            }
            
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Include tile outlines", isOn: $viewModel.exportIncludesOutlines)
                    .disabled(viewModel.strokeWidth <= 0)
                Text(viewModel.strokeWidth > 0
                     ? String(format: "%g px %@ lines between tiles. Showing or hiding them on the canvas doesn't change this.", viewModel.strokeWidth, viewModel.strokeColor == "white" ? "white" : "dark")
                     : "Outlines are off. Set a width under Tile Outlines in the sidebar to add them.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            
            if let error = viewModel.exportErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundColor(.red)
            }
            
            HStack(spacing: 8) {
                Button(action: {
                    viewModel.copyCLICommandToClipboard()
                }) {
                    Label("Copy CLI Command", systemImage: "terminal")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(viewModel.targetImageURL == nil)
                
                Button(action: {
                    viewModel.exportCLIConfigPrompt()
                }) {
                    Label("Save .toml Config...", systemImage: "doc.text")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(viewModel.targetImageURL == nil)
            }
            
            HStack {
                Button("Cancel") {
                    dismiss()
                }
                
                Spacer()
                
                Button(action: startMacOSExport) {
                    Text("Choose Destination & Export...")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 380)
        .onAppear {
            // Fall back to PNG if the remembered format can't be written on this Mac.
            if MosaicExportFormat(rawValue: viewModel.exportFormat)?.isSupported != true {
                viewModel.exportFormat = MosaicExportFormat.png.rawValue
            }
            // Start from what the canvas shows; the user can still change it here.
            viewModel.exportIncludesOutlines = viewModel.showTileOutlines && viewModel.strokeWidth > 0
        }
    }
    
    private func startMacOSExport() {
        let width = viewModel.exportIsCustom ? viewModel.exportCustomWidth : viewModel.exportPreset
        let format = viewModel.exportFormat
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            viewModel.presentSavePanelAndExport(outputWidth: width, format: format)
        }
    }
    #else
    private var maxSafeWidth: Int {
        let size = viewModel.engine?.mosaicSize ?? CGSize(width: 1920, height: 1080)
        return MemoryChecker.maxSafeExportWidth(for: size)
    }
    
    private var requestedWidth: Int {
        let raw = viewModel.exportIsCustom ? viewModel.exportCustomWidth : viewModel.exportPreset
        return max(600, min(raw, maxSafeWidth))
    }
    
    private var exportContentType: UTType {
        switch viewModel.exportFormat.uppercased() {
        case "HEIC": return .heic
        case "AVIF": return UTType("public.avif") ?? .png
        case "JPG", "JPEG": return .jpeg
        default: return .png
        }
    }
    
    private var iOSBody: some View {
        NavigationStack {
            Form {
                Section("Resolution") {
                    Picker("Resolution", selection: $viewModel.exportPreset) {
                        Text("Standard HD (2400 px)").tag(2400)
                        Text("High Resolution (3000 px)").tag(3000)
                        if maxSafeWidth >= 3840 {
                            Text("4K UHD (3840 px)").tag(3840)
                        }
                        if maxSafeWidth >= 6000 {
                            Text("Print Poster (6000 px)").tag(6000)
                        }
                        Text("Custom...").tag(-1)
                    }
                    .pickerStyle(.inline)
                    .onChange(of: viewModel.exportPreset) { val in
                        viewModel.exportIsCustom = (val == -1)
                        viewModel.clearExportedTempFile()
                    }
                    
                    if viewModel.exportIsCustom {
                        HStack {
                            Text("Custom Width:")
                            Spacer()
                            TextField("Pixels", value: $viewModel.exportCustomWidth, format: .number)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 90)
                            Text("px")
                                .foregroundColor(.secondary)
                        }
                    }
                    
                    Text("Device memory-safe ceiling: \(maxSafeWidth) px wide.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                
                Section("Format & Outlines") {
                    Picker("Format", selection: $viewModel.exportFormat) {
                        ForEach(MosaicExportFormat.supported, id: \.self) { format in
                            Text(Self.label(for: format)).tag(format.rawValue)
                        }
                    }
                    .onChange(of: viewModel.exportFormat) { _ in
                        viewModel.clearExportedTempFile()
                    }
                    
                    Toggle("Include tile outlines", isOn: $viewModel.exportIncludesOutlines)
                        .disabled(viewModel.strokeWidth <= 0)
                        .onChange(of: viewModel.exportIncludesOutlines) { _ in
                            viewModel.clearExportedTempFile()
                        }
                    
                    Text(viewModel.strokeWidth > 0
                         ? String(format: "%g px %@ lines between tiles.", viewModel.strokeWidth, viewModel.strokeColor == "white" ? "white" : "dark")
                         : "Outlines are off.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                
                if let error = viewModel.exportErrorMessage {
                    Section {
                        Text(error)
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                }
                
                Section("Export Destination") {
                    if viewModel.isExporting {
                        VStack(alignment: .leading, spacing: 8) {
                            ProgressView(value: viewModel.exportProgress, total: 1.0)
                            HStack {
                                Text("Rendering \(requestedWidth) px...")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Spacer()
                                Text("\(Int(viewModel.exportProgress * 100))%")
                                    .font(.caption)
                                    .monospacedDigit()
                            }
                            Button("Cancel", role: .destructive) {
                                viewModel.cancelExport()
                            }
                        }
                    } else if let tempURL = viewModel.exportedTempFileURL {
                        Button {
                            viewModel.saveExportedFileToPhotos()
                        } label: {
                            HStack {
                                Label(
                                    viewModel.savedToPhotosSuccess ? "Saved to Photos" : "Save to Photos",
                                    systemImage: viewModel.savedToPhotosSuccess ? "checkmark.circle.fill" : "photo.on.rectangle"
                                )
                                if viewModel.isSavingToPhotos {
                                    Spacer()
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(viewModel.isSavingToPhotos)
                        
                        ShareLink(item: tempURL) {
                            Label("Share / AirDrop...", systemImage: "square.and.arrow.up")
                        }
                        
                        Button {
                            isExportFileExporterPresented = true
                        } label: {
                            Label("Save to Files...", systemImage: "folder")
                        }
                    } else {
                        Button {
                            viewModel.renderExportToTempFile(
                                outputWidth: requestedWidth,
                                format: viewModel.exportFormat,
                                saveToPhotosWhenDone: true
                            )
                        } label: {
                            Label("Render & Save to Photos", systemImage: "photo.on.rectangle.angled")
                        }
                        
                        Button {
                            viewModel.renderExportToTempFile(
                                outputWidth: requestedWidth,
                                format: viewModel.exportFormat,
                                saveToPhotosWhenDone: false
                            )
                        } label: {
                            Label("Render for Share / Files...", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
            .navigationTitle("Export Photomosaic")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                    .disabled(viewModel.isExporting)
                }
            }
            .fileExporter(
                isPresented: $isExportFileExporterPresented,
                document: ExportedImageFileDocument(fileURL: viewModel.exportedTempFileURL),
                contentType: exportContentType,
                defaultFilename: viewModel.exportedTempFileURL?.deletingPathExtension().lastPathComponent ?? "Mosaic"
            ) { result in
                if case .success(let url) = result {
                    viewModel.statusMessage = "Exported to \(url.lastPathComponent)"
                } else if case .failure(let error) = result {
                    viewModel.exportErrorMessage = error.localizedDescription
                }
            }
        }
        .onAppear {
            if MosaicExportFormat(rawValue: viewModel.exportFormat)?.isSupported != true {
                viewModel.exportFormat = MosaicExportFormat.png.rawValue
            }
            if viewModel.exportPreset > maxSafeWidth {
                viewModel.exportPreset = maxSafeWidth >= 3000 ? 3000 : 2400
                viewModel.exportIsCustom = false
            }
            viewModel.exportIncludesOutlines = viewModel.showTileOutlines && viewModel.strokeWidth > 0
        }
        .onDisappear {
            if !viewModel.isExporting {
                viewModel.clearExportedTempFile()
            }
        }
    }
    #endif
    
    private static func label(for format: MosaicExportFormat) -> String {
        switch format {
        case .heic: return "HEIC (Recommended)"
        case .avif: return "AVIF (Modern AV1)"
        case .png: return "PNG (Lossless)"
        case .jpeg: return "JPEG (Universal)"
        }
    }
}
