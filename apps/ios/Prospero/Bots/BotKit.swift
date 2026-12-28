import SwiftUI
import UIKit

// The pieces the assistant pages of the old app were made of (`components/bots/styles.ts`, `grouped-list.tsx`).

/// Something in the middle of an otherwise empty page.
struct BotCenter<Content: View>: View {
  @ViewBuilder var content: Content
  var body: some View { VStack(spacing: 10) { content }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.bg) }
}

extension Text {
  func botEmptyTitle() -> some View { font(.system(size: 17.5, weight: .bold)).foregroundStyle(Theme.text).multilineTextAlignment(.center) }
  func botEmptySub() -> some View { font(.system(size: 14.5)).lineSpacing(3.5).padding(.vertical, 1.75).foregroundStyle(Theme.textDim).multilineTextAlignment(.center) }
  func botMeta() -> some View { font(.system(size: 13.5)).foregroundStyle(Theme.textDim) }
}

/// The filled capsule button: "+ 新建任务", "确认创建".
struct BotPrimaryLabel: View {
  var text: String
  var wide = false
  var body: some View {
    Text(text).font(.system(size: 14.5, weight: .bold)).foregroundStyle(BotTheme.onAccent)
      .padding(.horizontal, 14).padding(.vertical, 8).frame(maxWidth: wide ? .infinity : nil)
      .background(BotTheme.accent, in: Capsule())
  }
}

/// "‹ 返回菜单": the way back inside a sheet or a page.
struct BotBack: View {
  var title: String
  var action: () -> Void
  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        Image(systemName: "chevron.left").font(.system(size: 13.5, weight: .medium))
        Text(title).font(.system(size: 14.5, weight: .semibold))
      }.foregroundStyle(BotTheme.accent).padding(.vertical, 4).contentShape(Rectangle().inset(by: -8))
    }.buttonStyle(PressFade(to: 0.72)).accessibilityLabel(title)
  }
}

/// A small capsule that is one of a choice; the chosen one is filled.
struct BotChip<Label: View>: View {
  var on: Bool
  var action: () -> Void
  @ViewBuilder var label: Label
  var body: some View {
    Button(action: action) {
      label.font(.system(size: 13.5, weight: on ? .bold : .medium)).foregroundStyle(on ? BotTheme.onAccent : Theme.textDim).lineLimit(1)
        .padding(.horizontal, 10).padding(.vertical, 5).frame(minHeight: 25)
        .background(on ? BotTheme.accent : Theme.surface, in: Capsule())
        .overlay { Capsule().strokeBorder(on ? BotTheme.accent : Theme.border, lineWidth: Theme.hairline) }
        .contentShape(Capsule().inset(by: -4))
    }.buttonStyle(.plain).accessibilityAddTraits(on ? [.isSelected] : [])
  }
}
extension BotChip where Label == Text {
  init(_ title: String, on: Bool, action: @escaping () -> Void) { self.init(on: on, action: action) { Text(title) } }
}

/// A capsule that fills the form in with something ready-made.
struct BotPreset: View {
  var title: String
  var action: () -> Void
  var body: some View {
    Button(action: action) {
      Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
        .padding(.horizontal, 11).padding(.vertical, 7)
        .background(Theme.surfaceRaised, in: Capsule())
        .overlay { Capsule().strokeBorder(Theme.border, lineWidth: Theme.hairline) }
    }.buttonStyle(PressFade(to: 0.72))
  }
}

/// Chips on one line that scroll sideways when there are too many.
struct BotChipRow<Content: View>: View {
  @ViewBuilder var content: Content
  var body: some View { ScrollView(.horizontal) { HStack(spacing: 8) { content } }.scrollIndicators(.hidden).scrollClipDisabled() }
}

extension View {
  /// The bordered field of the assistant's forms.
  func botInput(minHeight: Double = 38) -> some View {
    font(.system(size: 14.5)).foregroundStyle(Theme.text).tint(BotTheme.accent)
      .padding(.horizontal, 11).padding(.vertical, 10).frame(minHeight: minHeight, alignment: .topLeading)
      .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.border, lineWidth: Theme.hairline) }
  }
  /// The raised card of the assistant's pages.
  func botCard() -> some View {
    padding(12).frame(maxWidth: .infinity, alignment: .leading)
      .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
      .overlay { RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.border, lineWidth: Theme.hairline) }
  }
  /// The card that says a list is empty.
  func botEmptyCard() -> some View {
    padding(18).frame(maxWidth: .infinity)
      .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
      .overlay { RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.border, lineWidth: Theme.hairline) }
  }
}

