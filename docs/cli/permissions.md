In `--json` output, `app` says whether the running MinMacs app answered the command. `permissions open --dry-run` never
asks the app, because an older app would ignore `--dry-run` and open the panel, so its `app` is always `false`.
