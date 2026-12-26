// Single-instance lock: an existence-based named mutex, one per process.

///|
/// Try to become the singleton for `mutex_name`.
/// Returns 0 when acquired, 1 when the mutex already exists (another instance
/// holds it), and a negative `-Win32 error` for any other failure.
/// The lock is held by keeping the mutex handle open; call `lock_release`
/// (or let the process exit) to release it. Only one lock per process.
pub fn lock_acquire(mutex_name : String) -> Int32 {
  cm_ipc_lock_acquire_raw(@utf8.encode(mutex_name))
}

///|
/// Release the process-wide lock acquired by `lock_acquire` (no-op if none).
pub fn lock_release() -> Unit {
  cm_ipc_lock_release_raw()
}