/// A line of several lines of text in a field, with its hint.
struct BotTextBox: View {
  var hint: String
  @Binding var text: String
  var minHeight: Double
  var body: some View {
    TextField(hint, text: $text, prompt: Text(hint).foregroundStyle(Theme.textFaint), axis: .vertical).botInput(minHeight: minHeight)
  }
}
struct BotField: View {
  var hint: String
  @Binding var text: String
  // A one-line field asks for 22 points; the old one was as tall as its line of text.
  var body: some View { TextField(hint, text: $text, prompt: Text(hint).foregroundStyle(Theme.textFaint)).frame(height: 17.3).botInput(minHeight: 0) }
}

/// A switch with its name, under a hairline.
struct BotSwitchRow: View {
  var title: String
  var detail = ""
  var line = true
  @Binding var isOn: Bool
  var body: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 0) {
        Text(title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.text)
        if !detail.isEmpty { Text(detail).botMeta() }
      }.frame(maxWidth: .infinity, alignment: .leading)
      Toggle(title, isOn: $isOn).labelsHidden().tint(.green)
    }
    .padding(.top, line ? 8 : 0)
    .overlay(alignment: .top) { if line { Rectangle().fill(Theme.border).frame(height: Theme.hairline) } }
  }
}

/// A named action in a sheet, as `ActionRow`, in the assistant's orange.
struct BotAction: View {
  var label: String
  var detail = ""
  var symbol: String
  var destructive = false
  var disabled = false
  var action: () -> Void

  var body: some View {
    let tint = destructive ? Theme.danger : BotTheme.accent
    Button(action: action) {
      HStack(spacing: Theme.Space.md) {
        Image(systemName: symbol).font(.system(size: 16.5)).foregroundStyle(tint)
          .frame(width: 36, height: 36).background(destructive ? Theme.dangerBg : BotTheme.accentBg, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
        VStack(alignment: .leading, spacing: 2) {
          Text(label).font(.system(size: 16.5, weight: .semibold)).foregroundStyle(destructive ? tint : Theme.text).multilineTextAlignment(.leading)
          if !detail.isEmpty { Text(detail).font(Theme.meta).lineSpacing(2).foregroundStyle(Theme.textDim).multilineTextAlignment(.leading).lineLimit(2) }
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

/// A named group of rows on one rounded surface, as in the system's settings.
struct BotGroup<Content: View>: View {
  var title = ""
  @ViewBuilder var content: Content
  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      if !title.isEmpty { Text(title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.textFaint).padding(.horizontal, 16).accessibilityAddTraits(.isHeader) }
      VStack(spacing: 0) { content }
        .background(Theme.surface).clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
    }
  }
}

/// One row of a group. Rows after the first carry a hairline that starts past the icon.
struct BotRow<Content: View>: View {
  var first: Bool
  var label: String?
  var action: (() -> Void)?
  @ViewBuilder var content: Content
  var body: some View {
    let row = HStack(spacing: 12) { content }
      .padding(.horizontal, 16).padding(.vertical, 11).frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
      .overlay(alignment: .top) { if !first { Rectangle().fill(Theme.border).frame(height: Theme.hairline).padding(.leading, 52) } }
    if let action {
      if let label { Button(action: action) { row }.buttonStyle(PressRow()).accessibilityLabel(label) }
      else { Button(action: action) { row }.buttonStyle(PressRow()) }
    } else { row }
  }
}

struct BotTile: View {
  var symbol: String
  var body: some View {
    Image(systemName: symbol).font(.system(size: 16.5)).foregroundStyle(BotTheme.accent)
      .frame(width: 30, height: 30).background(BotTheme.accentBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous)).accessibilityHidden(true)
  }
}
struct BotChevron: View {
  var body: some View { Image(systemName: "chevron.right").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.textFaint).accessibilityHidden(true) }
}
struct BotRowTitle: View {
  var text: String
  var color = Theme.text
  var lines = 1
  var body: some View { Text(text).font(.system(size: 17)).foregroundStyle(color).lineLimit(lines).multilineTextAlignment(.leading).frame(minHeight: 22) }
}
struct BotRowValue: View {
  var text: String
  var body: some View { Text(text).font(.system(size: 17)).foregroundStyle(Theme.textFaint).lineLimit(1) }
}

/// The system turns off the swipe from the left edge when its navigation bar is hidden. This turns it on again
/// while the page is shown, and gives the gesture back as it was afterwards.
struct BotSwipeBack: UIViewControllerRepresentable {
  func makeUIViewController(context: Context) -> Holder { Holder() }
  func updateUIViewController(_ controller: Holder, context: Context) {}

  final class Holder: UIViewController {
    private weak var gesture: UIGestureRecognizer?
    private weak var owner: (any UIGestureRecognizerDelegate)?

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      guard let found = navigationController?.interactivePopGestureRecognizer, gesture == nil else { return }
      gesture = found
      owner = found.delegate
      found.delegate = nil
      found.isEnabled = true
    }
    override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      if let gesture, gesture.delegate == nil { gesture.delegate = owner }
      gesture = nil
    }
  }
}
