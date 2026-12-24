#import <React/RCTBridgeModule.h>
#import <UIKit/UIKit.h>
#import <mutex>
#import <time.h>

// CPU time of the two threads that must stay quick. Unlike the clock on the
// wall it does not count the time other programs keep them waiting.

static double Worked(void)
{
  return static_cast<double>(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6;
}

static std::mutex guard;
static double total;
static double longest;

/// Adds up the turns of the main run loop, each with the drawing it ends in.
static void WatchMainThread(void)
{
  static double start;
  start = Worked();
  auto wake = CFRunLoopObserverCreateWithHandler(nullptr, kCFRunLoopAfterWaiting, true, LONG_MIN, ^(CFRunLoopObserverRef, CFRunLoopActivity) {
    start = Worked();
  });
  auto sleep = CFRunLoopObserverCreateWithHandler(nullptr, kCFRunLoopBeforeWaiting, true, LONG_MAX, ^(CFRunLoopObserverRef, CFRunLoopActivity) {
    const auto spent = Worked() - start;
    start = Worked();
    std::scoped_lock lock(guard);
    total += spent;
    longest = std::max(longest, spent);
  });
  CFRunLoopAddObserver(CFRunLoopGetMain(), wake, kCFRunLoopCommonModes);
  CFRunLoopAddObserver(CFRunLoopGetMain(), sleep, kCFRunLoopCommonModes);
}

@interface Bench : NSObject <RCTBridgeModule>
@end

@implementation Bench

RCT_EXPORT_MODULE()

+ (BOOL)requiresMainQueueSetup
{
  return YES;
}

- (instancetype)init
{
  if (self = [super init]) {
    WatchMainThread();
  }
  return self;
}

RCT_EXPORT_BLOCKING_SYNCHRONOUS_METHOD(cpu)
{
  return @(Worked());
}

RCT_EXPORT_BLOCKING_SYNCHRONOUS_METHOD(main)
{
  std::scoped_lock lock(guard);
  NSDictionary *spent = @{@"total" : @(total), @"longest" : @(longest)};
  total = 0;
  longest = 0;
  return spent;
}

RCT_EXPORT_BLOCKING_SYNCHRONOUS_METHOD(log : (NSString *)line)
{
  fprintf(stderr, "MarkitBench %s\n", line.UTF8String);
  return @YES;
}

@end
