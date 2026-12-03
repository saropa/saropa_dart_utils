Saropa Utils failed: saropa_scan failed: Error: SignalException: Failed to listen for SIGTERM, osError: OS Error: The request is not supported, errno = 50



## Resolution

Windows cannot watch SIGTERM, and the refusal arrives as a stream error that escaped the `try` in `runCli`. Signal wiring moved to `tool/scanner/lib/src/signals.dart`. Verified on Windows with a compiled executable driven through the extension's scanner client.
