import SwiftUI

/// The marks of the agents, each one path in a 24 × 24 box, filled even-odd.
/// From @lobehub/icons-static-svg (MIT). The trademarks belong to their owners; they are used here
/// only to say which agent a session runs, in their own shape and proportions.
enum AgentLogo {
  static let paths: [String: String] = [
    "claude": "M4.709 15.955l4.72-2.647.08-.23-.08-.128H9.2l-.79-.048-2.698-.073-2.339-.097-2.266-.122-.571-.121L0 11.784l.055-.352.48-.321.686.06 1.52.103 2.278.158 1.652.097 2.449.255h.389l.055-.157-.134-.098-.103-.097-2.358-1.596-2.552-1.688-1.336-.972-.724-.491-.364-.462-.158-1.008.656-.722.881.06.225.061.893.686 1.908 1.476 2.491 1.833.365.304.145-.103.019-.073-.164-.274-1.355-2.446-1.446-2.49-.644-1.032-.17-.619a2.97 2.97 0 01-.104-.729L6.283.134 6.696 0l.996.134.42.364.62 1.414 1.002 2.229 1.555 3.03.456.898.243.832.091.255h.158V9.01l.128-1.706.237-2.095.23-2.695.08-.76.376-.91.747-.492.584.28.48.685-.067.444-.286 1.851-.559 2.903-.364 1.942h.212l.243-.242.985-1.306 1.652-2.064.73-.82.85-.904.547-.431h1.033l.76 1.129-.34 1.166-1.064 1.347-.881 1.142-1.264 1.7-.79 1.36.073.11.188-.02 2.856-.606 1.543-.28 1.841-.315.833.388.091.395-.328.807-1.969.486-2.309.462-3.439.813-.042.03.049.061 1.549.146.662.036h1.622l3.02.225.79.522.474.638-.079.485-1.215.62-1.64-.389-3.829-.91-1.312-.329h-.182v.11l1.093 1.068 2.006 1.81 2.509 2.33.127.578-.322.455-.34-.049-2.205-1.657-.851-.747-1.926-1.62h-.128v.17l.444.649 2.345 3.521.122 1.08-.17.353-.608.213-.668-.122-1.374-1.925-1.415-2.167-1.143-1.943-.14.08-.674 7.254-.316.37-.729.28-.607-.461-.322-.747.322-1.476.389-1.924.315-1.53.286-1.9.17-.632-.012-.042-.14.018-1.434 1.967-2.18 2.945-1.726 1.845-.414.164-.717-.37.067-.662.401-.589 2.388-3.036 1.44-1.882.93-1.086-.006-.158h-.055L4.132 18.56l-1.13.146-.487-.456.061-.746.231-.243 1.908-1.312-.006.006z",
    "codex": "M8.086.457a6.105 6.105 0 013.046-.415c1.333.153 2.521.72 3.564 1.7a.117.117 0 00.107.029c1.408-.346 2.762-.224 4.061.366l.063.03.154.076c1.357.703 2.33 1.77 2.918 3.198.278.679.418 1.388.421 2.126a5.655 5.655 0 01-.18 1.631.167.167 0 00.04.155 5.982 5.982 0 011.578 2.891c.385 1.901-.01 3.615-1.183 5.14l-.182.22a6.063 6.063 0 01-2.934 1.851.162.162 0 00-.108.102c-.255.736-.511 1.364-.987 1.992-1.199 1.582-2.962 2.462-4.948 2.451-1.583-.008-2.986-.587-4.21-1.736a.145.145 0 00-.14-.032c-.518.167-1.04.191-1.604.185a5.924 5.924 0 01-2.595-.622 6.058 6.058 0 01-2.146-1.781c-.203-.269-.404-.522-.551-.821a7.74 7.74 0 01-.495-1.283 6.11 6.11 0 01-.017-3.064.166.166 0 00.008-.074.115.115 0 00-.037-.064 5.958 5.958 0 01-1.38-2.202 5.196 5.196 0 01-.333-1.589 6.915 6.915 0 01.188-2.132c.45-1.484 1.309-2.648 2.577-3.493.282-.188.55-.334.802-.438.286-.12.573-.22.861-.304a.129.129 0 00.087-.087A6.016 6.016 0 015.635 2.31C6.315 1.464 7.132.846 8.086.457zm-.804 7.85a.848.848 0 00-1.473.842l1.694 2.965-1.688 2.848a.849.849 0 001.46.864l1.94-3.272a.849.849 0 00.007-.854l-1.94-3.393zm5.446 6.24a.849.849 0 000 1.695h4.848a.849.849 0 000-1.696h-4.848z",
    "deepseek": "M23.748 4.482c-.254-.124-.364.113-.512.234-.051.039-.094.09-.137.136-.372.397-.806.657-1.373.626-.829-.046-1.537.214-2.163.848-.133-.782-.575-1.248-1.247-1.548-.352-.156-.708-.311-.955-.65-.172-.241-.219-.51-.305-.774-.055-.16-.11-.323-.293-.35-.2-.031-.278.136-.356.276-.313.572-.434 1.202-.422 1.84.027 1.436.633 2.58 1.838 3.393.137.093.172.187.129.323-.082.28-.18.552-.266.833-.055.179-.137.217-.329.14a5.526 5.526 0 01-1.736-1.18c-.857-.828-1.631-1.742-2.597-2.458a11.365 11.365 0 00-.689-.471c-.985-.957.13-1.743.388-1.836.27-.098.093-.432-.779-.428-.872.004-1.67.295-2.687.684a3.055 3.055 0 01-.465.137 9.597 9.597 0 00-2.883-.102c-1.885.21-3.39 1.102-4.497 2.623C.082 8.606-.231 10.684.152 12.85c.403 2.284 1.569 4.175 3.36 5.653 1.858 1.533 3.997 2.284 6.438 2.14 1.482-.085 3.133-.284 4.994-1.86.47.234.962.327 1.78.397.63.059 1.236-.03 1.705-.128.735-.156.684-.837.419-.961-2.155-1.004-1.682-.595-2.113-.926 1.096-1.296 2.746-2.642 3.392-7.003.05-.347.007-.565 0-.845-.004-.17.035-.237.23-.256a4.173 4.173 0 001.545-.475c1.396-.763 1.96-2.015 2.093-3.517.02-.23-.004-.467-.247-.588zM11.581 18c-2.089-1.642-3.102-2.183-3.52-2.16-.392.024-.321.471-.235.763.09.288.207.486.371.739.114.167.192.416-.113.603-.673.416-1.842-.14-1.897-.167-1.361-.802-2.5-1.86-3.301-3.307-.774-1.393-1.224-2.887-1.298-4.482-.02-.386.093-.522.477-.592a4.696 4.696 0 011.529-.039c2.132.312 3.946 1.265 5.468 2.774.868.86 1.525 1.887 2.202 2.891.72 1.066 1.494 2.082 2.48 2.914.348.292.625.514.891.677-.802.09-2.14.11-3.054-.614zm1-6.44a.306.306 0 01.415-.287.302.302 0 01.2.288.306.306 0 01-.31.307.303.303 0 01-.304-.308zm3.11 1.596c-.2.081-.399.151-.59.16a1.245 1.245 0 01-.798-.254c-.274-.23-.47-.358-.552-.758a1.73 1.73 0 01.016-.588c.07-.327-.008-.537-.239-.727-.187-.156-.426-.199-.688-.199a.559.559 0 01-.254-.078c-.11-.054-.2-.19-.114-.358.028-.054.16-.186.192-.21.356-.202.767-.136 1.146.016.352.144.618.408 1.001.782.391.451.462.576.685.914.176.265.336.537.445.848.067.195-.019.354-.25.452z",
    "opencode": "M16 6H8v12h8V6zm4 16H4V2h16v20z",
    "grok": "M9.27 15.29l7.978-5.897c.391-.29.95-.177 1.137.272.98 2.369.542 5.215-1.41 7.169-1.951 1.954-4.667 2.382-7.149 1.406l-2.711 1.257c3.889 2.661 8.611 2.003 11.562-.953 2.341-2.344 3.066-5.539 2.388-8.42l.006.007c-.983-4.232.242-5.924 2.75-9.383.06-.082.12-.164.179-.248l-3.301 3.305v-.01L9.267 15.292M7.623 16.723c-2.792-2.67-2.31-6.801.071-9.184 1.761-1.763 4.647-2.483 7.166-1.425l2.705-1.25a7.808 7.808 0 00-1.829-1A8.975 8.975 0 005.984 5.83c-2.533 2.536-3.33 6.436-1.962 9.764 1.022 2.487-.653 4.246-2.34 6.022-.599.63-1.199 1.259-1.682 1.925l7.62-6.815",
    "trae": "M24 20.541H3.428v-3.426H0V3.4h24V20.54zM3.428 17.115h17.144V6.827H3.428v10.288zm8.573-5.196l-2.425 2.424-2.424-2.424 2.424-2.424 2.425 2.424zm6.857-.001l-2.424 2.423-2.425-2.423 2.425-2.425 2.424 2.425z",
    "pi": "M4 5h16a1 1 0 0 1 0 2h-3.2v9.2a1.8 1.8 0 0 0 3.2 1.1 1 1 0 1 1 1.6 1.2A3.8 3.8 0 0 1 14.8 16.2V7h-4.6v10.2A2.8 2.8 0 0 1 7.4 20a1 1 0 1 1 0-2 .8.8 0 0 0 .8-.8V7H4a1 1 0 0 1 0-2z",
  ]
  @MainActor private static var parsed: [String: Path] = [:]
  @MainActor static func path(_ agent: String) -> Path? {
    if let known = parsed[agent] { return known }
    guard let text = paths[agent] else { return nil }
    let path = SVGPath.parse(text)
    parsed[agent] = path
    return path
  }
}

