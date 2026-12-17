import CoreGraphics
import Foundation
import Vision

/// Reads text and 2-D codes (QR, Aztec, Data Matrix, PDF417) from an image, for Extract Text (⌘⇧2) and
/// pinned screenshots.
enum VisionReader {
    struct Result: Equatable {
        /// Contents of the 2-D codes found, top to bottom.
        var codes: [String]
        /// Recognized text lines in reading order.
        var lines: [String]
        /// Whether every code found is a QR code (for the confirmation message).
        var allCodesAreQR = true
    }

    struct Line: Equatable {
        let text: String
        /// In pixels from the top left corner of the image.
        let box: CGRect
    }

    /// 2-D codes only: 1-D barcode detection can misfire on striped or tabular content, and a false hit
    /// must not get in the way of the text.
    static let codeSymbologies: [VNBarcodeSymbology] = [.qr, .aztec, .dataMatrix, .pdf417]

    /// Blocking; call it off the main thread. `scale` is how many pixels of the image make a point.
    static func read(_ image: CGImage, scale: CGFloat) throws -> Result {
        let codeRequest = VNDetectBarcodesRequest()
        codeRequest.symbologies = codeSymbologies

        let lines: [Line]
        if LargePictureReader.isNeeded(for: image, scale: scale) {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([codeRequest]) // Finds them at any size
            lines = try LargePictureReader(image: image, scale: scale).read()
        } else {
            let reader = LineReader(image: image, scale: scale)
            lines = try reader.read(reader.bounds, size: scale, alongWith: [codeRequest]).map { Line(text: $0.text.string, box: $0.box) }
        }

        var result = Result(codes: [], lines: inReadingOrder(lines).map(\.text))
        for code in (codeRequest.results ?? []).sorted(by: { $0.boundingBox.midY > $1.boundingBox.midY }) {
            guard let payload = code.payloadStringValue, !payload.isEmpty, !result.codes.contains(payload) else {
                continue
            }
            result.codes.append(payload)
            if code.symbology != .qr {
                result.allCodesAreQR = false
            }
        }
        return result
    }

    /// Row by row from the top, and from left to right in a row: the lines whose middles are less than half a line apart.
    static func inReadingOrder(_ lines: [Line]) -> [Line] {
        var rows: [[Line]] = []
        for line in lines.sorted(by: { $0.box.midY < $1.box.midY }) {
            if let first = rows.last?.first, line.box.midY - first.box.midY < min(line.box.height, first.box.height) / 2 {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        return rows.flatMap { row in row.sorted { $0.box.minX < $1.box.minX } }
    }

    /// What goes on the clipboard, and the confirmation message; nil if nothing was found.
    /// A selection that is mostly a code (at most a few caption lines) gives the code's content. One with
    /// more text gives the text, followed by the code's content, so neither is lost.
    static func clipboardContent(for result: Result) -> (text: String, message: String)? {
        let text = result.lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let codesText = result.codes.joined(separator: "\n")

        if !result.codes.isEmpty && (result.lines.count <= 3 || text.isEmpty) {
            return (codesText, codeMessage(for: result))
        }
        guard !text.isEmpty else { return nil }

        let count = result.lines.count
        let linesMessage = "✓ Copied \(count) \(count == 1 ? "line" : "lines") (OCR)"
        if result.codes.isEmpty {
            return (text, linesMessage)
        }
        return (text + "\n\n" + codesText, linesMessage + " and a code")
    }

    private static func codeMessage(for result: Result) -> String {
        if result.codes.count > 1 {
            return "✓ Copied \(result.codes.count) codes"
        }
        let kind = result.allCodesAreQR ? "QR code" : "code"
        let scheme = URL(string: result.codes[0])?.scheme?.lowercased()
        return scheme == "http" || scheme == "https" ? "✓ Copied link from \(kind)" : "✓ Copied \(kind) content"
    }
}
