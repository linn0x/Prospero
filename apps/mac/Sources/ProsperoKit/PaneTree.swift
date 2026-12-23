import CoreGraphics
import Foundation

/// The split layout of one tab. Leaves are sessions.
public indirect enum PaneTree: Codable, Hashable, Sendable {
  public enum Axis: String, Codable, Sendable { case horizontal, vertical }
  public enum Edge: String, Codable, Sendable { case left, right, up, down }

  case leaf(String)
  /// `ratio` is the first child's share, from the left or the top.
  case split(Axis, ratio: Double, PaneTree, PaneTree)

  public static let ratios = 0.1...0.9

  public var sessions: [String] {
    switch self {
    case .leaf(let id): [id]
    case .split(_, _, let first, let second): first.sessions + second.sessions
    }
  }

  public func contains(_ id: String) -> Bool { sessions.contains(id) }

  /// Puts `new` beside `target`. A session is shown once per tab, so nothing
  /// happens if it is already here.
  public func inserting(_ new: String, beside target: String, at edge: Edge) -> PaneTree {
    guard !contains(new) else { return self }
    return map(target) { leaf in
      let axis: Axis = edge == .left || edge == .right ? .horizontal : .vertical
      return edge == .left || edge == .up
        ? .split(axis, ratio: 0.5, .leaf(new), leaf) : .split(axis, ratio: 0.5, leaf, .leaf(new))
    }
  }

  public func replacing(_ target: String, with new: String) -> PaneTree {
    contains(new) ? self : map(target) { _ in .leaf(new) }
  }

  private func map(_ target: String, _ change: (PaneTree) -> PaneTree) -> PaneTree {
    switch self {
    case .leaf(let id): id == target ? change(self) : self
    case .split(let axis, let ratio, let first, let second):
      .split(axis, ratio: ratio, first.map(target, change), second.map(target, change))
    }
  }

  /// The tree without `id`; its sibling takes the space. Nil when nothing is left.
  public func removing(_ id: String) -> PaneTree? {
    switch self {
    case .leaf(let own): return own == id ? nil : self
    case .split(let axis, let ratio, let first, let second):
      guard let a = first.removing(id) else { return second }
      guard let b = second.removing(id) else { return a }
      return .split(axis, ratio: ratio, a, b)
    }
  }

  /// `path` leads to a split: false is its first child, true its second.
  public func settingRatio(_ value: Double, at path: [Bool]) -> PaneTree {
    guard case .split(let axis, let ratio, let first, let second) = self else { return self }
    guard let step = path.first else {
      return .split(axis, ratio: min(max(value, Self.ratios.lowerBound), Self.ratios.upperBound), first, second)
    }
    let rest = Array(path.dropFirst())
    return step ? .split(axis, ratio: ratio, first, second.settingRatio(value, at: rest))
      : .split(axis, ratio: ratio, first.settingRatio(value, at: rest), second)
  }

  public func frames(in rect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> [(id: String, frame: CGRect)] {
    switch self {
    case .leaf(let id): return [(id, rect)]
    case .split(let axis, let ratio, let first, let second):
      let (a, b) = rect.divided(atDistance: (axis == .horizontal ? rect.width : rect.height) * ratio,
        from: axis == .horizontal ? .minXEdge : .minYEdge)
      return first.frames(in: a) + second.frames(in: b)
    }
  }

  /// The pane to focus when moving from `id`: the closest one across that edge
  /// that lies beside the middle of the current pane.
  public func neighbour(of id: String, _ edge: Edge) -> String? {
    let all = frames()
    guard let here = all.first(where: { $0.id == id })?.frame else { return nil }
    let slack = 1e-9
    let candidates = all.compactMap { pane -> (id: String, distance: Double, offset: Double)? in
      guard pane.id != id else { return nil }
      let there = pane.frame
      let horizontal = edge == .left || edge == .right
      let distance = switch edge {
      case .left: here.minX - there.maxX
      case .right: there.minX - here.maxX
      case .up: here.minY - there.maxY
      case .down: there.minY - here.maxY
      }
      let overlap = horizontal ? min(here.maxY, there.maxY) - max(here.minY, there.minY)
        : min(here.maxX, there.maxX) - max(here.minX, there.minX)
      guard distance >= -slack, overlap > slack else { return nil }
      let middle = horizontal ? here.midY : here.midX
      let low = horizontal ? there.minY : there.minX, high = horizontal ? there.maxY : there.maxX
      return (pane.id, max(0, distance), max(0, low - middle, middle - high))
    }
    return candidates.min { ($0.distance, $0.offset) < ($1.distance, $1.offset) }?.id
  }
}
