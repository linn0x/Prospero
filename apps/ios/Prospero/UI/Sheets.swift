import SwiftUI

/// The bottom sheet of the old app: a grabber, a title with a round close button, and content that scrolls
/// once it is taller than 82% of the screen. It stands on the bottom edge and reaches both sides, with only
/// its upper corners round. Put it inside `.sheet`, or use `.bottomSheet`.
struct SheetScaffold<Content: View>: View {
  var title: String
  @ViewBuilder var content: Content
  @Environment(\.dismiss) private var dismiss
  @State private var inner = 120.0
  @State private var pull = 0.0
  @State private var attached = Curtain<EmptyView>.fits

  var body: some View {
    let most = UIScreen.main.bounds.height * 0.82, head = 68.0
    if attached {
      // The old sheet was at most 82% of the screen, the part under the home bar included.
      let foot = Theme.Space.lg + (Curtain<EmptyView>.window.map { Double($0.safeAreaInsets.bottom) } ?? 0)
      Curtain(dim: 0.44, edge: .bottom, rise: 44, backdrop: "关闭弹层") { close in
        VStack(spacing: 0) {
          VStack(spacing: 0) {
            Capsule().fill(Theme.border).frame(width: 38, height: 4).padding(.top, 10)
            heading(close)
          }
          .contentShape(Rectangle())
          .gesture(DragGesture(minimumDistance: 6).onChanged { pull = $0.translation.height >= 0 ? $0.translation.height : $0.translation.height * 0.18 }.onEnded { drag in
            // As the old sheet let go: far enough down, or a short flick down, closes it.
            if drag.translation.height > 76 || drag.translation.height > 24 && drag.velocity.height > 700 {
              close()
              // A sheet that may not close now comes back; one that closes has faded by then.
              Task { try? await Task.sleep(for: .milliseconds(240)); withAnimation(Curtain<EmptyView>.spring) { pull = 0 } }
            } else { withAnimation(Curtain<EmptyView>.spring) { pull = 0 } }
          })
          scroll.frame(maxHeight: max(0, min(inner, most - head - foot)))
        }
        .padding(.horizontal, Theme.Space.lg).padding(.bottom, Theme.Space.lg)
        .background { UnevenRoundedRectangle(topLeadingRadius: Theme.Radius.lg, topTrailingRadius: Theme.Radius.lg).fill(Theme.surface).ignoresSafeArea(edges: .bottom) }
        .offset(y: pull)
      }
    } else {
      // Where the screen is wide the system's own sheet floats in the middle, as the old one did there.
      VStack(spacing: 0) {
        Capsule().fill(Theme.border).frame(width: 38, height: 4).padding(.top, 10)
        heading { dismiss() }
        scroll
      }
      .padding(.horizontal, Theme.Space.lg)
      .frame(maxHeight: .infinity, alignment: .top)
      .presentationDetents([.height(min(most, head + inner + Theme.Space.lg + Theme.Space.xs))])
      .presentationDragIndicator(.hidden)
      .presentationBackground(Theme.surface)
      .presentationCornerRadius(Theme.Radius.lg)
    }
  }

  private func heading(_ close: @escaping () -> Void) -> some View {
    HStack(spacing: Theme.Space.md) {
      Text(title).font(.system(size: 17, weight: .bold)).tracking(-0.3).foregroundStyle(Theme.text).lineLimit(1)
      Spacer(minLength: 0)
      Button(action: close) {
        Image(systemName: "xmark").font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Theme.textDim)
          .frame(width: 30, height: 30).background(Theme.surfaceRaised, in: Circle()).contentShape(Circle().inset(by: -8))
      }.buttonStyle(.plain).accessibilityLabel("关闭")
    }.padding(.vertical, Theme.Space.md)
  }
  private var scroll: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) { content }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, Theme.Space.xs)
        .onGeometryChange(for: Double.self) { $0.size.height } action: { inner = $0 }
    }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize).scrollDismissesKeyboard(.interactively)
  }
}

/// What a sheet shows, laid over the whole screen the way the old app's modals were: the page behind stays
/// where it is and is dimmed, a touch on the dimmed part closes, and the content fades in while it settles.
/// The system's sheet would float it clear of the edges; asked to cover the screen with nothing of its own,
/// it leaves the drawing to this view and still keeps what a sheet does for the keyboard and for VoiceOver.
struct Curtain<Content: View>: View {
  var dim: Double
  var edge: Alignment
  /// How far below its place the content starts.
  var rise = 0.0
  var backdrop: String
  /// While this holds, nothing closes it.
  var locked = false
  @ViewBuilder var content: (_ close: @escaping () -> Void) -> Content
  @Environment(\.dismiss) private var dismiss
  @State private var lit = false
  @State private var settled = false
  @State private var cover = CoverProbe.Found()

