#include "Answer.h"

#include <unordered_map>

namespace markit {

namespace {

/** Answers by serial, for calls that come back from the platform. */
struct Living {
  std::mutex mutex;
  std::unordered_map<long, std::weak_ptr<Answer>> answers;
  long last{0};
};

Living& living() {
  static auto* shared = new Living();
  return *shared;
}

} // namespace

std::shared_ptr<Answer> Answer::make(int name, const std::string& markdown, bool finished, int flavor, Resize resize) {
  long serial = 0;
  auto& all = living();
  {
    std::scoped_lock lock(all.mutex);
    serial = ++all.last;
  }
  std::shared_ptr<Answer> answer(new Answer(), [serial](Answer* gone) {
    {
      std::scoped_lock lock(living().mutex);
      living().answers.erase(serial);
    }
    delete gone;
  });
  answer->resize_ = std::move(resize);
  {
    std::scoped_lock lock(all.mutex);
    all.answers[serial] = answer;
  }
  answer->engine_ = makeEngine(serial, name, markdown, finished, flavor);
  return answer;
}

Extent Answer::measure(float width, const Look& look) {
  int ticket = 0;
  {
    std::scoped_lock lock(mutex_);
    if (!asked_.covers(width, look)) {
      asked_ = {width, look, {}};
      ++ticket_;
    }
    ticket = ticket_;
  }
  return engine_->measure(ticket, width, look);
}

void Answer::resized(long serial, int ticket, Extent extent) {
  std::shared_ptr<Answer> answer;
  {
    auto& all = living();
    std::scoped_lock lock(all.mutex);
    const auto found = all.answers.find(serial);
    if (found != all.answers.end()) {
      answer = found->second.lock();
    }
  }
  if (!answer) {
    return;
  }
  Fit fit;
  {
    std::scoped_lock lock(answer->mutex_);
    if (ticket != answer->ticket_) {
      return;
    }
    fit = answer->asked_;
  }
  fit.extent = extent;
  answer->resize_(fit);
}

} // namespace markit
