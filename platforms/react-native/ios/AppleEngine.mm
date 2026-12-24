#include <react/renderer/components/MarkitSpec/Answer.h>

#import <UIKit/UIKit.h>

#import "MarkitReactNative-Swift.h"

namespace markit {

namespace {

class AppleEngine final : public Engine {
 public:
  AppleEngine(long serial, int name, const std::string &markdown, bool finished, int flavor)
  {
    answer_ = [[MarkitHostedAnswer alloc] initWithName:name
                                              markdown:[[NSString alloc] initWithBytes:markdown.data()
                                                                                length:markdown.size()
                                                                              encoding:NSUTF8StringEncoding] ?: @""
                                              finished:finished
                                                flavor:flavor
                                               resized:^(NSInteger ticket, CGSize size) {
                                                 Answer::resized(
                                                     serial, static_cast<int>(ticket),
                                                     {static_cast<float>(size.width), static_cast<float>(size.height)});
                                               }];
  }

  ~AppleEngine() override
  {
    [answer_ close];
  }

  Extent measure(int ticket, float width, const Look &look) override
  {
    // Called from threads of React Native's own, which drain nothing in between.
    @autoreleasepool {
      const auto size = [answer_ measureWithTicket:ticket
                                             width:width
                                             theme:look.theme
                                     collapseAbove:look.collapseAbove
                                      visibleLines:look.visibleLines
                                             tasks:look.tasks
                                             draws:look.draws];
      return {static_cast<float>(size.width), static_cast<float>(size.height)};
    }
  }

 private:
  MarkitHostedAnswer *answer_;
};

} // namespace

std::unique_ptr<Engine> makeEngine(long serial, int name, const std::string &markdown, bool finished, int flavor)
{
  @autoreleasepool {
    return std::make_unique<AppleEngine>(serial, name, markdown, finished, flavor);
  }
}

} // namespace markit
