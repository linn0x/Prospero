import SwiftUI

/// A choice shown whole, as the old app's chips: every option is a capsule, the chosen one is tinted and bold.
/// They wrap onto as many lines as they need. On a page give `fill: Theme.surface`; inside a card the default shows.
struct Chips<Value: Hashable, Label: View>: View {
  var options: [Value]
  @Binding var selection: Value
  /// Nil when every option can be chosen.
  var disabled: ((Value) -> Bool)?
  var fill = Theme.surfaceRaised
  @ViewBuilder var label: (Value) -> Label

  var body: some View {
    Flow(spacing: 8) {
      ForEach(options, id: \.self) { option in
        let on = option == selection, off = disabled?(option) == true
        Button {
          guard !on else { return }
          Haptics.select()
          withAnimation(.snappy(duration: 0.18)) { selection = option }
        } label: {
          label(option).font(.system(size: 13, weight: on ? .semibold : .regular)).lineLimit(1)
            .padding(.horizontal, Theme.Space.md).padding(.vertical, 7).frame(minHeight: 32)
            .foregroundStyle(on ? Theme.text : Theme.textDim)
            .background(on ? Theme.accentDim : fill, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain).disabled(off).opacity(off ? 0.4 : 1)
        .accessibilityAddTraits(on ? [.isSelected] : [])
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

extension Chips where Label == Text {
  init(_ options: [Value], selection: Binding<Value>, disabled: ((Value) -> Bool)? = nil, fill: Color = Theme.surfaceRaised, title: @escaping (Value) -> String) {
    self.init(options: options, selection: selection, disabled: disabled, fill: fill) { Text(title($0)) }
  }
}

/// A choice with a name above it, for a form row.
struct ChipRow<Content: View>: View {
  var title: String
  var note = ""
  @ViewBuilder var content: Content
  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.sm) {
      HStack(alignment: .firstTextBaseline) {
        Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.textDim)
        Spacer()
        if !note.isEmpty { Text(note).font(Theme.meta).foregroundStyle(Theme.textFaint).lineLimit(1) }
      }
      content
    }
    .padding(.vertical, 4)
  }
}

/// Left to right, then onto the next line.
struct Flow: Layout {
  var spacing = 8.0

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let rows = arrange(subviews, width: proposal.width ?? .infinity)
    return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: rows.last.map { $0.y + $0.height } ?? 0)
  }
  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for row in arrange(subviews, width: bounds.width) {
      for item in row.items {
        subviews[item.index].place(at: CGPoint(x: bounds.minX + item.x, y: bounds.minY + row.y), proposal: ProposedViewSize(width: item.width, height: row.height))
      }
    }
  }

  private struct Row { var y = 0.0, height = 0.0, width = 0.0; var items: [(index: Int, x: Double, width: Double)] = [] }
  private func arrange(_ subviews: Subviews, width: Double) -> [Row] {
    var rows: [Row] = [], row = Row()
    for (index, view) in subviews.enumerated() {
      let size = view.sizeThatFits(.unspecified), wide = min(size.width, width)
      if !row.items.isEmpty, row.width + spacing + wide > width {
        rows.append(row)
        row = Row(y: row.y + row.height + spacing)
      }
      let x = row.items.isEmpty ? 0 : row.width + spacing
      row.items.append((index, x, wide))
      row.width = x + wide
      row.height = max(row.height, size.height)
    }
    if !row.items.isEmpty { rows.append(row) }
    return rows
  }
}
