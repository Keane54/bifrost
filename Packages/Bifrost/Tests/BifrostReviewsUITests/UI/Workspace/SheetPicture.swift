import AppKit
import BifrostLook
import BifrostTestSupport
import SwiftUI
import Testing

// A sheet over a picture of the review window, for the tests that save pictures.
@MainActor
enum SheetPicture {
    // As macOS puts it, at the middle under the bar, over a darker window. width: of the window, in
    // points. ready: waits until everything's in the sheet.
    static func image(
        of sheet: some View, over back: CGImage, width: CGFloat, ready: () async -> Void = {}
    ) async throws -> CGImage {
        let view = NSHostingView(rootView: sheet)
        view.frame = NSRect(origin: .zero, size: view.fittingSize)
        let window = NSWindow(
            contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        window.layoutIfNeeded()
        await ready()
        window.layoutIfNeeded()
        let front = try #require(Snapshot.image(of: view, background: NSColor(Look.page.color)))
        let scale = CGFloat(back.width) / width
        let size = CGSize(width: view.frame.width * scale, height: view.frame.height * scale)
        let context = try #require(
            CGContext(
                data: nil, width: back.width, height: back.height, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let whole = CGRect(x: 0, y: 0, width: back.width, height: back.height)
        context.draw(back, in: whole)
        context.setFillColor(CGColor(gray: 0, alpha: 0.45))
        context.fill(whole)
        context.draw(
            front,
            in: CGRect(
                x: (whole.width - size.width) / 2, y: whole.height - size.height - 52 * scale,
                width: size.width, height: size.height))
        return try #require(context.makeImage())
    }
}
