import SwiftUI
#if os(macOS)
import AppKit
#else
import PhotosUI
#endif
import UniformTypeIdentifiers

public struct TargetImageWell: View {
    @EnvironmentObject private var viewModel: MosaicViewModel
    #if !os(macOS)
    @State private var selectedPhotoItem: PhotosPickerItem?
    #endif
    
    public init() {}
    
    public var body: some View {
        VStack(spacing: 8) {
            if let img = viewModel.targetSwiftUIImage {
                ZStack(alignment: .topTrailing) {
                    img
                        .resizable()
                        .scaledToFit()
                        .grayscale(viewModel.colorMetric == .monochrome ? 1.0 : 0.0)
                        .frame(maxHeight: 140)
                        .cornerRadius(6)
                        .shadow(color: .black.opacity(0.15), radius: 3, x: 0, y: 1)
                    
                    Button(action: {
                        viewModel.proposeLayoutChange(description: "Clear Target Image") {
                            viewModel.targetImageURL = nil
                            viewModel.targetCGImage = nil
                            viewModel.targetResolutionText = "No image loaded"
                            viewModel.engine = nil
                            viewModel.totalTilesCount = 0
                            viewModel.matchedTilesCount = 0
                            viewModel.statusMessage = "Target image cleared."
                        }
                    }) {
                        Image(systemName: "xmark.circle.fill")
                            .symbolRenderingMode(.hierarchical)
                            .foregroundColor(.secondary)
                            .font(.title3)
                    }
                    .buttonStyle(.plain)
                    .padding(4)
                }
                
                Text(viewModel.targetResolutionText)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "photo.badge.plus")
                        .font(.system(size: 28))
                        .foregroundColor(.accentColor)
                    
                    #if os(macOS)
                    Text("Drop target image here")
                        .font(.callout)
                        .fontWeight(.medium)
                    #else
                    Text("Select a target photo")
                        .font(.callout)
                        .fontWeight(.medium)
                    #endif
                    
                    Text("Supports HEIC, AVIF, JPEG, PNG, WebP, TIFF")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    
                    #if os(macOS)
                    Button("Choose Picture...") {
                        selectTargetImage()
                    }
                    .controlSize(.small)
                    .padding(.top, 2)
                    #else
                    HStack(spacing: 8) {
                        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                            Label("Photos", systemImage: "photo.on.rectangle")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        
                        Button {
                            viewModel.isTargetFileImporterPresented = true
                        } label: {
                            Label("Files", systemImage: "folder")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.top, 2)
                    #endif
                }
                .frame(maxWidth: .infinity)
                .frame(height: 120)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(
                            viewModel.isTargetDropTargeted ? Color.accentColor : Color.secondary.opacity(0.3),
                            style: StrokeStyle(lineWidth: viewModel.isTargetDropTargeted ? 2 : 1, dash: [5])
                        )
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(viewModel.isTargetDropTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
                        )
                )
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $viewModel.isTargetDropTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let fileURL = url else { return }
                DispatchQueue.main.async {
                    let ext = fileURL.pathExtension.lowercased()
                    if ext == "mosaiclab" || ext == "macosaix" {
                        viewModel.openProject(from: fileURL)
                    } else {
                        viewModel.proposeLayoutChange(description: "New Target Image (\(fileURL.lastPathComponent))") {
                            viewModel.setTargetImage(from: fileURL)
                        }
                    }
                }
            }
            return true
        }
        #if !os(macOS)
        .onChange(of: selectedPhotoItem) { newItem in
            guard let item = newItem else { return }
            selectedPhotoItem = nil
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                    await MainActor.run {
                        viewModel.proposeLayoutChange(description: "New Target Photo") {
                            viewModel.setTargetImage(data: data, suggestedFilename: "target.\(ext)")
                        }
                    }
                }
            }
        }
        .fileImporter(
            isPresented: $viewModel.isTargetFileImporterPresented,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                viewModel.proposeLayoutChange(description: "New Target Image (\(url.lastPathComponent))") {
                    viewModel.importTargetImageFromFiles(url)
                }
            }
        }
        #endif
    }
    
    private func selectTargetImage() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        
        var types: [UTType] = [.image, .heic, .jpeg, .png, .tiff]
        if let hifType = UTType(filenameExtension: "hif") {
            types.append(hifType)
        }
        if let avifType = UTType(filenameExtension: "avif") {
            types.append(avifType)
        }
        if let webpType = UTType(filenameExtension: "webp") {
            types.append(webpType)
        }
        panel.allowedContentTypes = types
        panel.prompt = "Choose Target"
        
        if panel.runModal() == .OK, let url = panel.url {
            viewModel.proposeLayoutChange(description: "New Target Image (\(url.lastPathComponent))") {
                viewModel.setTargetImage(from: url)
            }
        }
        #else
        viewModel.isTargetFileImporterPresented = true
        #endif
    }
}
