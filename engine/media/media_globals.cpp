// Shared media globals owned by libmotolii so mod_media and tests see one instance.
#include <atomic>

namespace motolii {

std::atomic<const char*> video_trouble{""};
std::atomic<long> video_late{0};
std::atomic<bool> mosh_done{false};

}  // namespace motolii
