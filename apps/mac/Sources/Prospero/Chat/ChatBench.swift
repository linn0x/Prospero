#if BENCH
import AppKit

/// Drives the conversation on screen and reports late frames. Built only with -DBENCH, for perf/chat-bench.py.
@MainActor
final class ChatBench: NSObject {
  private var link: CADisplayLink?, last = 0.0, gaps: [Double] = [], work: [Double] = [], step: ((Int) -> Bool)?, count = 0, then: (() -> Void)?
  private let view: ChatView, scroll: NSScrollView
  init(_ view: ChatView, _ scroll: NSScrollView) { self.view = view; self.scroll = scroll }

  private func run(_ name: String, _ step: @escaping (Int) -> Bool, then: @escaping () -> Void) {
    gaps = []; work = []; last = 0; count = 0; view.refined = 0
    self.step = step
    self.then = { [self] in
      let sorted = gaps.sorted(), busy = work.sorted()
      print(String(format: "[bench] %@ frames %d late %d worst %.0f ms, work median %.1f worst %.1f ms, refined %d", name, sorted.count, sorted.filter { $0 > 25 }.count, sorted.last ?? 0, busy[busy.count / 2], busy.last ?? 0, view.refined))
      fflush(stdout)
      then()
    }
    if link == nil { link = view.displayLink(target: self, selector: #selector(tick)); link?.add(to: .main, forMode: .common) }
  }
  @objc private func tick() {
    let now = CACurrentMediaTime()
    if last > 0 { gaps.append((now - last) * 1000) }
    last = now
    guard let step else { return }
    let goesOn = step(count)
    count += 1
    view.window?.displayIfNeeded()
    work.append((CACurrentMediaTime() - now) * 1000)
    if !goesOn { self.step = nil; last = 0; let next = then; then = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { next?() } }
  }

  func start() {
    let clip = scroll.contentView
    func move(_ by: CGFloat) { clip.scroll(to: NSPoint(x: 0, y: max(0, min(clip.bounds.minY + by, scroll.documentView!.frame.height - clip.bounds.height)))); scroll.reflectScrolledClipView(clip) }
    guard let window = view.window else { return }
    let frame = window.frame
    run("scroll", { move($0 < 240 ? -160 : 160); return $0 < 480 }) { [self] in
      run("resize", { n in
        var next = frame
        next.size.width -= CGFloat(n < 90 ? n : 180 - n) * 3
        window.setFrame(next, display: true)
        return n < 180
      }) { [self] in
        view.jump()
        run("stream", { $0 < 400 }) { print("[bench] done"); fflush(stdout) }
        Task { try? await self.view.say(.init(text: "stream"), steer: false) }
      }
    }
  }
}
#endif
