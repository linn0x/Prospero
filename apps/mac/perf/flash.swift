import AppKit
import ScreenCaptureKit
// flash <pid> <seconds> <ready file>: how many frames show an empty or partly empty terminal
final class Out: NSObject, SCStreamOutput {
  var order = "", frames = 0, dark: [Double] = [], worst = 1.0, colours = Set<Int>()
  func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
    guard let a = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
      a[.status] as? Int == SCFrameStatus.complete.rawValue, let image = b.imageBuffer else { return }
    CVPixelBufferLockBaseAddress(image, .readOnly); defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
    let base = CVPixelBufferGetBaseAddress(image)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(image)
    let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
    var lit = 0, all = 0, sum = [0, 0, 0]
    for y in stride(from: h * 15 / 100, to: h * 90 / 100, by: 6) { for x in stride(from: w * 30 / 100, to: w * 90 / 100, by: 6) {
      let p = base + y * row + x * 4; all += 1
      if max(p[0], p[1], p[2]) > 90 { lit += 1; for c in 0..<3 { sum[c] += Int(p[c]) } }
    } }
    frames += 1
    let share = Double(lit) / Double(all); worst = min(worst, share)
    if share < 0.9 { dark.append(share) } else {
      let hue = sum.enumerated().max { $0.element < $1.element }!.offset, letter = Character(["b", "g", "r"][hue])
      colours.insert(hue)
      if order.last != letter { order.append(letter) }
    }
  }
}
let a = CommandLine.arguments, pid = Int32(a[1])!, seconds = Double(a[2])!
_ = NSApplication.shared
let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
guard let window = content.windows.filter({ $0.owningApplication?.processID == pid && $0.windowLayer == 0 }).max(by: { $0.frame.width < $1.frame.width }) else { print("no window"); exit(1) }
let config = SCStreamConfiguration()
config.width = Int(window.frame.width); config.height = Int(window.frame.height); config.minimumFrameInterval = CMTime(value: 1, timescale: 240)
config.queueDepth = 8; config.showsCursor = false; config.pixelFormat = kCVPixelFormatType_32BGRA
let out = Out(), stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window), configuration: config, delegate: nil)
try stream.addStreamOutput(out, type: .screen, sampleHandlerQueue: DispatchQueue(label: "frames", qos: .userInteractive))
try await stream.startCapture()
try "go".write(toFile: a[3], atomically: true, encoding: .utf8)
try await Task.sleep(nanoseconds: UInt64(seconds * 1e9)); try await stream.stopCapture()
print("{\"frames\":\(out.frames),\"blank\":\(out.dark.count),\"leastFilled\":\(out.worst),\"colours\":\(out.colours.count),\"order\":\"\(out.order)\"}")
