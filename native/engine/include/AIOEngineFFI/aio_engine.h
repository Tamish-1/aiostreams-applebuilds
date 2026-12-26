// AIOStreams' torrent and usenet engine host, as native/engine/src/lib.rs exports it to the iPhone, iPad and
// Apple TV apps. Strings passed in are NUL-terminated UTF-8, read only during the call; a `char *` returned
// belongs to the caller, who frees it with aio_engine_free.
#pragma once

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Gets a NUL-terminated string, valid only during the call, on one of the engine's threads.
typedef void (*aio_engine_callback)(void *context, const char *text);

/// The engine's release, such as "1.2.2"; static, not to be freed.
const char *aio_engine_version(void);

/// The engine's log lines at Info and above, as "LEVEL target: message", its panics included. Once per process;
/// false when a logger was already set.
bool aio_engine_set_logger(aio_engine_callback on_line, void *context);

/// Starts the host unless one runs, with its state and disk cache in `dir` and each message for the page passed to
/// `on_message` with `context`, as JSON; also {"type":"engine-ended"} if it ends without being stopped. `profile` is
/// "phone", "tv", "lite", "desktop" or "server". It knows nothing of an earlier host's settings or streams. Waits up
/// to five seconds for one stopped just before to let go of `dir`. NULL once it runs, else why not.
char *aio_engine_start(const char *dir, const char *profile, aio_engine_callback on_message, void *context);

/// Whether a host runs: started, not stopped since, and not ended by itself.
bool aio_engine_is_running(void);

/// Stops the host and both engines, with every stream they serve, before the system suspends the app and takes its
/// sockets. Waits up to two seconds for them. Whether one was running.
bool aio_engine_stop(void);

/// A page message as JSON; false when it's none of the host's, or none runs.
bool aio_engine_send(const char *json);

/// Opens a release's file for a download under the app's own key, whatever the page closes, and blocks for up to
/// `timeout_ms` until it can be read: {"url"} or {"error"}. `held` is JSON with the page's "torrent" or "usenet", and
/// "choose".
char *aio_engine_hold(const char *key, const char *held, uint64_t timeout_ms);

/// Closes that file, or stops waiting for it, which returns aio_engine_hold at once.
void aio_engine_release(const char *key);

/// Frees a string the library handed out; NULL is fine.
void aio_engine_free(char *text);

#ifdef __cplusplus
}
#endif
