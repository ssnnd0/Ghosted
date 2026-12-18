// C ABI of ghosted-updater-ffi (Updater/ffi/src/lib.rs). Keep the two in step.
#ifndef GU_FFI_H
#define GU_FFI_H
#include <stddef.h>
#include <stdint.h>

typedef struct GuCallbacks {
    void *ctx;
    void (*log)(void *ctx, const char *message);
    void (*progress)(void *ctx, float fraction);
    // Writes the Apple verification code into `out` (NUL-terminated, capacity `cap`) and returns its
    // length, or returns 0 to cancel. `last_error` is NULL on the first try. Blocks.
    size_t (*ask_code)(void *ctx, const char *last_error, char *out, size_t cap);
} GuCallbacks;

// Signs the IPA with the Apple ID and installs it on the phone at `host` (the loopback tunnel).
// Returns 0 on success (err_out then holds the Apple team id) or 1 on failure (err_out holds the message).
int32_t gu_install(const char *ipa_path, const char *apple_id, const char *password,
                   const uint8_t *pairing, size_t pairing_len, const char *host,
                   const char *support_dir, GuCallbacks callbacks, char *err_out, size_t err_cap);
#endif
