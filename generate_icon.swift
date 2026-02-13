import Cocoa

let size = NSSize(width: 1024, height: 1024)
let image = NSImage(size: size, flipped: false) { rect in
    let path = NSBezierPath(roundedRect: rect.insetBy(dx: 80, dy: 80), xRadius: 180, yRadius: 180)
    
    let gradient = NSGradient(
        starting: NSColor(red: 0.15, green: 0.15, blue: 0.20, alpha: 1.0),
        ending: NSColor(red: 0.08, green: 0.08, blue: 0.12, alpha: 1.0)
    )!
    gradient.draw(in: path, angle: -90)
    
    NSColor(white: 0.3, alpha: 0.5).setStroke()
    path.lineWidth = 4
    path.stroke()
    
    if let symbol = NSImage(systemSymbolName: "terminal", accessibilityDescription: nil) {
        let config = NSImage.SymbolConfiguration(pointSize: 420, weight: .medium)
        let configured = symbol.withSymbolConfiguration(config)!
        let symbolSize = configured.size
        
        let tinted = NSImage(size: symbolSize, flipped: false) { tintRect in
            configured.draw(in: tintRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            NSColor.white.set()
            tintRect.fill(using: .sourceIn)
            return true
        }
        
        let x = (rect.width - symbolSize.width) / 2
        let y = (rect.height - symbolSize.height) / 2
        tinted.draw(
            in: NSRect(x: x, y: y, width: symbolSize.width, height: symbolSize.height),
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0
        )
    }
    
    return true
}

image.isTemplate = false

guard let tiffData = image.tiffRepresentation,
      let bitmap = NSBitmapImageRep(data: tiffData),
      let pngData = bitmap.representation(using: .png, properties: [:]) else {
    print("Failed to create PNG")
    exit(1)
}

let url = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png")
try! pngData.write(to: url)
print("Wrote \(url.path)")
