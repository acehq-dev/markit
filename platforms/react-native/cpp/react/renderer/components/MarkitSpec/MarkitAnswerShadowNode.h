#pragma once

#include "Answer.h"

#include <react/renderer/components/MarkitSpec/EventEmitters.h>
#include <react/renderer/components/MarkitSpec/Props.h>
#include <react/renderer/components/view/ConcreteViewShadowNode.h>
#include <react/renderer/core/ConcreteComponentDescriptor.h>

#ifdef RN_SERIALIZABLE_STATE
#include <folly/dynamic.h>
#endif

namespace facebook::react {

extern const char MarkitAnswerComponentName[];

/** The answer, and the size its newest text needs. */
struct MarkitAnswerState {
  std::shared_ptr<markit::Answer> answer;
  markit::Fit fit;

  MarkitAnswerState() = default;
  MarkitAnswerState(std::shared_ptr<markit::Answer> answer, markit::Fit fit) : answer(std::move(answer)), fit(fit) {}

#ifdef RN_SERIALIZABLE_STATE
  MarkitAnswerState(const MarkitAnswerState& previous, folly::dynamic /*data*/) : MarkitAnswerState(previous) {}
  folly::dynamic getDynamic() const {
    return folly::dynamic::object();
  }
#endif
};

class MarkitAnswerShadowNode final
    : public ConcreteViewShadowNode<MarkitAnswerComponentName, MarkitAnswerProps, MarkitAnswerEventEmitter, MarkitAnswerState> {
 public:
  using ConcreteViewShadowNode::ConcreteViewShadowNode;

  static ShadowNodeTraits BaseTraits() {
    auto traits = ConcreteViewShadowNode::BaseTraits();
    traits.set(ShadowNodeTraits::Trait::LeafYogaNode);
    traits.set(ShadowNodeTraits::Trait::MeasurableYogaNode);
    return traits;
  }

  static MarkitAnswerState initialStateData(
      const Props::Shared& props,
      const ShadowNodeFamily::Shared& family,
      const ComponentDescriptor& descriptor);

  Size measureContent(const LayoutContext& context, const LayoutConstraints& constraints) const override;
};

using MarkitAnswerComponentDescriptor = ConcreteComponentDescriptor<MarkitAnswerShadowNode>;

} // namespace facebook::react
