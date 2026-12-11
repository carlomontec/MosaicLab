import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension UTType {
    public static var mosaicLabProjectType: UTType {
        UTType("com.carlomontec.mosaiclab.project")
            ?? UTType(filenameExtension: "mosaiclab", conformingTo: .zip)
            ?? .zip
    }
}

public struct MosaicProjectFileDocument: FileDocument {
    public static var readableContentTypes: [UTType] { [.mosaicLabProjectType, .zip, .json] }
    public static var writableContentTypes: [UTType] { [.mosaicLabProjectType] }
    
    public let archiveURL: URL?
    
    public init(archiveURL: URL?) {
        self.archiveURL = archiveURL
    }
    
    public init(configuration: ReadConfiguration) throws {
        self.archiveURL = nil
    }
    
    public func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        guard let url = archiveURL else {
            return FileWrapper(regularFileWithContents: Data())
        }
        return try FileWrapper(url: url, options: .immediate)
    }
}

public struct ExportedImageFileDocument: FileDocument {
    public static var readableContentTypes: [UTType] { [.image, .heic, .png, .jpeg, .data] }
    public static var writableContentTypes: [UTType] {
        [UTType.heic, UTType.png, UTType.jpeg, UTType("public.avif"), UTType.data].compactMap { $0 }
    }
    
    public let fileURL: URL?
    
    public init(fileURL: URL?) {
        self.fileURL = fileURL
    }
    
    public init(configuration: ReadConfiguration) throws {
        self.fileURL = nil
    }
    
    public func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        guard let url = fileURL else {
            return FileWrapper(regularFileWithContents: Data())
        }
        return try FileWrapper(url: url, options: .immediate)
    }
}

extension Color {
    public static var platformCanvasBackground: Color {
        #if os(macOS)
        return Color(NSColor.underPageBackgroundColor)
        #else
        return Color(uiColor: .systemGroupedBackground)
        #endif
    }
    
    public static var platformControlBackground: Color {
        #if os(macOS)
        return Color(NSColor.controlBackgroundColor)
        #else
        return Color(uiColor: .secondarySystemBackground)
        #endif
    }
    
    public static var platformWindowBackground: Color {
        #if os(macOS)
        return Color(NSColor.windowBackgroundColor)
        #else
        return Color(uiColor: .systemBackground)
        #endif
    }
}
