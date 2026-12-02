#![allow(missing_docs)]

use super::Interconnect;
use crate::driver::DecodeConfig;
use serenity_voice_model::id::UserId;
use std::{
    collections::HashMap,
    sync::{Arc, RwLock},
};

pub enum UdpRxMessage {
    SetConfig(DecodeConfig),
    ReplaceInterconnect(Interconnect),
}

#[derive(Debug)]
pub struct SsrcTracker {
    // Sharing each binding separately distinguishes a rejoin from an unchanged
    // announcement, even when the user ID and SSRC are both reused.
    sources: RwLock<Option<HashMap<u32, Arc<UserId>>>>,
}

impl Default for SsrcTracker {
    fn default() -> Self {
        Self {
            sources: RwLock::new(Some(HashMap::new())),
        }
    }
}

impl SsrcTracker {
    pub fn bind(&self, user: UserId, ssrc: u32) {
        if user.0 == 0 || ssrc == 0 {
            return;
        }
        let mut guard = self.sources.write().unwrap();
        let Some(sources) = guard.as_mut() else {
            return;
        };
        if sources.get(&ssrc).is_some_and(|source| **source == user) {
            return;
        }
        sources.retain(|_, source| **source != user);
        sources.insert(ssrc, Arc::new(user));
    }

    pub fn unbind(&self, user: UserId) {
        if let Some(sources) = self.sources.write().unwrap().as_mut() {
            sources.retain(|_, source| **source != user);
        }
    }

    pub fn source(&self, ssrc: u32) -> Option<Arc<UserId>> {
        self.sources.read().unwrap().as_ref()?.get(&ssrc).cloned()
    }

    pub fn close(&self) {
        self.sources.write().unwrap().take();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rebind_preserves_only_the_current_audio_source() {
        let tracker = SsrcTracker::default();
        let first = UserId(41);
        let second = UserId(42);
        tracker.bind(first, 7);
        let source = tracker.source(7).unwrap();
        tracker.bind(first, 7);
        tracker.bind(first, 0);
        assert!(Arc::ptr_eq(&source, &tracker.source(7).unwrap()));

        tracker.bind(first, 9);
        assert!(tracker.source(7).is_none());
        tracker.bind(second, 9);
        tracker.unbind(first);
        assert_eq!(tracker.source(9).as_deref(), Some(&second));
        tracker.unbind(second);
        assert!(tracker.source(9).is_none());

        tracker.bind(first, 7);
        assert!(!Arc::ptr_eq(&source, &tracker.source(7).unwrap()));
        tracker.close();
        tracker.bind(first, 7);
        assert!(tracker.source(7).is_none());
    }
}
