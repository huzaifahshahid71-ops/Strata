#pragma once
#include "adi/internal.hpp"
#include "crypto/backend.hpp"
#include <mbedtls/aes.h>

namespace apple_auth::detail {
class Aes128Cipher {
    crypto::Context<mbedtls_aes_context, mbedtls_aes_init, mbedtls_aes_free> context_;
    bool encrypt_;
  public:
    Aes128Cipher(std::span<const std::uint8_t, 16> key, bool encrypt) : encrypt_(encrypt) {
        crypto::check(encrypt ? mbedtls_aes_setkey_enc(context_.get(), key.data(), 128)
                              : mbedtls_aes_setkey_dec(context_.get(), key.data(), 128),
                       "AES key setup failed");
    }
    AesBlock process(AesBlock input) {
        AesBlock output{};
        crypto::check(mbedtls_aes_crypt_ecb(context_.get(),
            encrypt_ ? MBEDTLS_AES_ENCRYPT : MBEDTLS_AES_DECRYPT, input.data(), output.data()),
            "AES block operation failed");
        return output;
    }
};
} // namespace apple_auth::detail
