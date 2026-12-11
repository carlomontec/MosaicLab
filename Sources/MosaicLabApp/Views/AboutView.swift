import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

public struct AboutView: View {
    @Environment(\.dismiss) private var dismiss
    
    public init() {}
    
    public var body: some View {
        #if os(macOS)
        aboutContent
            .padding(26)
            .frame(width: 480)
        #else
        NavigationStack {
            ScrollView {
                aboutContent
                    .padding(20)
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity)
            }
            .navigationTitle("About MosaicLab")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
        #endif
    }
    
    @ViewBuilder
    private var aboutContent: some View {
        VStack(spacing: 20) {
            // App Icon
            #if os(macOS)
            if let iconImage = NSImage(named: NSImage.applicationIconName) {
                Image(nsImage: iconImage)
                    .resizable()
                    .frame(width: 80, height: 80)
                    .shadow(color: .black.opacity(0.15), radius: 6, x: 0, y: 3)
            }
            #else
            if let iconImage = UIImage(named: "AppIcon") {
                Image(uiImage: iconImage)
                    .resizable()
                    .frame(width: 80, height: 80)
                    .cornerRadius(18)
                    .shadow(color: .black.opacity(0.15), radius: 6, x: 0, y: 3)
            } else {
                Image(systemName: "photo.on.rectangle.angled")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 64, height: 64)
                    .foregroundColor(.accentColor)
            }
            #endif
            
            // Header
            VStack(spacing: 4) {
                Text("MosaicLab")
                    .font(.title2)
                    .fontWeight(.bold)
                
                Text("Version \(Self.appVersionLabel) • Apple Silicon Native")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            
            Divider()
            
            // Description & Credits
            VStack(alignment: .leading, spacing: 14) {
                Text("A native tool for creating high-resolution photomosaics using modern computer vision and image processing algorithms.")
                    .font(.callout)
                    .foregroundColor(.primary)
                
                VStack(alignment: .leading, spacing: 4) {
                    Text("Inspiration:")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundColor(.secondary)
                    Text("Inspired by Frank M. Midgley's classic Mac OS X software MacOSaiX (2002–2007).")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                
                VStack(alignment: .leading, spacing: 4) {
                    Text("Engineering:")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundColor(.secondary)
                    #if os(macOS)
                    Text("Engineered by Carlo Monjaraz-Tec (2026) using native macOS technologies:")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    #else
                    Text("Engineered by Carlo Monjaraz-Tec (2026) using native Apple Silicon technologies:")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    #endif
                    
                    VStack(alignment: .leading, spacing: 2) {
                        bulletPoint("Adaptive quadtree subdivision (Julia range & color divergence) with 2:1 neighbor balancing")
                        bulletPoint("Edge-aware directional matching using 8-bin Sobel HOG gradient histograms")
                        bulletPoint("Reinhard statistical color transfer in OKLab perceptual color space")
                        bulletPoint("Multi-threaded asynchronous solver with real-time memory safety check")
                        bulletPoint("Native Apple Photos (PhotoKit) and local folder source pooling")
                        bulletPoint("Uniform grid and adaptive multi-scale quadtree tessellations")
                    }
                    .padding(.top, 2)
                    .padding(.leading, 6)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            
            Divider()
            
            // Footer & Link
            HStack {
                if let url = URL(string: "https://github.com/carlomontec/MosaicLab") {
                    Link(destination: url) {
                        Label("GitHub Project", systemImage: "link")
                    }
                }
                
                Spacer()
                
                #if os(macOS)
                Button("OK") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .controlSize(.regular)
                #endif
            }
        }
    }
    
    private static var appVersionLabel: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0.3.0"
        if let build = info?["CFBundleVersion"] as? String, !build.isEmpty {
            return "\(short) (\(build))"
        }
        return short
    }

    private func bulletPoint(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text("•")
                .font(.caption)
                .foregroundColor(.secondary)
            Text(text)
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }
}
