# Mark Channel as Read

The sidebar options menu offers an explicit action for the selected channel or direct message. It is available when the service supports read states and both the acknowledged and latest message IDs are known, with the latest ahead of the acknowledgement.

The same menu can mark unread conversations across the current server or DM list. In a server, Shift–Escape invokes this action from the Go menu. PaneCord sends the last known message ID for each affected channel to Discord’s bulk acknowledgement endpoint. It refreshes those channels after the request, including when a later batch fails. Changing servers resets the displayed request status, and signing out discards outstanding results.

The request captures the selected channel and latest message at the time of the click. Success means the request was accepted, not that newer messages have been read. The app re-reads the projection and relies on subsequent gateway updates for authoritative state; it does not clear the real unread marker optimistically. Failures offer retry. Navigation and session reset clear the action state and prevent old responses from changing the current selection's status.

Root integration routes the post-acceptance refresh through the shared, versioned read-state store. A held older response cannot overwrite a newer projection received during the action. A regression reproduced that stale overwrite before the integration fix.