/// A mark drawn to fill a square of any size.
struct LogoShape: Shape {
  var path: Path
  func path(in rect: CGRect) -> Path {
    let scale = min(rect.width, rect.height) / 24
    return path.applying(CGAffineTransform(translationX: rect.midX - 12 * scale, y: rect.midY - 12 * scale).scaledBy(x: scale, y: scale))
  }
}

/// The path data of an SVG: M L H V C S Q T A Z, absolute and relative.
enum SVGPath {
  static func parse(_ text: String) -> Path {
    var path = Path()
    var scanner = Scanner(text)
    var command: Character = "M"
    var point = CGPoint.zero, start = CGPoint.zero, control: CGPoint?
    while let next = scanner.command(or: command) {
      command = next
      let relative = next.isLowercase
      func at(_ x: Double, _ y: Double) -> CGPoint { relative ? CGPoint(x: point.x + x, y: point.y + y) : CGPoint(x: x, y: y) }
      var kept: CGPoint?
      switch next.uppercased() {
      case "M":
        guard let x = scanner.number(), let y = scanner.number() else { return path }
        point = at(x, y); start = point; path.move(to: point)
        // More pairs after a move are lines.
        command = relative ? "l" : "L"
      case "L":
        guard let x = scanner.number(), let y = scanner.number() else { return path }
        point = at(x, y); path.addLine(to: point)
      case "H":
        guard let x = scanner.number() else { return path }
        point = CGPoint(x: relative ? point.x + x : x, y: point.y); path.addLine(to: point)
      case "V":
        guard let y = scanner.number() else { return path }
        point = CGPoint(x: point.x, y: relative ? point.y + y : y); path.addLine(to: point)
      case "C":
        guard let a = scanner.number(), let b = scanner.number(), let c = scanner.number(), let d = scanner.number(), let x = scanner.number(), let y = scanner.number() else { return path }
        let second = at(c, d), end = at(x, y)
        path.addCurve(to: end, control1: at(a, b), control2: second); kept = second; point = end
      case "S":
        guard let c = scanner.number(), let d = scanner.number(), let x = scanner.number(), let y = scanner.number() else { return path }
        let first = control.map { CGPoint(x: 2 * point.x - $0.x, y: 2 * point.y - $0.y) } ?? point, second = at(c, d), end = at(x, y)
        path.addCurve(to: end, control1: first, control2: second); kept = second; point = end
      case "Q":
        guard let a = scanner.number(), let b = scanner.number(), let x = scanner.number(), let y = scanner.number() else { return path }
        let only = at(a, b), end = at(x, y)
        path.addQuadCurve(to: end, control: only); kept = only; point = end
      case "T":
        guard let x = scanner.number(), let y = scanner.number() else { return path }
        let only = control.map { CGPoint(x: 2 * point.x - $0.x, y: 2 * point.y - $0.y) } ?? point, end = at(x, y)
        path.addQuadCurve(to: end, control: only); kept = only; point = end
      case "A":
        guard let rx = scanner.number(), let ry = scanner.number(), let turn = scanner.number(), let large = scanner.flag(), let sweep = scanner.flag(), let x = scanner.number(), let y = scanner.number() else { return path }
        let end = at(x, y)
        arc(&path, from: point, to: end, rx: abs(rx), ry: abs(ry), turn: turn * .pi / 180, large: large, sweep: sweep)
        point = end
      case "Z":
        path.closeSubpath(); point = start
      default: return path
      }
      control = kept
    }
    return path
  }

