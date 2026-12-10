//! Lock acquisition that recovers from poisoning instead of cascading it.
//!
//! A panic while a guard is held poisons its mutex. The usual `lock().unwrap()`
//! then panics in every later caller, turning one bad event into a permanent
//! failure of every lock-protected subsystem. Recovering the guard keeps the
//! protected data (which callers rebuild or replace wholesale) usable. This is
//! only sound where the guard is not held across an invariant the panic could
//! leave half-updated; the core's locks guard replaceable snapshots and queues.

use std::sync::{Mutex, MutexGuard, RwLock, RwLockReadGuard, RwLockWriteGuard};

/// `Mutex::lock` that returns the guard even when the mutex is poisoned.
pub trait LockRecover<T> {
    fn lock_recover(&self) -> MutexGuard<'_, T>;
}

impl<T> LockRecover<T> for Mutex<T> {
    fn lock_recover(&self) -> MutexGuard<'_, T> {
        self.lock().unwrap_or_else(|e| e.into_inner())
    }
}

/// `RwLock::read` / `RwLock::write` that recover from poisoning.
pub trait RwLockRecover<T> {
    fn read_recover(&self) -> RwLockReadGuard<'_, T>;
    fn write_recover(&self) -> RwLockWriteGuard<'_, T>;
}

impl<T> RwLockRecover<T> for RwLock<T> {
    fn read_recover(&self) -> RwLockReadGuard<'_, T> {
        self.read().unwrap_or_else(|e| e.into_inner())
    }

    fn write_recover(&self) -> RwLockWriteGuard<'_, T> {
        self.write().unwrap_or_else(|e| e.into_inner())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Arc;

    #[test]
    fn poisoned_mutex_recovers_instead_of_cascading() {
        let mutex = Arc::new(Mutex::new(1));
        let held = mutex.clone();
        let panicked = std::thread::spawn(move || {
            let _guard = held.lock().unwrap();
            panic!("poison it");
        });
        assert!(panicked.join().is_err());
        assert!(mutex.lock().is_err());
        *mutex.lock_recover() = 2;
        assert_eq!(*mutex.lock_recover(), 2);
    }

    #[test]
    fn poisoned_rwlock_recovers_reads_and_writes() {
        let lock = Arc::new(RwLock::new(vec![1]));
        let held = lock.clone();
        let panicked = std::thread::spawn(move || {
            let _guard = held.write().unwrap();
            panic!("poison it");
        });
        assert!(panicked.join().is_err());
        assert!(lock.read().is_err());
        assert!(lock.write().is_err());
        lock.write_recover().push(2);
        assert_eq!(lock.read_recover().as_slice(), [1, 2]);
    }
}
