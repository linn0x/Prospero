import SwiftUI
import UIKit

struct SwipeAction: Identifiable {
  var id: String
  var label: String
  var symbol: String
  var color: Color
  var foreground = Theme.onAccent
  var action: () -> Void
}

/// A row that slides left to show its actions, each 68 points wide with an icon over a word.
/// System swipe actions need a `List`; the old app's pages are cards in a scroll view, so this follows the finger itself.
struct SwipeRow<Content: View>: View {
  var actions: [SwipeAction]
  /// Rounds the row and its actions together, for a row that is a card by itself.
  var radius = 0.0
  @ViewBuilder var content: Content
  @State private var offset = 0.0
  @State private var from = 0.0

  private var width: Double { Double(actions.count) * 68 }

  var body: some View {
    content
      .overlay { if offset < 0 { Color.clear.contentShape(Rectangle()).onTapGesture { close() } } }
      .offset(x: offset)
      .background(alignment: .trailing) {
        if offset < 0 {
          HStack(spacing: 0) {
            ForEach(actions) { action in
              Button { close(); Haptics.medium(); action.action() } label: {
                VStack(spacing: 4) {
                  Image(systemName: action.symbol).font(.system(size: 18))
                  Text(action.label).font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(action.foreground).frame(width: 68).frame(maxHeight: .infinity).background(action.color)
              }.buttonStyle(PressFade(to: 0.75))
            }
          }
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
      .gesture(SidePan(open: offset < 0) { moved in
        offset = min(0, max(-width, from + moved))
      } ended: { moved, speed in
        let opens = from == 0 ? (moved < -40 || speed < -500) : !(moved > 40 || speed > 500)
        withAnimation(.snappy(duration: 0.22)) { offset = opens ? -width : 0 }
        from = opens ? -width : 0
      })
      .accessibilityActions { ForEach(actions) { action in Button(action.label) { action.action() } } }
  }

  private func close() {
    withAnimation(.snappy(duration: 0.22)) { offset = 0 }
    from = 0
  }
}

/// A sideways drag that leaves vertical scrolling and the back swipe alone: it begins only when the finger
/// moves left, or either way once the row is open.
private struct SidePan: UIGestureRecognizerRepresentable {
  var open: Bool
  var changed: (Double) -> Void
  var ended: (Double, Double) -> Void

  func makeCoordinator(converter: CoordinateSpaceConverter) -> Guard { Guard() }
  func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
    let pan = UIPanGestureRecognizer()
    pan.delegate = context.coordinator
    return pan
  }
  func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) { context.coordinator.open = open }
  func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
    let moved = pan.translation(in: pan.view).x
    switch pan.state {
    case .changed: changed(moved)
    case .ended, .cancelled, .failed: ended(moved, pan.velocity(in: pan.view).x)
    default: break
    }
  }

  final class Guard: NSObject, UIGestureRecognizerDelegate {
    var open = false
    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
      guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
      let speed = pan.velocity(in: pan.view)
      return abs(speed.x) > abs(speed.y) * 1.3 && (speed.x < 0 || open)
    }
  }
}
