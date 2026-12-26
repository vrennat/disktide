import AppKit
import SwiftUI

@main enum Icon {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let dest = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        for points in [16, 32, 128, 256, 512] {
            for scale in 1...2 {
                let side = CGFloat(points)
                let renderer = ImageRenderer(content: TideMark().padding(side * 0.07).frame(width: side, height: side))
                renderer.scale = CGFloat(scale)
                guard let image = renderer.cgImage,
                      let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                else { throw CocoaError(.fileWriteUnknown) }
                let suffix = scale == 1 ? "" : "@2x"
                try data.write(to: dest.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
            }
        }
    }
}
