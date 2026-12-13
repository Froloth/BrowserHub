internal import CoreImage
internal import Foundation

/// The pairing link as a QR code in the terminal.
enum RemoteQRCode {
    /// The modules of a QR code for `text`, rows from the top; true is a dark module. The generator's own margin
    /// is cut off: ``render(_:quietZone:colored:)`` adds the quiet zone.
    static func modules(for text: String) -> [[Bool]]? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let image = filter.outputImage else { return nil }
        let width = Int(image.extent.width)
        let height = Int(image.extent.height)
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 255, count: width * height)
        CIContext(options: [.useSoftwareRenderer: true]).render(
            image, toBitmap: &pixels, rowBytes: width, bounds: image.extent, format: .L8, colorSpace: nil)
        let rows = (0..<height).map { row in (0..<width).map { pixels[row * width + $0] < 128 } }
        return trimmed(rows)
    }

    /// The rows and columns between the first and the last dark module.
    private static func trimmed(_ rows: [[Bool]]) -> [[Bool]]? {
        let dark = rows.indices.filter { rows[$0].contains(true) }
        let columns = (rows.first?.indices ?? 0..<0).filter { column in rows.contains { $0[column] } }
        guard let top = dark.first, let bottom = dark.last, let left = columns.first, let right = columns.last else {
            return nil
        }
        return rows[top...bottom].map { Array($0[left...right]) }
    }

    /// Two module rows per text line with half blocks, surrounded by a light quiet zone. With `colored` the
    /// code is drawn black on white whatever the terminal's theme; without it, dark modules are the blocks.
    static func render(_ modules: [[Bool]], quietZone: Int = 2, colored: Bool) -> String {
        let width = (modules.first?.count ?? 0) + 2 * quietZone
        let blank = [Bool](repeating: false, count: width)
        let padding = [[Bool]](repeating: blank, count: quietZone)
        let side = [Bool](repeating: false, count: quietZone)
        var rows = padding + modules.map { side + $0 + side } + padding
        if rows.count % 2 == 1 { rows.append(blank) }
        let lines = stride(from: 0, to: rows.count, by: 2).map { index in
            String(zip(rows[index], rows[index + 1]).map(Self.halfBlock))
        }
        guard colored else { return lines.joined(separator: "\n") }
        return lines.map { "\u{1B}[30;107m" + $0 + "\u{1B}[0m" }.joined(separator: "\n")
    }

    private static func halfBlock(_ top: Bool, _ bottom: Bool) -> Character {
        switch (top, bottom) {
        case (true, true): "█"
        case (true, false): "▀"
        case (false, true): "▄"
        case (false, false): " "
        }
    }
}