  /// An elliptical arc as cubic curves, by the conversion in the SVG specification.
  private static func arc(_ path: inout Path, from: CGPoint, to: CGPoint, rx: Double, ry: Double, turn: Double, large: Bool, sweep: Bool) {
    guard rx > 0, ry > 0, from != to else { path.addLine(to: to); return }
    var rx = rx, ry = ry
    let cosT = cos(turn), sinT = sin(turn)
    let dx = (from.x - to.x) / 2, dy = (from.y - to.y) / 2
    let x1 = cosT * dx + sinT * dy, y1 = -sinT * dx + cosT * dy
    let lambda = x1 * x1 / (rx * rx) + y1 * y1 / (ry * ry)
    if lambda > 1 { rx *= lambda.squareRoot(); ry *= lambda.squareRoot() }
    let top = max(0, rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1), bottom = rx * rx * y1 * y1 + ry * ry * x1 * x1
    let factor = (large == sweep ? -1 : 1) * (bottom == 0 ? 0 : (top / bottom).squareRoot())
    let cx1 = factor * rx * y1 / ry, cy1 = -factor * ry * x1 / rx
    let cx = cosT * cx1 - sinT * cy1 + (from.x + to.x) / 2, cy = sinT * cx1 + cosT * cy1 + (from.y + to.y) / 2
    func angle(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double {
      let value = atan2(ux * vy - uy * vx, ux * vx + uy * vy)
      return value
    }
    let first = angle(1, 0, (x1 - cx1) / rx, (y1 - cy1) / ry)
    var span = angle((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry)
    if !sweep, span > 0 { span -= 2 * .pi } else if sweep, span < 0 { span += 2 * .pi }
    let pieces = max(1, Int((abs(span) / (.pi / 2)).rounded(.up))), step = span / Double(pieces)
    let handle = 4 / 3 * tan(step / 4)
    func on(_ a: Double) -> CGPoint { CGPoint(x: cx + rx * cos(a) * cosT - ry * sin(a) * sinT, y: cy + rx * cos(a) * sinT + ry * sin(a) * cosT) }
    func slope(_ a: Double) -> CGPoint { CGPoint(x: -rx * sin(a) * cosT - ry * cos(a) * sinT, y: -rx * sin(a) * sinT + ry * cos(a) * cosT) }
    var a = first
    for index in 0..<pieces {
      let b = a + step, p1 = on(a), p2 = index == pieces - 1 ? to : on(b), d1 = slope(a), d2 = slope(b)
      path.addCurve(to: p2, control1: CGPoint(x: p1.x + handle * d1.x, y: p1.y + handle * d1.y), control2: CGPoint(x: p2.x - handle * d2.x, y: p2.y - handle * d2.y))
      a = b
    }
  }

  private struct Scanner {
    var text: [UInt8]
    var index = 0
    init(_ text: String) { self.text = Array(text.utf8) }
    private mutating func skip() { while index < text.count, text[index] == 0x20 || text[index] == 0x2c || text[index] == 0x0a || text[index] == 0x09 || text[index] == 0x0d { index += 1 } }
    /// The next letter, or the last command again when numbers follow.
    mutating func command(or last: Character) -> Character? {
      skip()
      guard index < text.count else { return nil }
      let byte = text[index]
      if (byte >= 0x41 && byte <= 0x5a) || (byte >= 0x61 && byte <= 0x7a) { index += 1; return Character(UnicodeScalar(byte)) }
      return last.uppercased() == "Z" ? nil : last
    }
    mutating func number() -> Double? {
      skip()
      let from = index
      if index < text.count, text[index] == 0x2d || text[index] == 0x2b { index += 1 }
      var dot = false
      while index < text.count {
        let byte = text[index]
        if byte >= 0x30, byte <= 0x39 { index += 1 }
        else if byte == 0x2e, !dot { dot = true; index += 1 }
        else if byte == 0x65 || byte == 0x45, index + 1 < text.count { index += 1; if text[index] == 0x2d || text[index] == 0x2b { index += 1 } }
        else { break }
      }
      return index > from ? Double(String(decoding: text[from..<index], as: UTF8.self)) : nil
    }
    /// One digit, which may stand right against the next number.
    mutating func flag() -> Bool? {
      skip()
      guard index < text.count, text[index] == 0x30 || text[index] == 0x31 else { return nil }
      index += 1
      return text[index - 1] == 0x31
    }
  }
}
