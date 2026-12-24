#include "MarkitAnswerShadowNode.h"

#include <react/renderer/core/LayoutConstraints.h>
#include <react/renderer/core/StateUpdate.h>
#include <cmath>

namespace facebook::react {

const char MarkitAnswerComponentName[] = "MarkitAnswer";

namespace {

markit::Look lookOf(const MarkitAnswerProps& props) {
  return {props.theme, static_cast<float>(props.textScale), props.collapseAbove, props.visibleLines, props.tasks, props.draws};
}

/**
 * Commits a new height from the thread that found it, without waiting for
 * JavaScript or the main thread.
 */
void commit(const std::weak_ptr<const ShadowNodeFamily>& weak, const markit::Fit& fit) {
  const auto family = weak.lock();
  if (!family) {
    return;
  }
  auto change = [fit](const StateData::Shared& before) -> StateData::Shared {
    const auto& state = *std::static_pointer_cast<const MarkitAnswerState>(before);
    return std::make_shared<const MarkitAnswerState>(state.answer, fit);
  };
  std::const_pointer_cast<ShadowNodeFamily>(family)->dispatchRawState(
      StateUpdate{family, std::move(change)}, EventQueue::UpdateMode::unstable_Immediate);
}

} // namespace

MarkitAnswerState MarkitAnswerShadowNode::initialStateData(
    const Props::Shared& props,
    const ShadowNodeFamily::Shared& family,
    const ComponentDescriptor& /*descriptor*/) {
  const auto& given = static_cast<const MarkitAnswerProps&>(*props);
  std::weak_ptr<const ShadowNodeFamily> weak = family;
  auto answer = markit::Answer::make(
      given.answer, given.markdown, given.finished, given.flavor, [weak](const markit::Fit& fit) { commit(weak, fit); });
  return {std::move(answer), {}};
}

Size MarkitAnswerShadowNode::measureContent(
    const LayoutContext& /*context*/,
    const LayoutConstraints& constraints) const {
  const auto& props = getConcreteProps();
  const auto& state = getStateData();
  const auto width = static_cast<float>(constraints.maximumSize.width);
  if (!state.answer || !std::isfinite(width) || width <= 0) {
    return constraints.clamp({0, 0});
  }
  const auto look = lookOf(props);
  const auto extent = state.fit.covers(width, look) ? state.fit.extent : state.answer->measure(width, look);
  return constraints.clamp({props.hugs ? extent.width : constraints.maximumSize.width, extent.height});
}

} // namespace facebook::react
