# Message context navigation

Search results and the pinned-message popover load a bounded `messagesAround` page for a known channel, DM or stored thread. Changing channel for a jump skips the usual latest-history request. Unknown destinations produce a navigation error instead of silently opening another timeline; the user can open the server to load channel metadata and retry. This does not discover arbitrary unprojected threads.

A successful response creates a separate context window, locates and temporarily highlights the target table row. A missing/deleted target shows an explicit error with retry. Context is read-only until Return to latest; unrelated live arrivals are not appended across an unknown gap. Updates/deletes of loaded rows and pending-send echoes still apply. The context can page toward older history within the normal retained-window limit; forward pagination is not implemented. Around-page length alone does not establish the older boundary. Return to latest fetches the current window and resumes normal live delivery.

Generation guards reject late around pages after reset/return; snapshot tombstones and newer row versions win over history. Wrong-channel rows are rejected. Pending/failed sends survive window replacement. The table scrolls to the target and uses a two-second native selection highlight; rendered scrolling/appearance and VoiceOver remain manually unverified.

Offline tests cover isolated context/live arrivals, return to latest, delete during around, stale response, missing target/retry, wrong-channel response, known DM/thread model navigation with one around request and no extra latest request, and locating the table row. No real account or app window was used.
