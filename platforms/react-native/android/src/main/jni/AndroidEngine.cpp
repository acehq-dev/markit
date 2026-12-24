#include <react/renderer/components/MarkitSpec/Answer.h>

#include <fbjni/fbjni.h>
#include <bit>
#include <cstdint>

namespace markit {

namespace {

namespace jni = facebook::jni;

struct JHostedAnswer : jni::JavaClass<JHostedAnswer> {
  static constexpr auto kJavaDescriptor = "Ldev/markit/react/HostedAnswer;";
};

/** Two floats in one long: an object would cost more to pass than the call itself. */
Extent unpack(jlong packed) {
  const auto bits = static_cast<uint64_t>(packed);
  return {std::bit_cast<float>(static_cast<uint32_t>(bits >> 32)), std::bit_cast<float>(static_cast<uint32_t>(bits))};
}

class AndroidEngine final : public Engine {
 public:
  AndroidEngine(long serial, int name, const std::string& markdown, bool finished, int flavor) {
    jni::ThreadScope scope;
    static const auto type = JHostedAnswer::javaClassStatic();
    static const auto create = type->getConstructor<JHostedAnswer::javaobject(jlong, jint, jstring, jboolean, jint)>();
    const auto text = jni::make_jstring(markdown);
    answer_ = jni::make_global(type->newObject(
        create, static_cast<jlong>(serial), static_cast<jint>(name), text.get(), static_cast<jboolean>(finished), static_cast<jint>(flavor)));
  }

  ~AndroidEngine() override {
    jni::ThreadScope scope;
    static const auto close = JHostedAnswer::javaClassStatic()->getMethod<void()>("close");
    close(answer_);
    answer_.reset();
  }

  Extent measure(int ticket, float width, const Look& look) override {
    jni::ThreadScope scope;
    static const auto measure =
        JHostedAnswer::javaClassStatic()->getMethod<jlong(jint, jfloat, jint, jint, jint, jboolean, jboolean)>("measure");
    return unpack(measure(
        answer_, ticket, width, look.theme, look.collapseAbove, look.visibleLines,
        static_cast<jboolean>(look.tasks), static_cast<jboolean>(look.draws)));
  }

 private:
  jni::global_ref<JHostedAnswer::javaobject> answer_;
};

} // namespace

std::unique_ptr<Engine> makeEngine(long serial, int name, const std::string& markdown, bool finished, int flavor) {
  return std::make_unique<AndroidEngine>(serial, name, markdown, finished, flavor);
}

} // namespace markit

extern "C" JNIEXPORT void JNICALL
Java_dev_markit_react_HostedAnswer_resized(JNIEnv*, jclass, jlong serial, jint ticket, jfloat width, jfloat height) {
  markit::Answer::resized(static_cast<long>(serial), ticket, {width, height});
}
