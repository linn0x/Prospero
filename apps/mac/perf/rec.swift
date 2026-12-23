import ScreenCaptureKit
import AppKit
// rec <pid> <seconds>: on-screen content updates of the largest window
final class Out: NSObject, SCStreamOutput { var t:[Double]=[]
 func stream(_ s:SCStream, didOutputSampleBuffer b:CMSampleBuffer, of type:SCStreamOutputType){
  guard let a=(CMSampleBufferGetSampleAttachmentsArray(b,createIfNecessary:false) as? [[SCStreamFrameInfo:Any]])?.first, let r=a[.status] as? Int, r==SCFrameStatus.complete.rawValue else{return}
  t.append(CMSampleBufferGetPresentationTimeStamp(b).seconds)}}
let pid=Int32(CommandLine.arguments[1])!, secs=Double(CommandLine.arguments[2])!
_ = NSApplication.shared
let c=try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
let want=CommandLine.arguments.count>4 ? UInt32(CommandLine.arguments[4]) : nil
guard let w=c.windows.filter({$0.owningApplication?.processID==pid && $0.windowLayer==0 && (want==nil || $0.windowID==want!)}).max(by:{$0.windowID<$1.windowID}) else{print("{\"error\":\"no window\"}");exit(1)}
let cfg=SCStreamConfiguration();cfg.width=Int(w.frame.width);cfg.height=Int(w.frame.height);cfg.minimumFrameInterval=CMTime(value:1,timescale:240);cfg.queueDepth=8;cfg.showsCursor=false
let o=Out(), s=SCStream(filter:SCContentFilter(desktopIndependentWindow:w),configuration:cfg,delegate:nil)
try s.addStreamOutput(o,type:.screen,sampleHandlerQueue:DispatchQueue(label:"o",qos:.userInteractive));try await s.startCapture()
try "go".write(toFile:CommandLine.arguments[3]+"/go",atomically:true,encoding:.utf8)
try await Task.sleep(nanoseconds:UInt64(secs*1e9));try await s.stopCapture()
print("{\"win\":\"\(Int(w.frame.width))x\(Int(w.frame.height))\",\"t\":\(o.t)}")
