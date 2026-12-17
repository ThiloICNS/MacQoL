import Cocoa
import CoreImage

/// The color picker's values, the text and QR code reader, and the ruler, on drawn pictures. Captures nothing.
func testScreenTools() {
    // MARK: The color picker's hex values
    check("sRGB orange", ColorPicker.hexString(for: NSColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1)) == "#FF8000")
    check("black and white", ColorPicker.hexString(for: .init(srgbRed: 0, green: 0, blue: 0, alpha: 1)) == "#000000" && ColorPicker.hexString(for: .init(srgbRed: 1, green: 1, blue: 1, alpha: 1)) == "#FFFFFF")
    check("wide-gamut red is clamped into sRGB", ColorPicker.hexString(for: NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1)) == "#FF0000", ColorPicker.hexString(for: NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1)) ?? "nil")

    if isTranslated {
        skip("reading text and codes", because: "macOS can't do it for Intel programs on Apple silicon")
    } else {
        testReading()
    }
    testRuler()
}

private func testReading() {
    func canvas(_ size: CGSize, _ draw: (CGContext) -> Void) -> CGImage {
        let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(.white); ctx.fill(CGRect(origin: .zero, size: size))
        draw(ctx)
        return ctx.makeImage()!
    }
    func qr(_ text: String, scale: CGFloat = 10) -> CGImage {
        let filter = CIFilter(name: "CIQRCodeGenerator")!
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        let image = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return CIContext().createCGImage(image, from: image.extent)!
    }
    func drawText(_ ctx: CGContext, _ lines: [String], x: CGFloat, topY: CGFloat, size: CGFloat = 40) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        for (i, line) in lines.enumerated() {
            NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.black])
                .draw(at: NSPoint(x: x, y: topY - CGFloat(i + 1) * size * 1.6))
        }
        NSGraphicsContext.restoreGraphicsState()
    }
    let url = "https://example.com/macqol"
    let code = qr(url)
    let qrImage = canvas(CGSize(width: CGFloat(code.width) + 160, height: CGFloat(code.height) + 160)) { ctx in
        ctx.draw(code, in: CGRect(x: 80, y: 80, width: code.width, height: code.height))
    }
    let qrResult = try! VisionReader.read(qrImage)
    check("QR: content read", qrResult.codes == [url] && qrResult.allCodesAreQR, "\(qrResult.codes)")
    let qrCopy = VisionReader.clipboardContent(for: qrResult)
    check("QR: link copied with a link message", qrCopy?.text == url && qrCopy?.message == "✓ Copied link from QR code", qrCopy?.message ?? "nil")

    let textImage = canvas(CGSize(width: 900, height: 260)) { drawText($0, ["Hello World", "Second line here"], x: 40, topY: 250) }
    let textResult = try! VisionReader.read(textImage)
    check("text only: no codes", textResult.codes.isEmpty)
    check("text only: both lines, in order", textResult.lines.map { $0.lowercased() } == ["hello world", "second line here"], "\(textResult.lines)")
    check("text only: copied as text", VisionReader.clipboardContent(for: textResult)?.message == "✓ Copied 2 lines (OCR)")

    let tableImage = canvas(CGSize(width: 900, height: 420)) { ctx in
        ctx.setFillColor(.black)
        for i in 0..<40 where i % 2 == 0 { ctx.fill(CGRect(x: 40 + CGFloat(i) * 8, y: 300, width: CGFloat(4 + i % 3), height: 90)) } // barcode-like stripes
        for row in 0..<6 { ctx.fill(CGRect(x: 40, y: 40 + CGFloat(row) * 40, width: 820, height: 2)) }                       // table rules
        drawText(ctx, ["Q1   1.204   3.55", "Q2   1.377   3.61"], x: 60, topY: 260, size: 28)
    }
    let tableResult = try! VisionReader.read(tableImage)
    check("striped table: no code detected (2-D codes only)", tableResult.codes.isEmpty, "\(tableResult.codes)")

    let smallCode = qr("WIFI:S:Lab;T:WPA;P:secret;;", scale: 6)
    let mixedImage = canvas(CGSize(width: 1300, height: 520)) { ctx in
        drawText(ctx, ["Meeting room 4", "Network: Lab", "Ask at the desk", "for the guest login", "Thanks!"], x: 40, topY: 500, size: 34)
        ctx.draw(smallCode, in: CGRect(x: 1300 - CGFloat(smallCode.width) - 60, y: 60, width: CGFloat(smallCode.width), height: CGFloat(smallCode.height)))
    }
    let mixedResult = try! VisionReader.read(mixedImage)
    let mixedCopy = VisionReader.clipboardContent(for: mixedResult)
    check("text plus QR: text kept, code appended", (mixedCopy?.text.hasPrefix("Meeting room 4") ?? false) && (mixedCopy?.text.hasSuffix("WIFI:S:Lab;T:WPA;P:secret;;") ?? false), "lines \(mixedResult.lines.count), codes \(mixedResult.codes.count)")
    check("text plus QR: message says both", mixedCopy?.message.hasSuffix("and a code") ?? false, mixedCopy?.message ?? "nil")
    check("nothing at all: nil", VisionReader.clipboardContent(for: .init(codes: [], lines: [])) == nil)
}

