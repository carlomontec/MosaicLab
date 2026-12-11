import Foundation
import CoreGraphics

#if os(macOS)
import AppKit
public typealias PlatformImage = NSImage
public typealias PlatformColor = NSColor
#elseif os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
import UIKit
import CoreImage
public typealias PlatformImage = UIImage
public typealias PlatformColor = UIColor
#endif

extension PlatformImage {
    /// Platform-agnostic bridge to CGImage, normalizing UIImage orientation and CIImage-backed images on iOS.
    public var cgImageBridge: CGImage? {
        #if os(macOS)
        return cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        if imageOrientation == .up, let cg = cgImage {
            return cg
        }
        if size.width > 0, size.height > 0 {
            let format = UIGraphicsImageRendererFormat()
            format.scale = max(1.0, scale)
            format.opaque = false
            let rendered = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                draw(in: CGRect(origin: .zero, size: size))
            }
            if let cg = rendered.cgImage {
                return cg
            }
        }
        if let ci = ciImage {
            return CIContext(options: nil).createCGImage(ci, from: ci.extent)
        }
        return cgImage
        #endif
    }
}

