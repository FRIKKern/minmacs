Both Elevated Settings scopes start off. Change them in the MinMacs Settings pane. Run
`minmacs permissions open full-disk` to open the Full Disk Access pane in macOS and verify the grant.
Temp cleanup operates on request and moves eligible folders to the Trash with Undo.

The `elevated` object from `settings --json` and `permissions --json` has these fields.

| Field | Meaning |
|---|---|
| `fullDiskAccess` | The running app's macOS permission state. A cold CLI reports `unknown`. |
| `measureTrash.optedIn` | Whether you enabled measurement of the home Trash. |
| `measureTrash.active` | Whether the opt-in and verified Full Disk Access are both present. |
| `tempCleanup.optedIn` | Whether you enabled the startup-volume temp cleanup scope. |
| `tempCleanup.onRequest` | The scope is available only on request when enabled. |
