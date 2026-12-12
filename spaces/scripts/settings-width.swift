// Run after --render with the default palette and with a light palette.
// swift scripts/settings-width.swift /path/to/renders/{setup,setup-windows}.png
import AppKit

func fail(_ reason: String) -> Never {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(1)
}

// Eight points below the top, the sidebar and pane are uninterrupted fields.
// An oversized row below the fold can move this edge even at the top of the scroll view.
func check(_ file: URL) {
    guard let png = try? Data(contentsOf: file), let image = NSBitmapImageRep(data: png) else {
        fail("Cannot read \(file.path)")
    }
    let scale = CGFloat(image.pixelsWide) / 760
    guard scale >= 1, CGFloat(image.pixelsHigh) == 560 * scale else { fail("Unexpected size for \(file.path)") }
    let y = Int((8 * scale).rounded())
    guard let first = image.colorAt(x: 0, y: y),
          let edge = (1..<image.pixelsWide).first(where: { image.colorAt(x: $0, y: y) != first }) else {
        fail("No sidebar boundary in \(file.path)")
    }
    let expected = 190 * scale
    guard abs(CGFloat(edge) - expected) <= 1 else {
        fail("\(file.path) has a sidebar edge at pixel \(edge), expected \(expected)")
    }
    print("\(file.path) sidebar edge at pixel \(edge)")
}

guard CommandLine.arguments.count > 1 else { fail("Pass one or more standard Settings render files.") }
for path in CommandLine.arguments.dropFirst() { check(URL(fileURLWithPath: path)) }
