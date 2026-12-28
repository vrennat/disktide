import Foundation
import ImageIO
import UniformTypeIdentifiers

// Pictures in the terminal: the Kitty graphics protocol where the terminal
// answers for it, half-block characters otherwise. Every command sets q=2 so
// that nothing but the first query is answered.

struct CellSize: Equatable, Sendable {
    var width = 8
    var height = 16
}

enum TerminalGraphics {
    static let queryID = 31
    static let query = "\u{1B}_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\u{1B}\\"

    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    // Image data goes in chunks of at most 4096 encoded bytes.
    static func transmit(_ png: Data, id: Int) -> String {
        let encoded = Array(png.base64EncodedString().utf8)
        var result = ""
        var start = 0
        while start < encoded.count {
            let end = min(encoded.count, start + 4096)
            let control = start == 0 ? "a=t,f=100,i=\(id),q=2," : "q=2,"
            result += "\u{1B}_G\(control)m=\(end < encoded.count ? 1 : 0);"
                + String(decoding: encoded[start..<end], as: UTF8.self) + "\u{1B}\\"
            start = end
        }
        return result
    }

    // Naming only one side keeps the picture's shape. Placing with the same
    // placement number again moves it without flicker.
    static func place(id: Int, column: Int, row: Int, fit: (columns: Int, rows: Int, byWidth: Bool)) -> String {
        let side = fit.byWidth ? "c=\(fit.columns)" : "r=\(fit.rows)"
        return "\u{1B}[\(row + 1);\(column + 1)H\u{1B}_Ga=p,i=\(id),p=1,\(side),C=1,q=2\u{1B}\\"
    }

    static func delete(id: Int) -> String { "\u{1B}_Ga=d,d=I,i=\(id),q=2\u{1B}\\" }

    // The cells a picture covers inside a box, keeping its shape.
    static func fit(width: Int, height: Int, columns: Int, rows: Int, cell: CellSize)
        -> (columns: Int, rows: Int, byWidth: Bool) {
        let boxWidth = Double(columns * cell.width), boxHeight = Double(rows * cell.height)
        let w = Double(max(1, width)), h = Double(max(1, height))
        let byWidth = boxWidth / w <= boxHeight / h
        let scale = min(boxWidth / w, boxHeight / h)
        return (max(1, min(columns, Int((w * scale / Double(cell.width)).rounded()))),
                max(1, min(rows, Int((h * scale / Double(cell.height)).rounded()))), byWidth)
    }

    // The fallback: each cell shows two pixels, like the ring chart.
    static func blocks(_ image: CGImage, columns: Int, rows: Int, palette: TerminalPalette) -> [String] {
        let width = columns, height = rows * 2
        guard width > 0, height > 0, let context = FilePreview.bitmap(width: width, height: height) else { return [] }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return [] }
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        func color(_ x: Int, _ y: Int) -> UInt32 {
            let i = (y * width + x) * 4
            return UInt32(pixels[i]) << 16 | UInt32(pixels[i + 1]) << 8 | UInt32(pixels[i + 2])
        }
        return (0..<rows).map { row in
            (0..<columns).map { column in
                palette.code(color(column, row * 2)) + palette.code(color(column, row * 2 + 1), background: true) + "▀"
            }.joined() + "\u{1B}[0m"
        }
    }
}
