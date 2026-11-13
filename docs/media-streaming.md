# Media streaming

Network media transfers accumulate URLSession delegate chunks with a per-request byte limit. A declared length over the limit is rejected before body delivery, and each chunk is checked before append. The initial URL, redirects and final response use the media HTTPS allowlist; 403 and 404 preserve attachment signature refresh behavior. Cancellation finishes the transfer once and invalidates its owned ephemeral session. An injected session supplies its configuration (including synthetic URL protocols), but is never invalidated by the pipeline.

The existing four download slots and image, animation and player budgets remain separate from this per-transfer bound. Accumulation still holds up to the requested limit in memory; it is not a disk-streaming video implementation.
