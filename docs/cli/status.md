WorkForest lists each unreadable root below its summary. The summary counts worktrees from the readable scan. Where a previous scan found checkouts under an unreadable root, the line gives the last known count, including main checkouts. Those checkouts stay out of reviews and actions until the scan can read them again.

`status --json` lists these roots in `unreadableWorktreeRoots`. Each entry gives `path`, `state` set to `"not readable"`, `reason`, and `lastKnownCheckouts`, which is null when no previous count is available.
