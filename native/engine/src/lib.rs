//! AIOStreams' engine host for the iPhone, iPad and Apple TV apps: torrents and usenet releases the page
//! opens, served on loopback to the player, with what happens to them sent back as JSON messages. The
//! same calls the Android app makes through JNI (AIOStreams'
//! packages/android/natives/rust/src/engine_host.rs), as C functions for Swift
//! (include/AIOEngineFFI/aio_engine.h), and two more: `aio_engine_stop` and `aio_engine_is_running`.
//!
//! iOS and tvOS take a suspended app's sockets away, the host's loopback listener among them, whose
//! accept loop then fails at once and for good. So the app stops the host before that, and starts another
//! once it's back, with the settings and streams it wants it to have: a new host knows none.
//!
//! Strings passed in are NUL-terminated UTF-8, only read during the call. Strings handed out as
//! `*mut c_char` belong to the caller, who frees them with `aio_engine_free`.
//!
//! A panic unwinding out of an `extern "C"` function aborts the process, so every one here runs its body
//! under `guarded` and answers as if it failed instead. One on the engine's own threads ends only that
//! thread; the panic hook `aio_engine_set_logger` installs logs either.

use std::collections::HashSet;
use std::ffi::{CStr, CString, c_char, c_void};
use std::panic::{self, AssertUnwindSafe};
use std::ptr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, OnceLock};
use std::time::{Duration, Instant};

use host::{Held, Host, Profile};

/// How long a new host waits for the one stopped before it to let go of the state folder.
const LET_GO: Duration = Duration::from_secs(5);
/// How long a stop waits for it, with the system about to suspend the app.
const STOPPING: Duration = Duration::from_secs(2);
/// Said by this library itself, not the engine: the host ended without being stopped.
const ENDED: &str = r#"{"type":"engine-ended"}"#;

static STATE: Mutex<State> = Mutex::new(State {
    running: None,
    stopping: None,
});

struct State {
    running: Option<Running>,
    /// The host stopped last, until it has let go of everything.
    stopping: Option<Arc<Stopped>>,
}

struct Running {
    /// Shared with a hold under way, so it can wait without the lock; the host stops once both let go.
    host: Arc<Host>,
    /// The holds still waiting for an address.
    waiting: Arc<Mutex<HashSet<String>>>,
    stopped: Arc<Stopped>,
    /// Set until it has started, and as it's stopped: what it still says is of streams that are gone.
    quiet: Arc<AtomicBool>,
}

/// Gets a NUL-terminated string, valid only during the call, on one of the engine's threads.
pub type Callback = extern "C" fn(context: *mut c_void, text: *const c_char);

#[derive(Clone, Copy)]
struct Sink {
    call: Callback,
    context: *mut c_void,
}

// The app keeps `context` alive for the process and takes calls on any thread.
unsafe impl Send for Sink {}
unsafe impl Sync for Sink {}

impl Sink {
    fn say(&self, text: &str) {
        // A NUL can't cross into C; JSON has none unescaped, so only a log line loses one.
        let text = CString::new(text.replace('\0', "")).unwrap_or_default();
        (self.call)(self.context, text.as_ptr());
    }
}

/// Whether a host has finished stopping.
#[derive(Default)]
struct Stopped {
    done: Mutex<bool>,
    told: Condvar,
}

impl Stopped {
    /// Whether it had stopped within `longest`.
    fn wait(&self, longest: Duration) -> bool {
        let done = self.done.lock().unwrap_or_else(|e| e.into_inner());
        let (done, _) = self
            .told
            .wait_timeout_while(done, longest, |done| !*done)
            .unwrap_or_else(|e| e.into_inner());
        *done
    }

    fn is_done(&self) -> bool {
        *self.done.lock().unwrap_or_else(|e| e.into_inner())
    }
}

/// What a host speaks through. Its worker owns the closure this is in and drops it only once it has stopped
/// the engines and they have let go of the state folder, so this going says when. A worker that panicked
/// drops it too, which `Host::send` says nothing of: without the word the app gets here, its streams would
/// never open until it next stopped the host.
struct Voice {
    sink: Sink,
    quiet: Arc<AtomicBool>,
    stopped: Arc<Stopped>,
}

impl Voice {
    fn say(&self, json: &str) {
        if !self.quiet.load(Ordering::Acquire) {
            self.sink.say(json);
        }
    }
}

impl Drop for Voice {
    fn drop(&mut self) {
        *self.stopped.done.lock().unwrap_or_else(|e| e.into_inner()) = true;
        self.stopped.told.notify_all();
        self.say(ENDED);
    }
}

