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

    /// 2-D codes only: 1-D barcode detection can misfire on striped or tabular content, and a false hit
    /// must not get in the way of the text.
    static let codeSymbologies: [VNBarcodeSymbology] = [.qr, .aztec, .dataMatrix, .pdf417]

    /// Blocking; call it off the main thread.
    static func read(_ image: CGImage) throws -> Result {
        let textRequest = VNRecognizeTextRequest()
        textRequest.recognitionLevel = .accurate
        textRequest.usesLanguageCorrection = true
        textRequest.automaticallyDetectsLanguage = true

        let codeRequest = VNDetectBarcodesRequest()
        codeRequest.symbologies = codeSymbologies

        try VNImageRequestHandler(cgImage: image, options: [:]).perform([textRequest, codeRequest])

        // Sort top-to-bottom (Vision's normalized Y has 0 at the bottom), then left-to-right
        let sortedText = (textRequest.results ?? []).sorted { a, b in
            let yDiff = abs(a.boundingBox.midY - b.boundingBox.midY)
            if yDiff > 0.018 {
                return a.boundingBox.midY > b.boundingBox.midY
            }
            return a.boundingBox.minX < b.boundingBox.minX
        }
        let lines = sortedText.compactMap { $0.topCandidates(1).first?.string }

        var result = Result(codes: [], lines: lines)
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
