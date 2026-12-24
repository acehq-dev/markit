#pragma once

#include <functional>
#include <memory>
#include <mutex>
#include <string>

namespace markit {

/** What an answer's layout depends on besides its width. */
struct Look {
  int theme{0};
  /** Only asks for a new layout when it changes: each engine reads the system's own setting. */
  float textScale{1};
  int collapseAbove{0};
  int visibleLines{0};
  bool tasks{false};
  bool draws{false};
  bool operator==(const Look&) const = default;
};

struct Extent {
  float width{0};
  float height{0};
};

/** An extent and what it was measured for. */
struct Fit {
  float offered{-1};
  Look look;
  Extent extent;
  bool covers(float width, const Look& other) const {
    return offered == width && look == other;
  }
};

/** The platform's answer: text, parser and layout. */
class Engine {
 public:
  virtual ~Engine() = default;
  /** Lays out for the width if that has not been done, and names the request `ticket`. */
  virtual Extent measure(int ticket, float width, const Look& look) = 0;
};

/**
 * One answer of a mounted <Markit>. It lives as long as a shadow node of its
 * family does, so nothing in JavaScript has to let go of it.
 */
class Answer {
 public:
  /** Called on any thread when the answer now needs another height. */
  using Resize = std::function<void(const Fit&)>;

  static std::shared_ptr<Answer> make(int name, const std::string& markdown, bool finished, int flavor, Resize resize);

  Extent measure(float width, const Look& look);

  /** The engine laid out newer text for the request `ticket`. */
  static void resized(long serial, int ticket, Extent extent);

 private:
  std::unique_ptr<Engine> engine_;
  Resize resize_;
  std::mutex mutex_;
  int ticket_{0};
  Fit asked_;
};

/** Defined for each platform. */
std::unique_ptr<Engine> makeEngine(long serial, int name, const std::string& markdown, bool finished, int flavor);

} // namespace markit