fn state() -> MutexGuard<'static, State> {
    // A panic under the lock leaves nothing half-done that matters here.
    STATE.lock().unwrap_or_else(|e| e.into_inner())
}

impl State {
    /// The host that runs, unless its worker has ended, which takes nothing more.
    fn live(&self) -> Option<&Running> {
        self.running.as_ref().filter(|r| !r.stopped.is_done())
    }
}

/// `body`'s answer, or `failed` if it panicked.
fn guarded<T>(failed: T, body: impl FnOnce() -> T) -> T {
    panic::catch_unwind(AssertUnwindSafe(body)).unwrap_or(failed)
}

/// # Safety
/// `text` is null or a NUL-terminated string.
unsafe fn read(text: *const c_char) -> Option<String> {
    if text.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(text) }
        .to_str()
        .ok()
        .map(str::to_owned)
}

fn handed_out(text: String) -> *mut c_char {
    CString::new(text.replace('\0', "")).map_or(ptr::null_mut(), CString::into_raw)
}

/// The engine's release, such as "1.2.2"; static, not to be freed.
#[unsafe(no_mangle)]
pub extern "C" fn aio_engine_version() -> *const c_char {
    static VERSION: OnceLock<CString> = OnceLock::new();
    VERSION
        .get_or_init(|| CString::new(host::VERSION).unwrap_or_default())
        .as_ptr()
}

/// Sends the engine's log lines at Info and above to `on_line`, as "LEVEL target: message", panics
/// included, which otherwise go to a standard error nobody reads. Once per process; false when a logger was
/// already set.
#[unsafe(no_mangle)]
pub extern "C" fn aio_engine_set_logger(on_line: Callback, context: *mut c_void) -> bool {
    struct Logger(Sink);
    impl log::Log for Logger {
        fn enabled(&self, metadata: &log::Metadata) -> bool {
            metadata.level() <= log::Level::Info
        }
        fn log(&self, record: &log::Record) {
            if self.enabled(record.metadata()) {
                self.0
                    .say(&format!("{} {}: {}", record.level(), record.target(), record.args()));
            }
        }
        fn flush(&self) {}
    }
    guarded(false, || {
        let sink = Sink {
            call: on_line,
            context,
        };
        let set = log::set_boxed_logger(Box::new(Logger(sink))).is_ok();
        if set {
            log::set_max_level(log::LevelFilter::Info);
            panic::set_hook(Box::new(|info| log::error!("panicked: {info}")));
        }
        set
    })
}

/// Starts the host unless one runs, once the one stopped before it has let go of `dir`, where the engine
/// keeps its state and disk cache. `on_message` gets `context` with each message of this host's for the page,
/// as JSON, and `{"type":"engine-ended"}` if it ends without being stopped. `profile` sizes its memory, peers
/// and upload: "phone", "tv", "lite", "desktop" or "server". Null once it runs, else why not, which is logged
/// too, for `aio_engine_free`.
///
/// # Safety
/// `dir` and `profile` are null or NUL-terminated strings.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn aio_engine_start(
    dir: *const c_char,
    profile: *const c_char,
    on_message: Callback,
    context: *mut c_void,
) -> *mut c_char {
    let started = guarded(Err("the engine host panicked as it started".into()), || {
        let dir = unsafe { read(dir) }.ok_or("the engine host needs a directory")?;
        let profile = match unsafe { read(profile) }.as_deref() {
            Some("phone") => Profile::Phone,
            Some("tv") => Profile::Tv,
            Some("lite") => Profile::Lite,
            Some("desktop") => Profile::Desktop,
            Some("server") => Profile::Server,
            other => return Err(format!("no engine profile {}", other.unwrap_or_default())),
        };
        let sink = Sink {
            call: on_message,
            context,
        };
        start(dir, profile, sink)
    });
    match started {
        Ok(()) => ptr::null_mut(),
        Err(why) => {
            log::error!("{why}");
            handed_out(why)
        }
    }
}

fn start(dir: String, profile: Profile, sink: Sink) -> Result<(), String> {
    let mut state = state();
    loop {
        if state.live().is_some() {
            return Ok(());
        }
        if state.running.take().is_some() {
            log::warn!("the engine host had ended; starting another");
        }
        let Some(stopping) = state.stopping.take() else {
            break;
        };
        // Without the lock, so a stop or a message from another thread isn't held up behind it.
        drop(state);
        stopping.wait(LET_GO);
        // Another thread may have started one meanwhile.
        state = self::state();
    }
    let stopped = Arc::new(Stopped::default());
    // Until it has started, so one that can't doesn't also say it ended; it has nothing else to say before then.
    let quiet = Arc::new(AtomicBool::new(true));
    let voice = Voice {
        sink,
        quiet: quiet.clone(),
        stopped: stopped.clone(),
    };
    let host = Host::start(dir.into(), profile, move |message| {
        voice.say(&message.to_json());
    })
    .map_err(|e| format!("the engine host didn't start: {e}"))?;
    quiet.store(false, Ordering::Release);
    if stopped.is_done() {
        return Err("the engine host ended as it started".into());
    }
    state.running = Some(Running {
        host: Arc::new(host),
        waiting: Arc::default(),
        stopped,
        quiet,
    });
    Ok(())
}

