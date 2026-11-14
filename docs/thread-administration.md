# Standalone threads and explicit locking

The Threads popover offers public/private standalone creation for ordinary text channels. Private creation includes an explicit member-invitation option. The HTTP bridge reads the current parent identity and validates guild and type before a single-attempt mutation. It checks the returned thread kind and parent before exposing the server response. The UI deduplicates pending creation, keeps errors visible, warns about ambiguous acceptance, rejects cancelled/changed-context results, and offers explicit Open only after success. Closing the creation sheet refreshes the authoritative list.

Lock and Unlock are separate menu actions, not a guessed toggle. The FFI reads the actual thread identity and validates guild/parent/type before the single-attempt patch. Existing AppModel action ownership supplies pending/error states, cancellation and reset/selection fences; successful operations reload the list without inventing a local lock badge. Discord remains responsible for permission enforcement, and rejection is shown to the user.

Core and Mock implement the overlay service. Offline bridge fixtures verify context rejection, public/private response mapping, exact lock payloads, and mutation counts. Swift tests cover public/private mock creation, empty initial history, explicit lock/unlock and suppression of a late lock completion after navigation. The existing HTTP contract tests cover errors and no automatic mutation retries. There is no live-account or visual verification.

Remaining: displaying authoritative lock metadata in rows, more thread creation options (slowmode/archive duration), member management and forum post tag editing. Standalone creation from announcement channels is not offered by this path.
