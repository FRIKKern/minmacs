The three Elevated Settings scopes start off. Change them in the MinMacs Settings pane. Run
`minmacs permissions open full-disk` to open the Full Disk Access pane in macOS and verify the grant.
Temp cleanup operates on request and moves eligible folders to the Trash with Undo.
"Empty my own Trash items too" lets MinMacs delete the items you put in the Trash once they have been there for the undo
window, 24 hours or less while the disk fills fast. What MinMacs put there itself is emptied after that window either way.

The `elevated` object from `settings --json` and `permissions --json` has these fields.

| Field | Meaning |
|---|---|
| `fullDiskAccess` | The running app's macOS permission state. A cold CLI reports `unknown`. |
| `measureTrash.optedIn` | Whether you enabled measurement of the home Trash. |
| `measureTrash.active` | Whether the opt-in and verified Full Disk Access are both present. |
| `tempCleanup.optedIn` | Whether you enabled the startup-volume temp cleanup scope. |
| `tempCleanup.onRequest` | The scope is available only on request when enabled. |
| `purgeOwnTrash.optedIn` | Whether you enabled emptying your own Trash items after the undo window. |
