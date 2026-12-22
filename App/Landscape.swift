import UIKit

/// Scales the landscape with the monthly summary instead of stretching a bitmap.
final class Landscape: UIView {
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let w = bounds.width, h = bounds.height
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * w, y: y * h) }
        func gradient(_ start: UIColor, _ end: UIColor, from: CGFloat, to: CGFloat) {
            let colors = [start.cgColor, end.cgColor] as CFArray
            guard let fill = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: nil) else { return }
            context.drawLinearGradient(fill, start: point(from, 0), end: point(to, 0), options: [.drawsBeforeStartLocation])
        }
        gradient(.pine, UIColor(rgb: 0x267C65), from: 0, to: 1)
        let sun = point(0.79, 0.37), radius = min(w * 0.073, h * 0.124)
        UIColor.apricot.setFill()
        context.fillEllipse(in: CGRect(x: sun.x - radius, y: sun.y - radius, width: radius * 2, height: radius * 2))
        context.setLineWidth(1.5)
        context.setLineCap(.round)
        context.setStrokeColor(UIColor.white.withAlphaComponent(0.24).cgColor)
        for (x, y, length) in [(0.67, 0.30, 0.076), (0.84, 0.25, 0.112), (0.86, 0.285, 0.048)] {
            context.move(to: point(x, y)); context.addLine(to: point(x + length, y)); context.strokePath()
        }
        func ridge(_ coords: [(CGFloat, CGFloat)], _ color: UIColor) {
            context.move(to: point(0, 1))
            for (x, y) in coords { context.addLine(to: point(x, y)) }
            context.addLine(to: point(1, 1)); context.closePath()
            color.setFill(); context.fillPath()
        }
        ridge([(0.36,0.80),(0.51,0.56),(0.56,0.53),(0.635,0.405),(0.65,0.42),(0.68,0.38),
               (0.705,0.385),(0.79,0.48),(0.88,0.355),(0.90,0.36),(0.97,0.26),(1,0.25)], UIColor(rgb: 0x5DA982))
        ridge([(0.26,0.92),(0.50,0.71),(0.67,0.59),(0.72,0.51),(0.76,0.48),(0.79,0.45),
               (0.825,0.46),(0.89,0.51),(0.95,0.41),(1,0.38)], UIColor(rgb: 0x318A6B))
        ridge([(0.16,0.97),(0.42,0.82),(0.54,0.73),(0.64,0.69),(0.71,0.61),(0.79,0.62),
               (0.84,0.57),(0.89,0.56),(1,0.43)], UIColor(rgb: 0x1F6C56))
        ridge([(0,0.9),(0.5,0.91),(0.69,0.78),(0.75,0.73),(0.89,0.68),(1,0.59)], UIColor(rgb: 0x0B4A40))
        for (x, y, scale) in [(0.765,0.75,0.105),(0.80,0.75,0.16),(0.826,0.73,0.105),
                              (0.87,0.71,0.18),(0.90,0.70,0.23),(0.93,0.69,0.166),(0.978,0.665,0.30)] {
            let root = point(x, y), height = h * scale
            for i in 0...2 {
                let tip = root.y - height + CGFloat(i) * height * 0.22
                let r = (0.11 + CGFloat(i) * 0.04) * height
                context.move(to: CGPoint(x: root.x, y: tip))
                context.addLine(to: CGPoint(x: root.x - r, y: tip + height * 0.54))
                context.addLine(to: CGPoint(x: root.x + r, y: tip + height * 0.54))
                context.closePath(); context.fillPath()
            }
        }
        gradient(.pine, UIColor.pine.withAlphaComponent(0), from: 0.37, to: 0.76)
    }
}

final class EmptyReceipt: UIView {
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.translateBy(x: bounds.midX, y: bounds.midY)
        UIColor.action.withAlphaComponent(0.08).setFill()
        context.fillEllipse(in: CGRect(x: -59, y: 40, width: 118, height: 16))
        func paper(_ color: UIColor) {
            color.setFill()
            UIBezierPath(roundedRect: CGRect(x: -35, y: -44, width: 70, height: 88), cornerRadius: 12).fill()
        }
        context.saveGState()
        context.translateBy(x: -9, y: 2); context.rotate(by: -0.22)
        paper(UIColor(rgb: 0x99D2B5))
        context.restoreGState()
        context.saveGState()
        context.translateBy(x: 7, y: -3); context.rotate(by: 0.15)
        context.setShadow(offset: CGSize(width: 0, height: 4), blur: 9, color: UIColor.pine.withAlphaComponent(0.15).cgColor)
        paper(.white)
        context.setShadow(offset: .zero, blur: 0, color: nil)
        ("¥" as NSString).draw(at: CGPoint(x: -20, y: -34), withAttributes: [.font: UIFont.rounded(24, weight: .bold), .foregroundColor: UIColor.pine])
        UIColor.pine.withAlphaComponent(0.24).setFill()
        for (i, width) in [42, 29, 38].enumerated() {
            UIBezierPath(roundedRect: CGRect(x: -20, y: i * 12 + 2, width: width, height: 4), cornerRadius: 2).fill()
        }
        context.restoreGState()
        UIColor.pine.setFill()
        context.fillEllipse(in: CGRect(x: 17, y: 14, width: 32, height: 32))
        func icon(_ name: String, _ color: UIColor, in rect: CGRect) {
            UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(weight: .bold))?
                .withTintColor(color, renderingMode: .alwaysOriginal).draw(in: rect)
        }
        icon("checkmark", .white, in: CGRect(x: 25, y: 23, width: 16, height: 14))
        icon("sparkle", .apricot, in: CGRect(x: -65, y: -41, width: 22, height: 23))
        icon("sparkle", .apricot, in: CGRect(x: 51, y: -25, width: 13, height: 14))
    }
}