private func testRuler() {
    // 200 × 100 px snapshot of a 100 × 50 pt screen at 2×: white, with a dark box 101 px wide (x 50…150)
    // and 40 px tall (rows 30…69), i.e. 50.5 × 20 pt
    let w = 200, h = 100
    var rgba = [UInt8](repeating: 255, count: w * h * 4)
    for y in 30...69 {
        for x in 50...150 {
            let i = (y * w + x) * 4
            rgba[i] = 20; rgba[i + 1] = 30; rgba[i + 2] = 40
        }
    }
    let provider = CGDataProvider(data: Data(rgba) as CFData)!
    let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                     space: CGColorSpaceCreateDeviceRGB(),
                     bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                     provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let pixels = ScreenRulerOverlay.PixelBuffer(cgImage: cg)!
    let viewSize = CGSize(width: 100, height: 50)

    let span = ScreenRulerOverlay.edgeSpan(in: pixels, viewSize: viewSize, at: NSPoint(x: 50, y: 25))!
    check("edges: 101 × 40 px measured (50.5 × 20 pt)", span.reading.widthPx == 101 && span.reading.heightPx == 40 && span.reading.widthPt == 50.5)
    check("label shows the measured pixels: \(span.reading.label)", span.reading.label == "51 × 20 pt  (101 × 40 px)")
    check("edge lines sit on the box", span.left == 25 && span.right == 75.5 && span.bottom == 15 && span.top == 35)

    // End to end through the canvas, with synthetic clicks (the canvas reports; nothing touches the pasteboard)
    let host = NSWindow(contentRect: NSRect(origin: .zero, size: viewSize), styleMask: .borderless, backing: .buffered, defer: true)
    let canvas = RulerCanvasView(frame: NSRect(origin: .zero, size: viewSize))
    host.contentView = canvas
    canvas.pixels = pixels
    canvas.scaleFactor = 2
    var copied: [String] = []
    canvas.onFinishMeasurement = { reading, usePixels in copied.append(reading.clipboardText(usePixels: usePixels)) }
    func mouse(_ kind: NSEvent.EventType, _ p: NSPoint, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: kind, location: p, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    canvas.mouseDown(with: mouse(.leftMouseDown, NSPoint(x: 50, y: 25), .option))
    canvas.mouseUp(with: mouse(.leftMouseUp, NSPoint(x: 50, y: 25), .option))
    check("⌥-click on a 50.5 pt wide box copies 101 px (was 102): \(copied.last ?? "nil")", copied.last == "101 × 40 px")
    canvas.mouseDown(with: mouse(.leftMouseDown, NSPoint(x: 50, y: 25), [.option, .capsLock]))
    canvas.mouseUp(with: mouse(.leftMouseUp, NSPoint(x: 50, y: 25), [.option, .capsLock]))
    check("⌥-click with Caps Lock on: same pixels", copied.last == "101 × 40 px")
    canvas.mouseDown(with: mouse(.leftMouseDown, NSPoint(x: 50, y: 25)))
    canvas.mouseUp(with: mouse(.leftMouseUp, NSPoint(x: 50, y: 25)))
    check("plain click copies points: \(copied.last ?? "nil")", copied.last == "51 × 20 pt")
    canvas.mouseDown(with: mouse(.leftMouseDown, NSPoint(x: 10, y: 10), .option))
    canvas.mouseDragged(with: mouse(.leftMouseDragged, NSPoint(x: 40, y: 20), .option))
    canvas.mouseUp(with: mouse(.leftMouseUp, NSPoint(x: 60.5, y: 30.5), .option))
    check("⌥-drag of 50.5 × 20.5 pt copies 101 × 41 px: \(copied.last ?? "nil")", copied.last == "101 × 41 px")

    // Screen edges and points outside the view stay in range
    var inRange = true
    for p in [NSPoint(x: 0, y: 0), NSPoint(x: 100, y: 50), NSPoint(x: -40, y: 900), NSPoint(x: 99.99, y: 0.01)] {
        guard let s = ScreenRulerOverlay.edgeSpan(in: pixels, viewSize: viewSize, at: p) else { inRange = false; continue }
        inRange = inRange && s.left >= 0 && s.right <= 100 && s.bottom >= 0 && s.top <= 50
    }
    check("edge and out-of-view points measure without leaving the snapshot", inRange)
}
