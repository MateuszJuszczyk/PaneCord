# Video file lifetime

Remote inline video and gifv playback remain disabled. `MediaPipeline.playbackLease` is a foundation for a future player: it obtains bounded bytes through the existing CDN, signature, cancellation and cache policy, then creates a private temporary file outside the evictable cache. Retaining the lease retains the file; releasing it schedules deletion. Account invalidation immediately invalidates the generation and schedules deletion of all its playback files. The disk queue orders creation and deletion against logout, and late downloads cannot publish a lease for an old generation.

A player integration must retain the lease until the player, looper and observations are torn down, cancel pending loads on disappearance, and verify the session owner before starting playback. These guarantees have not been validated in a mounted UI or against a live account.