/// Whether a host runs: started, not stopped since, and its worker still going.
#[unsafe(no_mangle)]
pub extern "C" fn aio_engine_is_running() -> bool {
    guarded(false, || state().live().is_some())
}

/// Stops the host and both engines, with every stream they serve, and waits up to two seconds for them to
/// have let go; `aio_engine_start` starts another. Whether one was running.
#[unsafe(no_mangle)]
pub extern "C" fn aio_engine_stop() -> bool {
    guarded(false, stop)
}

fn stop() -> bool {
    let mut state = state();
    let Some(Running {
        host,
        waiting,
        stopped,
        quiet,
    }) = state.running.take()
    else {
        return false;
    };
    let ran = !stopped.is_done();
    quiet.store(true, Ordering::Release);
    // For a start meanwhile, which has to wait as well.
    state.stopping = Some(stopped.clone());
    drop(state);
    // Its worker quits with its last handle, which a hold still waiting has too until it's let go.
    // More than once, as one can still be about to ask.
    let since = Instant::now();
    loop {
        let keys = waiting.lock().unwrap_or_else(|e| e.into_inner()).clone();
        if keys.is_empty() || since.elapsed() >= STOPPING {
            break;
        }
        for key in &keys {
            host.release(key);
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    drop(host);
    stopped.wait(STOPPING);
    ran
}

/// A page message as JSON (`stream-open`, `engine-settings` and the rest); false when it's none of the
/// host's, or none runs.
///
/// # Safety
/// `json` is null or a NUL-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn aio_engine_send(json: *const c_char) -> bool {
    guarded(false, || match (state().live(), unsafe { read(json) }) {
        (Some(running), Some(json)) => running.host.send_json(&json),
        _ => false,
    })
}

/// Opens a release's file for the app itself, such as for a download, under its own `key`, and waits up to
/// `timeout_ms` for the address to read it at, so never on the main thread: `{"url"}` or `{"error"}`, for
/// `aio_engine_free`. `held` is JSON with the page's `torrent` or `usenet`, and `choose`. A torrent's file is
/// served only as verified. It stays open until `aio_engine_release` or a stop, whatever the page closes.
///
/// # Safety
/// `key` and `held` are null or NUL-terminated strings.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn aio_engine_hold(
    key: *const c_char,
    held: *const c_char,
    timeout_ms: u64,
) -> *mut c_char {
    let held = guarded(Err("the stream engine panicked".into()), || {
        let key = unsafe { read(key) }.ok_or("no key")?;
        let held = unsafe { read(held) }.ok_or("nothing to hold")?;
        hold(key, &held, Duration::from_millis(timeout_ms))
    });
    let answer = match held {
        Ok(url) => serde_json::json!({ "url": url }),
        Err(error) => serde_json::json!({ "error": error }),
    };
    handed_out(answer.to_string())
}

fn hold(key: String, held: &str, timeout: Duration) -> Result<String, String> {
    let held: Held = serde_json::from_str(held).map_err(|e| e.to_string())?;
    // Not under the lock, which a stop and the page's messages take meanwhile.
    let (host, waiting) = match state().live() {
        Some(running) => {
            let keys = &running.waiting;
            keys.lock().unwrap_or_else(|e| e.into_inner()).insert(key.clone());
            (running.host.clone(), keys.clone())
        }
        None => return Err("the engine isn't running".into()),
    };
    let answer = host.hold(&key, held, timeout);
    waiting.lock().unwrap_or_else(|e| e.into_inner()).remove(&key);
    answer
}

/// Closes a file `aio_engine_hold` opened, or stops waiting for it.
///
/// # Safety
/// `key` is null or a NUL-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn aio_engine_release(key: *const c_char) {
    guarded((), || {
        if let (Some(running), Some(key)) = (state().live(), unsafe { read(key) }) {
            running.host.release(&key);
        }
    })
}

/// Frees a string this library handed out; null is fine.
///
/// # Safety
/// `text` is null or came from this library, and is freed once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn aio_engine_free(text: *mut c_char) {
    if !text.is_null() {
        drop(unsafe { CString::from_raw(text) });
    }
}
