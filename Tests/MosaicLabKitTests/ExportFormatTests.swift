import Testing
import Foundation
import CoreGraphics
import ImageIO
@testable import MosaicLabKit

@Suite("Export formats")
struct ExportFormatTests {
    @Test("PNG and JPEG are always offered")
    func baselineFormats() {
        let supported = MosaicExportFormat.supported
        #expect(supported.contains(.png))
        #expect(supported.contains(.jpeg))
    }
    
    /// Every format the export sheet lists must really produce a file on this machine.
    @Test("Every offered format can actually be written")
    func offeredFormatsWrite() throws {
        let image = TestImages.solid((200, 80, 40), width: 32, height: 32)
        for format in MosaicExportFormat.supported {
            let data = NSMutableData()
            let dest = try #require(CGImageDestinationCreateWithData(data, format.typeIdentifier as CFString, 1, nil), "\(format)")
            CGImageDestinationAddImage(dest, image, nil)
            #expect(CGImageDestinationFinalize(dest), "\(format) failed to encode")
            #expect(data.length > 0, "\(format) wrote nothing")
        }
    }
}
