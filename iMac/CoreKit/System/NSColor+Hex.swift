import AppKit

extension NSColor {
    // 原在 vendor/AtollCore 的 ColorPickerManager.swift 里（灵动岛自带的取色器），
    // 截图标注的样式持久化一直在用；灵动岛取色器删除时迁到这里。
    //
    // 目录色（systemRed 等）与灰度色（black/white）直接取 redComponent 会抛
    // NSInvalidArgumentException（macOS 27 实测）。截图标注的默认色就是 .systemRed，
    // 一调样式就闪退。先转到 sRGB 再取分量
    var hexString: String {
        let color = usingColorSpace(.sRGB) ?? self
        let red = Int((color.redComponent * 255).rounded())
        let green = Int((color.greenComponent * 255).rounded())
        let blue = Int((color.blueComponent * 255).rounded())
        let alpha = Int((color.alphaComponent * 255).rounded())

        if alpha == 255 {
            return String(format: "%02x%02x%02x", red, green, blue)
        } else {
            return String(format: "%02x%02x%02x%02x", red, green, blue, alpha)
        }
    }
}
