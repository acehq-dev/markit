#import "MarkitAnswerComponentView.h"

#import <React/RCTConversions.h>
#import <react/renderer/components/MarkitSpec/MarkitAnswerShadowNode.h>

#import "MarkitReactNative-Swift.h"

using namespace facebook::react;

@interface MarkitAnswerComponentView () <MarkitAnswerEvents>
@end

@implementation MarkitAnswerComponentView {
  MarkitAnswerView *_view;
}

+ (ComponentDescriptorProvider)componentDescriptorProvider
{
  return concreteComponentDescriptorProvider<MarkitAnswerComponentDescriptor>();
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (self = [super initWithFrame:frame]) {
    _props = MarkitAnswerShadowNode::defaultSharedProps();
    _view = [[MarkitAnswerView alloc] initWithFrame:self.bounds];
    self.contentView = _view;
  }
  return self;
}

// The shadow node reads the other props: they decide the layout, which the view only shows.
- (void)updateProps:(const Props::Shared &)props oldProps:(const Props::Shared &)oldProps
{
  const auto &before = static_cast<const MarkitAnswerProps &>(*_props);
  const auto &after = static_cast<const MarkitAnswerProps &>(*props);
  if (before.selectable != after.selectable) {
    [_view letSelect:after.selectable];
  }
  if (before.draws != after.draws) {
    [_view tellSlots:after.draws events:self];
  }
  if (before.answer != after.answer) {
    [_view showWithName:after.answer events:self];
  }
  [super updateProps:props oldProps:oldProps];
}

- (void)prepareForRecycle
{
  [super prepareForRecycle];
  [_view showWithName:0 events:self];
  [_view tellSlots:NO events:self];
  const auto &none = MarkitAnswerShadowNode::defaultSharedProps();
  [_view letSelect:static_cast<const MarkitAnswerProps &>(*none).selectable];
  _props = none;
}

#pragma mark - MarkitAnswerEvents

- (const MarkitAnswerEventEmitter *)emitter
{
  return static_cast<const MarkitAnswerEventEmitter *>(_eventEmitter.get());
}

- (void)followedWithLink:(NSString *)link
{
  if (const auto *emitter = [self emitter]) {
    emitter->onLink({.url = RCTStringFromNSString(link)});
  }
}

- (void)followedWithReferenceOfKind:(NSString *)kind target:(NSString *)target
{
  if (const auto *emitter = [self emitter]) {
    emitter->onReference({.kind = RCTStringFromNSString(kind), .target = RCTStringFromNSString(target)});
  }
}

- (void)tappedWithTaskAt:(NSInteger)index offset:(NSInteger)offset checked:(BOOL)checked
{
  if (const auto *emitter = [self emitter]) {
    emitter->onTask({.index = static_cast<int>(index), .offset = static_cast<int>(offset), .checked = static_cast<bool>(checked)});
  }
}

- (void)failedWithMessage:(NSString *)message
{
  if (const auto *emitter = [self emitter]) {
    emitter->onFailure({.message = RCTStringFromNSString(message)});
  }
}

- (void)placedWithSlots:(NSArray<MarkitHostedSlot *> *)slots
{
  const auto *emitter = [self emitter];
  if (emitter == nullptr) {
    return;
  }
  MarkitAnswerEventEmitter::OnSlots event;
  for (MarkitHostedSlot *slot in slots) {
    event.slots.push_back({
        .key = RCTStringFromNSString(slot.key),
        .kind = RCTStringFromNSString(slot.kind),
        .name = RCTStringFromNSString(slot.name),
        .source = RCTStringFromNSString(slot.source),
        .left = slot.frame.origin.x,
        .top = slot.frame.origin.y,
        .width = slot.frame.size.width,
        .height = slot.frame.size.height,
    });
  }
  emitter->onSlots(event);
}

@end