  /// A phone, or a window as narrow as one: there a sheet can be made to cover the screen.
  @MainActor static var fits: Bool { window?.traitCollection.horizontalSizeClass != .regular }
  @MainActor static var window: UIWindow? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    return (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.keyWindow
  }
  /// The spring of the old sheet.
  static var spring: Animation { .interpolatingSpring(mass: 0.72, stiffness: 380, damping: 28) }

  var body: some View {
    ZStack(alignment: edge) {
      Color.black.opacity(dim).ignoresSafeArea()
        .contentShape(Rectangle()).onTapGesture(perform: close)
        .accessibilityElement().accessibilityLabel(backdrop).accessibilityAddTraits(.isButton)
      content(close).offset(y: settled ? 0 : rise)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    // What stands in the middle stands in the middle of the screen, the status bar included.
    .ignoresSafeArea(.container, edges: edge == .center ? .top : [])
    .opacity(lit ? 1 : 0)
    .background { CoverProbe(found: cover).allowsHitTesting(false).accessibilityHidden(true) }
    .presentationCompactAdaptation(.fullScreenCover)
    .presentationBackground(.clear)
    .accessibilityAction(.escape, close)
    .onAppear {
      withAnimation(.easeOut(duration: 0.22)) { lit = true }
      withAnimation(Self.spring) { settled = true }
    }
  }

  /// A sheet whose owner said `interactiveDismissDisabled` stays, whatever is touched: the old panels
  /// closed only through their owner, who refused while busy.
  private func close() {
    guard !locked, lit, cover.shown?.isModalInPresentation != true else { return }
    withAnimation(.easeOut(duration: 0.18)) { lit = false; settled = false } completion: {
      // It has faded already; the system has nothing left to move away.
      var plain = Transaction()
      plain.disablesAnimations = true
      withTransaction(plain) { dismiss() }
    }
  }
}

/// The system brings a cover up from the bottom edge and takes it away the same way. The old modals
/// did not move: they faded. This stops the way in where it stands and asks for a fade on the way out.
private struct CoverProbe: UIViewRepresentable {
  /// The controller the system presented this cover in.
  @MainActor final class Found { weak var shown: UIViewController? }
  var found: Found
  func makeUIView(context: Context) -> Probe { let probe = Probe(); probe.found = found; return probe }
  func updateUIView(_ view: Probe, context: Context) { view.found = found }

  final class Probe: UIView {
    var found: Found?
    override func didMoveToWindow() {
      super.didMoveToWindow()
      guard window != nil else { return }
      var next = self.next
      while let responder = next, !(responder is UIViewController) { next = responder.next }
      guard var shown = next as? UIViewController else { return }
      while let parent = shown.parent { shown = parent }
      guard shown.presentingViewController != nil else { return }
      found?.shown = shown
      shown.modalTransitionStyle = .crossDissolve
      DispatchQueue.main.async { [weak shown] in
        var view = shown?.view
        while let moving = view, !(moving is UIWindow) { moving.layer.removeAllAnimations(); view = moving.superview }
      }
    }
  }
}

extension View {
  func bottomSheet<Content: View>(_ title: String, isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) -> some View {
    sheet(isPresented: isPresented) { SheetScaffold(title: title) { content() } }
  }
  func bottomSheet<Item: Identifiable, Content: View>(item: Binding<Item?>, title: @escaping (Item) -> String, @ViewBuilder content: @escaping (Item) -> Content) -> some View {
    sheet(item: item) { item in SheetScaffold(title: title(item)) { content(item) } }
  }
}

/// A named action in a sheet: a tinted icon tile, what it does, what it reaches, a chevron.
struct ActionRow: View {
  var label: String
  var detail = ""
  var symbol: String
  var destructive = false
  var disabled = false
  var action: () -> Void

