#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// What Prospero uses of this library, which is https://github.com/mgriebling/SwiftMath
/// at c4e9bd8c (19 December 2026), MIT, with one font and without its second font loader.
public enum MathFormula {
  /// Holds latinmodern-math.otf and its table.
  nonisolated(unsafe) public static var fonts: Bundle? = Bundle.main.resourceURL.flatMap { Bundle(url: $0.appendingPathComponent("mathFonts.bundle")) }
  nonisolated(unsafe) private static var sizes: [CGFloat: MTFont] = [:]
  public static let longest = 2000, deepest = 24

  #if canImport(AppKit)
  /// The picture of a formula and how far it reaches below the line; nil if this is no formula it can draw.
  @MainActor public static func render(_ latex: String, size: CGFloat, color: NSColor, display: Bool) -> (image: NSImage, descent: CGFloat)? {
    guard fonts != nil, latex.utf8.count <= longest, depth(latex) <= deepest else { return nil }
    var problem: NSError?
    guard let list = MTMathListBuilder.build(fromString: latex, error: &problem), problem == nil, !list.atoms.isEmpty else { return nil }
    let font = sizes[size] ?? MTFont(fontWithName: "latinmodern-math", size: size)
    sizes[size] = font
    guard let line = MTTypesetter.createLineForMathList(list, font: font, style: display ? .display : .text) else { return nil }
    let box = CGSize(width: ceil(line.width) + 2, height: ceil(line.ascent) + ceil(line.descent) + 2)
    guard box.width.isFinite, box.height.isFinite, box.width > 2, box.width < 8000, box.height < 4000 else { return nil }
    let descent = ceil(line.descent) + 1
    line.position = CGPoint(x: 1, y: descent)
    // Drawn when it is shown, so that the color is that of the appearance then.
    let image = NSImage(size: box, flipped: false) { _ in
      guard let context = NSGraphicsContext.current?.cgContext else { return false }
      line.textColor = NSColor(cgColor: color.cgColor) ?? color
      context.saveGState()
      line.draw(context)
      context.restoreGState()
      return true
    }
    return (image, descent)
  }
  #else
  /// The picture of a formula and how far it reaches below the line; nil if this is no formula it can draw.
  @MainActor public static func render(_ latex: String, size: CGFloat, display: Bool) -> (image: UIImage, descent: CGFloat)? {
    guard fonts != nil, latex.utf8.count <= longest, depth(latex) <= deepest else { return nil }
    var problem: NSError?
    guard let list = MTMathListBuilder.build(fromString: latex, error: &problem), problem == nil, !list.atoms.isEmpty else { return nil }
    let font = sizes[size] ?? MTFont(fontWithName: "latinmodern-math", size: size)
    sizes[size] = font
    guard let line = MTTypesetter.createLineForMathList(list, font: font, style: display ? .display : .text) else { return nil }
    let box = CGSize(width: ceil(line.width) + 2, height: ceil(line.ascent) + ceil(line.descent) + 2)
    guard box.width.isFinite, box.height.isFinite, box.width > 2, box.width < 8000, box.height < 4000 else { return nil }
    let descent = ceil(line.descent) + 1
    line.position = CGPoint(x: 1, y: descent)
    // A template: whoever shows it gives it the color of the text around it.
    let image = UIGraphicsImageRenderer(size: box).image { context in
      let page = context.cgContext
      page.translateBy(x: 0, y: box.height)
      page.scaleBy(x: 1, y: -1)
      line.textColor = .black
      line.draw(page)
    }.withRenderingMode(.alwaysTemplate)
    return (image, descent)
  }
  #endif

  /// How deep braces and environments are nested; the library calls itself for each.
  private static func depth(_ latex: String) -> Int {
    var now = 0, most = 0
    for c in latex.utf8 { if c == 123 { now += 1; most = max(most, now) } else if c == 125 { now = max(0, now - 1) } }
    return max(most, latex.components(separatedBy: "\\left").count - 1, latex.components(separatedBy: "\\begin").count - 1, latex.components(separatedBy: "\\frac").count / 3, latex.components(separatedBy: "\\sqrt").count / 3)
  }
}
