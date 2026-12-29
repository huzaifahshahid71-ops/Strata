#pragma once
#include "crypto/backend.hpp"

namespace apple_auth::crypto {
template <class Buffer> class WipeOnExit {
    Buffer& value_;
  public:
    explicit WipeOnExit(Buffer& value) noexcept : value_(value) {}
    WipeOnExit(const WipeOnExit&) = delete;
    WipeOnExit& operator=(const WipeOnExit&) = delete;
    ~WipeOnExit() { wipe(value_.data(), value_.size()); }
};
} // namespace apple_auth::crypto