  var body: some View {
    let tint = destructive ? Theme.danger : Theme.accent
    Button(action: action) {
      HStack(spacing: Theme.Space.md) {
        Image(systemName: symbol).font(.system(size: 16.5)).foregroundStyle(tint)
          .frame(width: 36, height: 36).background(destructive ? Theme.dangerBg : Theme.accentBg, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
        VStack(alignment: .leading, spacing: 2) {
          Text(label).font(.system(size: 16.5, weight: .semibold)).foregroundStyle(destructive ? tint : Theme.text)
          if !detail.isEmpty { Text(detail).font(Theme.meta).lineSpacing(2).foregroundStyle(Theme.textDim).multilineTextAlignment(.leading) }
        }.frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: "chevron.right").font(.system(size: 15.5)).foregroundStyle(Theme.textFaint)
      }
      .padding(.vertical, 10).padding(.horizontal, Theme.Space.sm).frame(minHeight: 54)
    }
    .buttonStyle(PressRow(radius: Theme.Radius.md))
    .padding(.horizontal, -Theme.Space.sm)
    .disabled(disabled).opacity(disabled ? 0.45 : 1)
    .accessibilityLabel(label).accessibilityHint(detail)
  }
}

/// A line of explanation above the actions of a sheet.
struct SheetNote: View {
  var text: String
  var body: some View { Text(text).font(Theme.sub).lineSpacing(3).foregroundStyle(Theme.textDim).padding(.bottom, Theme.Space.md).frame(maxWidth: .infinity, alignment: .leading) }
}

/// A label and its value on one line with a hairline below, as in the old "这台机器" sheet.
struct SheetRow: View {
  var label, value: String
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: Theme.Space.md) {
        Text(label).font(Theme.sub).foregroundStyle(Theme.textDim)
        Spacer(minLength: 0)
        Text(value).font(Theme.body).monospacedDigit().foregroundStyle(Theme.text).multilineTextAlignment(.trailing)
      }.padding(.vertical, Theme.Space.md)
      Rectangle().fill(Theme.border).frame(height: Theme.hairline)
    }
  }
}

/// A row that darkens while it is pressed, the way the old app's rows did.
struct PressRow: ButtonStyle {
  var radius = 0.0
  var fill = Color.clear
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background(configuration.isPressed ? Theme.pressed : fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
      .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
  }
}

/// A button that only fades while pressed.
struct PressFade: ButtonStyle {
  var to = 0.64
  func makeBody(configuration: Configuration) -> some View { configuration.label.opacity(configuration.isPressed ? to : 1).contentShape(Rectangle()) }
}

/// Several choices side by side in a grey track; the chosen one is raised. The old app's `kindSwitch`.
struct SegmentSwitch<Value: Hashable>: View {
  struct Option { var value: Value; var title: String; var symbol: String?; var danger = false; var disabled = false }
  var options: [Option]
  @Binding var selection: Value
  var height = 48.0

  var body: some View {
    HStack(spacing: 3) {
      ForEach(options, id: \.value) { option in
        let on = option.value == selection
        Button {
          guard !on else { return }
          Haptics.select(); selection = option.value
        } label: {
          HStack(spacing: 7) {
            if let symbol = option.symbol { Image(systemName: symbol).font(.system(size: 13.5)).foregroundStyle(on && option.danger ? Theme.danger : on ? Theme.text : Theme.textDim) }
            Text(option.title).font(.system(size: 14.5, weight: on ? .semibold : .medium)).foregroundStyle(on && option.danger ? Theme.danger : on ? Theme.text : Theme.textDim).lineLimit(1).minimumScaleFactor(0.8)
          }
          .frame(maxWidth: .infinity, minHeight: height)
          .background(on ? (option.danger ? Theme.dangerBg : Theme.pressed) : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(option.disabled).opacity(option.disabled ? 0.45 : 1)
        .accessibilityAddTraits(on ? [.isSelected] : [])
      }
    }
    .padding(3).background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
  }
}

/// A round dot in the color of a state.
struct StatusDot: View {
  var color: Color
  var size = 6.0
  var body: some View { Circle().fill(color).frame(width: size, height: size) }
}

/// The folder of a workspace, open or shut: one solid shape, as the old app drew it.
struct FolderGlyph: View {
  var open: Bool
  var size = 15.0
  var color = Theme.textDim
  private static let shut = SVGPath.parse("M3 5h6l2 2h10v13H3V5Z")
  private static let opened = SVGPath.parse("M3 5h6l2 2h9v3H7L3 20V5Zm4.8 6H23l-4.2 9H3.8l4-9Z")
  var body: some View { LogoShape(path: open ? Self.opened : Self.shut).fill(color).frame(width: size, height: size).accessibilityHidden(true) }
}
