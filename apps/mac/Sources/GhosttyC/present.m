#import <QuartzCore/QuartzCore.h>

// Ghostty calls this for each finished Metal frame. Swapping the layer's
// IOSurface needs no AppKit call, so it never waits for the main thread.
void prospero_present_frame(dispatch_block_t frame) {
  static dispatch_queue_t queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    queue = dispatch_queue_create("ai.prospero.ghostty.present",
      dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
  });
  dispatch_async(queue, ^{
    @autoreleasepool {
      [CATransaction begin];
      [CATransaction setDisableActions:YES];
      [CATransaction lock];
      frame();
      [CATransaction unlock];
      [CATransaction commit];
    }
  });
}
