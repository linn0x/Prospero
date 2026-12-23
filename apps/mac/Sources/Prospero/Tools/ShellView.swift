import AppKit
import ProsperoKit

/// The terminal of a project in the tools panel.
final class ShellView: NSView {
  let root: String
  private(set) var pane: SessionPane?
  private let model: WindowModel
  private let note = NSTextField(wrappingLabelWithString: "")
  private lazy var again = PillButton(L("New Terminal", "新建终端"), .plain) { [weak self] in self?.start() }
  private var starting = false, wantsFocus = false

  init(_ root: String, _ model: WindowModel) {
    self.root = root; self.model = model
    super.init(frame: .zero)
    clipsToBounds = true
    note.font = .ui(ofSize: 13)
    note.textColor = Theme.muted
    note.alignment = .center
    [note, again].forEach(addSubview)
    start()
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var isFlipped: Bool { true }

  private func start() {
    guard !starting else { return }
    starting = true
    say(L("Opening the terminal…", "正在打开终端…"), button: false)
    Task {
      defer { starting = false }
      do {
        let id = try await model.app.shell(in: root)
        guard superview != nil, let session = model.app.store.sessions[id] else { return }
        attach(session)
      } catch { say(error.localizedDescription, button: true) }
    }
  }
  private func attach(_ session: Session) {
    pane?.close()
    let view = SessionPane(session, app: model.app) {}
    pane = view
    addSubview(view)
    [note, again].forEach { $0.isHidden = true }
    needsLayout = true
    layoutSubtreeIfNeeded()
    view.terminal?.open()
    if wantsFocus { takeFocus() }
  }
  private func say(_ text: String, button: Bool) {
    note.stringValue = text
    note.isHidden = false
    again.isHidden = !button
    needsLayout = true
  }

  func update() {
    guard let pane, model.app.store.loaded else { return }
    let session = model.app.store.sessions[pane.id]
    if let session, !session.isArchived { if session.nativeSession?.runtimeId != pane.runtime { attach(session) }; return }
    pane.close()
    self.pane = nil
    say(L("This terminal was closed.", "这个终端已经关闭。"), button: true)
  }
  func takeFocus() {
    guard let target = pane?.focusTarget else { wantsFocus = true; return }
    wantsFocus = false
    window?.makeFirstResponder(target)
  }
  func close() { pane?.close(); pane = nil; removeFromSuperview() }

  override func layout() {
    super.layout()
    pane?.frame = bounds
    let size = note.sizeThatFits(NSSize(width: max(60, bounds.width - 60), height: 200)), top = ((bounds.height - size.height) / 2).rounded()
    note.frame = NSRect(x: ((bounds.width - size.width) / 2).rounded(), y: top, width: size.width, height: size.height)
    again.frame = NSRect(x: ((bounds.width - again.wantedWidth) / 2).rounded(), y: top + size.height + 14, width: again.wantedWidth, height: 30)
  }
}
