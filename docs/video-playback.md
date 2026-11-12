# Video file lifetime

Inline video and looping gifv from the Discord CDN use private temporary files owned by the player. The existing URL allowlist, redirect, signature expiry and refresh rules apply; remote URLs are never passed to AVPlayer. Mock video continues to use its local playable URL. Other video providers open through the external URL router. Spoiler media remains lazy.

Each video is limited to 100 MiB. At most eight playback files and 256 MiB of playback files may be owned at once; a player that cannot acquire capacity falls back to its poster (inline video offers retry). Downloads retain the shared four-permit limit. Existing 64 MiB image and animation budgets are unchanged. File removal and account cache purging are asynchronous; logout invalidates the session immediately and schedules leased files for deletion.

The player cancels pending loads on source change and teardown, checks the account generation after loading, and detaches the player, looper and observations before releasing the lease. Reduce Motion displays a static gifv poster with manual playback. These paths have not been verified in a mounted native UI or against a live account.

Root added a native keyboard-accessible Play button, failed-looper observation and a mock-loader routing regression. Ownership tests do not decode a real movie or prove mounted player behavior. Final combined checks are reported separately.
