# Message media keyboard access

Image attachments and actionable embed images use native buttons, labeled with the image description or filename where available. Activating one opens the existing image viewer. A missing image source disables its button. File download, spoiler reveal, video play or external open, retry, and viewer toolbar actions also use buttons; unsupported voice playback remains disabled. Hidden spoiler content is constructed only after reveal.

These controls rely on macOS and SwiftUI focus and activation behavior; no global Space or Return shortcut is installed. When the opened image came with others in the same message, or in the same embed, the viewer shows arrows and a position (`2 / 5`), and the left and right arrow keys step through them and go round at the ends; an image still behind its spoiler cover is left out. The viewer keeps its existing Escape action and browser/save routing. GIF autoplay, Reduce Motion behavior, URL routing, media ownership and session checks are unchanged.

The native runtime tool was blocked by `cgWindowNotFound` for the isolated mock. Keyboard focus, activation, visual focus rings and VoiceOver output have not been verified at runtime. Verify those in an isolated mock window when the tool is available, including image grids, hidden and revealed spoilers, video retry and the viewer toolbar.
