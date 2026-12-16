import AVFoundation
import CoreGraphics

/// A captured window does not always fill its video frame: the rest comes out black.
/// These helpers find the part that holds the picture, so only it is shown.
enum ContentCrop {
    /// Box around the pixels that are not empty, in pixels from the top-left.
    /// `pixels` is 4 bytes per pixel; `filled` looks at one of them.
    private static func bounds(width: Int, height: Int, rowBytes: Int, pixels: UnsafePointer<UInt8>,
                               filled: (UnsafePointer<UInt8>) -> Bool) -> CGRect? {
        var minX = width, maxX = -1, minY = height, maxY = -1
        let step = 2
        for y in stride(from: 0, to: height, by: step) {
            let row = pixels + y * rowBytes
            for x in stride(from: 0, to: width, by: step) where filled(row + x * 4) {
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = y
            }
        }
        guard maxX >= 0 else { return nil }
        return CGRect(x: minX, y: minY, width: min(width, maxX + step) - minX, height: min(height, maxY + step) - minY)
    }

    /// For a frame straight from the screen capture (BGRA).
    static func bounds(of buffer: CVPixelBuffer) -> CGRect? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let pixels = UnsafePointer(base.assumingMemoryBound(to: UInt8.self))
        // Empty space is usually transparent; if the far corner is not, fall back to black.
        let transparent = pixels[(height - 1) * rowBytes + (width - 1) * 4 + 3] == 0
        return bounds(width: width, height: height, rowBytes: rowBytes, pixels: pixels) { p in
            transparent ? p[3] != 0 : (p[0] | p[1] | p[2]) != 0
        }
    }

    /// For a decoded video frame, where black is only nearly zero.
    private static func bounds(of image: CGImage) -> CGRect? {
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = UnsafePointer(data.assumingMemoryBound(to: UInt8.self))
        return bounds(width: width, height: height, rowBytes: width * 4, pixels: pixels) { p in
            p[0] > 6 || p[1] > 6 || p[2] > 6
        }
    }

    /// Fixes window recordings made before the scale of the window's own display was used:
    /// a window on a 1x monitor was saved at the top-left of a frame twice its size.
    static func repair(_ project: inout Project, folder: URL) {
        guard project.crop == nil else { return }
        let asset = AVURLAsset(url: folder.appendingPathComponent(project.screenFile))
        guard let track = asset.tracks(withMediaType: .video).first else { return }
        let frame = track.naturalSize
        guard abs(Double(frame.width) - project.pointWidth * 2) <= 4 else { return }

        let generator = AVAssetImageGenerator(asset: asset)
        var found: CGRect?
        for part in [0.0, 0.25, 0.5, 0.75] {
            let at = CMTime(seconds: project.duration * part, preferredTimescale: 600)
            guard let image = try? generator.copyCGImage(at: at, actualTime: nil),
                  let box = bounds(of: image) else { continue }
            found = found.map { $0.union(box) } ?? box
        }
        guard let box = found else { return }

        // The broken recordings have the picture at the top-left, exactly half as wide.
        guard box.minX < 4, box.minY < 4, abs(Double(box.width) - project.pointWidth) <= 8,
              box.height <= frame.height * 0.62 else {
            project.crop = [0, 0, 1, 1]
            return
        }
        project.crop = [0, 0, Double(box.width / frame.width), Double(box.height / frame.height)]

        // Mouse positions were measured against the window alone. The picture may be taller,
        // with a toolbar above the window.
        let windowHeight = Double(frame.height) / 2
        let height = Double(box.height)
        let extra = max(0, height - windowHeight)
        func y(_ old: Double) -> Double { (extra + old * windowHeight) / height }
        for i in project.mouse.indices { project.mouse[i].y = y(project.mouse[i].y) }
        for i in project.clicks.indices { project.clicks[i].y = y(project.clicks[i].y) }
        for i in project.zooms.indices { project.zooms[i].targetY = y(project.zooms[i].targetY) }
    }
}
