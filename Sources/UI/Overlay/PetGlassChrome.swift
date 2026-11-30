import AppKit

enum PetGlassChrome {
    static func make(cornerRadius: CGFloat) -> NSView {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            glass.style = .regular
            return glass
        }
        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = cornerRadius
        effect.layer?.masksToBounds = true
        return effect
    }

    static func embed(_ content: NSView, in chrome: NSView) {
        content.autoresizingMask = [.width, .height]
        if #available(macOS 26.0, *), let glass = chrome as? NSGlassEffectView {
            glass.contentView = content
            return
        }
        content.frame = chrome.bounds
        chrome.addSubview(content)
    }

    static func isSystemGlass(_ view: NSView?) -> Bool {
        if #available(macOS 26.0, *), view is NSGlassEffectView { return true }
        return view is NSVisualEffectView
    }
}
