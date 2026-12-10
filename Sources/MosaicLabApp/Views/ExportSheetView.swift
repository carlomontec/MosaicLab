import SwiftUI
import MosaicLabKit
#if os(macOS)
import AppKit
#endif

public struct ExportSheetView: View {
    @EnvironmentObject private var viewModel: MosaicViewModel
    @Environment(\.dismiss) private var dismiss
    
    public init() {}
    
    public var body: some View {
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
                #if os(macOS)
                .pickerStyle(.radioGroup)
                #else
                .pickerStyle(.inline)
                #endif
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
                #if os(macOS)
                .pickerStyle(.radioGroup)
                #else
                .pickerStyle(.inline)
                #endif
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
            
            #if os(macOS)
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
            #endif
            
            HStack {
                Button("Cancel") {
                    dismiss()
                }
                
                Spacer()
                
                Button(action: startExport) {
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
    
    private static func label(for format: MosaicExportFormat) -> String {
        switch format {
        case .heic: return "HEIC (Recommended)"
        case .avif: return "AVIF (Modern AV1)"
        case .png: return "PNG (Lossless)"
        case .jpeg: return "JPEG (Universal)"
        }
    }
    
    private func startExport() {
        let width = viewModel.exportIsCustom ? viewModel.exportCustomWidth : viewModel.exportPreset
        let format = viewModel.exportFormat
        dismiss()
        #if os(macOS)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            viewModel.presentSavePanelAndExport(outputWidth: width, format: format)
        }
        #endif
    }
}
