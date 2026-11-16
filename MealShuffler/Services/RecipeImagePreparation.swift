import UIKit
import ImageIO

enum RecipeImagePreparation {
    private static let maximumPixels = 1800
    private static let maximumBytes = 2_000_000

    /// Emits a JPEG in display orientation, at most 1800 px on its longest edge and 2 MB.
    ///
    /// Through ImageIO's thumbnailer rather than a redraw: drawing a 48 MP photo with
    /// `UIImage.draw` decoded the whole bitmap first, about 195 MB, before scaling it down.
    /// The thumbnailer decodes at the target size and applies the orientation itself, and
    /// needs neither the main thread nor UIKit.
    static func prepare(_ data: Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            throw RecipeImportError.unreadableImage
        }
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        guard width > 0, height > 0 else { throw RecipeImportError.unreadableImage }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1

        // Already a small upright JPEG: send it as it is.
        if data.count <= maximumBytes, orientation == 1, max(width, height) <= maximumPixels,
           CGImageSourceGetType(source) as String? == "public.jpeg" { return data }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixels,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw RecipeImportError.unreadableImage
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, "public.jpeg" as CFString, 1, nil) else {
            throw RecipeImportError.unreadableImage
        }
        let encoding: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.75]
        CGImageDestinationAddImage(destination, image, encoding as CFDictionary)
        guard CGImageDestinationFinalize(destination), output.length > 0, output.length <= maximumBytes else {
            throw RecipeImportError.unreadableImage
        }
        return output as Data
    }

    static func orientation(_ value: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch value {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }
}
