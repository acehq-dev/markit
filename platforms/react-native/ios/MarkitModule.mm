#import "MarkitModule.h"

#import "MarkitReactNative-Swift.h"

@implementation MarkitModule

+ (NSString *)moduleName
{
  return @"Markit";
}

// JavaScript asks for the module before it renders anything, so the screen is known by the first layout.
+ (BOOL)requiresMainQueueSetup
{
  return YES;
}

- (instancetype)init
{
  if (self = [super init]) {
    [MarkitLooks.shared start];
  }
  return self;
}

- (NSNumber *)append:(NSInteger)answer markdown:(NSString *)markdown finished:(BOOL)finished
{
  MarkitHostedAnswer *hosted = [MarkitHostedAnswer named:answer];
  [hosted append:markdown finished:finished];
  return @(hosted != nil);
}

- (NSNumber *)makeRoom:(NSInteger)answer slot:(NSString *)slot height:(double)height
{
  MarkitHostedAnswer *hosted = [MarkitHostedAnswer named:answer];
  [hosted makeRoom:height slot:slot];
  return @(hosted != nil);
}

- (NSNumber *)addTheme:(NSString *)json
{
  return @([MarkitLooks.shared add:json]);
}

- (NSNumber *)prepare:(NSString *)markdown
               flavor:(NSInteger)flavor
                width:(double)width
                theme:(NSInteger)theme
        collapseAbove:(NSInteger)collapseAbove
         visibleLines:(NSInteger)visibleLines
                tasks:(BOOL)tasks
                draws:(BOOL)draws
{
  [MarkitHostedAnswer prepare:markdown
                       flavor:flavor
                        width:width
                        theme:theme
                collapseAbove:collapseAbove
                 visibleLines:visibleLines
                        tasks:tasks
                        draws:draws];
  return @YES;
}

- (void)highlight:(NSString *)source
         language:(NSString *)language
          resolve:(RCTPromiseResolveBlock)resolve
           reject:(RCTPromiseRejectBlock)reject
{
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSError *error;
    NSString *runs = [MarkitCode runsIn:source language:language error:&error];
    if (runs) {
      resolve(runs);
    } else {
      reject(@"Markit", error.localizedDescription, error);
    }
  });
}

- (std::shared_ptr<facebook::react::TurboModule>)getTurboModule:(const facebook::react::ObjCTurboModule::InitParams &)params
{
  return std::make_shared<facebook::react::NativeMarkitSpecJSI>(params);
}

@end
