# ===== Removal, issue #62 and D2: everything MinMacs removes keeps a way back, and there is no choice =====
# Sourced by test.sh after core. It builds test/removal/removal.m with all of Sources/Core and runs it on fixtures it
# makes inside $MINMACS_HOME/removal<pid>. With MINMACS_HOME set, MMRemovalApply refuses every path outside it, and
# the Trash is $MINMACS_HOME/Trash, so nothing here can reach a real file or the person's Trash.
# The removal paths themselves are checked end to end where their fixtures live: caches and tool rows in
# test/noonoo.sh, worktrees in test/workforest.sh, Wrap Up in test/wrapup.sh and the window in test/window.sh.

rm_dir=$MINMACS_HOME_P/removal$$
mkdir -p "$rm_dir/fx" "$rm_dir/inner" "$rm_dir/outer"
rm_cc="clang -fobjc-arc -mmacosx-version-min=14.0 -ISources -Wall -Wextra -Wno-unused-parameter -Wstrict-prototypes -Werror -DMM_TESTS"
# shellcheck disable=SC2046
$rm_cc $(find Sources/Core -name '*.m' | LC_ALL=C sort) test/removal/removal.m \
  -framework Cocoa -framework IOKit -framework UserNotifications -lsqlite3 -o "$rm_dir/removaltest" >"$rm_dir/build.log" 2>&1
rm_r=$?
check "removal: the test binary builds with no warnings" 0 "$rm_r"
[ "$rm_r" = 0 ] || tail -20 "$rm_dir/build.log"

echo "-- one place deletes, and every path asks the one function"
check "removal: Act deletes only from MMRemovalApply.m" "1 0" \
  "$(grep -cE 'removeItemAt|unlink\(|removefile\(' Sources/Core/Act/MMRemovalApply.m) $(grep -nE 'removeItemAt|unlink(at)?\(|rmdir\(|removefile\(|emptyTrash|rm -rf' Sources/Core/Act/*.m | grep -vcE '^Sources/Core/Act/MMRemovalApply\.m:|^Sources/Core/Act/MMRemovalStaging\.m:[0-9]+:    \(void\)unlinkat\(dir, temp\.fileSystemRepresentation, 0\);$')"
check "removal: deletes ask the wall and staging cleanup only unlinks metadata and the empty directory" "2 1 1 1 1 1" \
  "$(grep -cF 'Unlink(&held, real, &e)' Sources/Core/Act/MMRemovalApply.m) $(grep -c 'WhyNot(path, record, nil, &real)' Sources/Core/Act/MMRemovalApply.m) $(grep -c 'NSString \*real = nil, \*no = StagedWhyNot(x, r, &real);' Sources/Core/Act/MMRemovalApply.m) $(grep -cF 'if (!no && !Unlink(&held, real, &e))' Sources/Core/Act/MMRemovalApply.m) $(grep -cF 'unlinkat(fd, metadata[i], 0)' Sources/Core/Act/MMRemovalApply.m) $(grep -cF 'rmdir(f.fileSystemRepresentation)' Sources/Core/Act/MMRemovalApply.m)"
check "removal: the sweep and the person's delete of a waiting item delete only through that same finish" "1 1 1" \
  "$(grep -c '(void)MMRemovalFinishStaged(@\[part\]);' Sources/Core/Act/MMRemovalRecover.m) $(grep -c 'int64_t got = FinishPart(r, stagedAt, &why);' Sources/Core/Act/MMRemovalApply.m) $(grep -c 'return no ?: MMRemovalDeleteStagedItem(' Sources/Core/Act/MMRemovalWaiting.m)"
check "removal: staging uses one exclusive rename, and nothing in Act copies a person's file to stage it" "1 0" \
  "$(grep -c 'renameatx_np(hold->folder, own.fileSystemRepresentation, dir, name.fileSystemRepresentation, RENAME_EXCL)' Sources/Core/Act/MMRemovalApply.m) $(grep -cE '[^e]copyItemAt|clonefile|[^e]moveItemAt|copyfile' Sources/Core/Act/MMRemovalApply.m)"
check "removal: Act opens only an item that cannot block, a directory, new metadata or the staged adoption lock" "14 2 1 1 1 1 1 1 1 1 1" \
  "$(grep -hE '(^|[^A-Za-z_])f?open(at)?\(' $(ls Sources/Core/Act/*.m | grep -v '/MMUndo.m$') | grep -c .) $(grep -c 'O_EVTONLY | O_SYMLINK | O_NONBLOCK | O_CLOEXEC' Sources/Core/Act/MMRemovalPath.m) $(grep -c 'if (NeverOpened(st.st_mode)) { if (never) \*never = YES; return -1; }' Sources/Core/Act/MMRemovalPath.m) $(grep -c 'open(holder.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC)' Sources/Core/Act/MMRemovalPath.m) $(grep -c 'int held = hold->item;' Sources/Core/Act/MMRemovalApply.m) $(grep -cF 'open(path.stringByDeletingLastPathComponent.fileSystemRepresentation, O_SEARCH | O_NONBLOCK | O_CLOEXEC)' Sources/Core/Act/MMRemovalPath.m) $(grep -cF 'open(path.fileSystemRepresentation, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0600)' Sources/Core/Act/MMRemovalStaging.m) $(grep -cF 'open(dir->fts_accpath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)' Sources/Core/Act/MMWorktreeAct.m) $(grep -cF 'int fd = open(at.fileSystemRepresentation, O_SEARCH | O_NONBLOCK | O_CLOEXEC);' Sources/Core/Act/MMRemovalTrashStranded.m) $(grep -cF 'openat(fd, names[i].fileSystemRepresentation, (i + 1 < names.count ? O_SEARCH : O_RDONLY) | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)' Sources/Core/Act/MMRemovalTrashStranded.m) $(grep -cF 'int next = openat(fd, names[i].fileSystemRepresentation, O_SEARCH | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);' Sources/Core/Act/MMRemovalTrashStranded.m)"
check "removal: Undo's entry-by-entry save opens a file without following a link or waiting, and copies it only while it is a plain file, issue #97" "2 1 1" \
  "$(grep -cE '(^|[^A-Za-z_])f?open(at)?\(' Sources/Core/Act/MMUndo.m) $(grep -c 'open(from.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)' Sources/Core/Act/MMUndo.m) $(grep -c 'if (fstat(in, &now) == 0 && S_ISREG(now.st_mode)) {' Sources/Core/Act/MMUndo.m)"
check "removal: the real path of an item that may have a second name comes from the folder that was asked, never from the item itself, issue #81" "1 1 0" \
  "$(grep -cF 'return never ? EntryPath(path) : nil;' Sources/Core/Act/MMRemovalPath.m) $(grep -cF 'if (names) return EntryPath(path);' Sources/Core/Act/MMRemovalPath.m) $(grep -cE 'getattrlist|ATTR_CMN_FULLPATH' Sources/Core/Act/MMRemovalPath.m)"
check "removal: the staging folder's list names an item before the rename moves it, issue #75" yes \
  "$(rm_note=$(grep -n 'MMRemovalStagingNoteItem(dir, name, real' Sources/Core/Act/MMRemovalApply.m | cut -d: -f1); rm_mv=$(grep -n 'renameatx_np(hold->folder, own.fileSystemRepresentation, dir, name.fileSystemRepresentation, RENAME_EXCL)' Sources/Core/Act/MMRemovalApply.m | cut -d: -f1)
     [ -n "$rm_note" ] && [ -n "$rm_mv" ] && [ "$rm_note" -lt "$rm_mv" ] && echo yes || echo no)"
check "removal: after the rename the list gets the id read at the new place, only for the file held open across it, issue #79" "yes 1" \
  "$(rm_again=$(grep -n '(void)MMRemovalStagingNoteIdentity(dir, name, after);' Sources/Core/Act/MMRemovalApply.m | cut -d: -f1); rm_mv=$(grep -n 'renameatx_np(hold->folder, own.fileSystemRepresentation, dir, name.fileSystemRepresentation, RENAME_EXCL)' Sources/Core/Act/MMRemovalApply.m | cut -d: -f1)
     [ -n "$rm_again" ] && [ -n "$rm_mv" ] && [ "$rm_again" -gt "$rm_mv" ] && echo yes || echo no) $(grep -c 'NSDictionary \*after = HeldAt(held, to);' Sources/Core/Act/MMRemovalApply.m)"
check "removal: the checks' rename and date-added seams are compiled only with MM_TESTS" "6 0" \
  "$(grep -c 'getenv("MINMACS_TEST_' Sources/Core/Act/MMRemovalApply.m) $(awk '/^#ifdef MM_TESTS/{t=1} /^#endif/{t=0} /MINMACS_TEST_/ && !t {n++} END{print n+0}' Sources/Core/Act/MMRemovalApply.m)"
check "removal: staging metadata only renames its own temporary list file" "0 1" \
  "$(grep -E 'rename(at(x_np)?)?\(|copyItemAt|moveItemAt|clonefile|copyfile|fileExistsAtPath' Sources/Core/Act/MMRemovalStaging.m | grep -vcF 'renameatx_np(dir, temp.fileSystemRepresentation, dir, kItems.fileSystemRepresentation,') $(grep -cF 'renameatx_np(dir, temp.fileSystemRepresentation, dir, kItems.fileSystemRepresentation,' Sources/Core/Act/MMRemovalStaging.m)"
# That MinMacs's own list of what it sends to the Trash names an item before the move, and the Trash path after it,
# issue #74, is checked by behaviour: the "trash stop" checks stop MinMacs right after the move and after the list's
# second write and read the list, issue #113. A line count here passed with either call commented out.
check "removal: that list, and what reads it for an item no record names, move, copy and delete nothing, and write no record, issue #113" "0 0" \
  "$(grep -cE 'rename\(|copyItemAt|moveItemAt|removeItemAt|unlink\(|trashItemAtURL|clonefile|copyfile' Sources/Core/Act/MMRemovalTrashList.m) $(grep -cE 'rename\(|copyItemAt|moveItemAt|removeItemAt|unlink\(|trashItemAtURL|clonefile|copyfile|writeTo|note:|finish:' Sources/Core/Act/MMRemovalTrashStranded.m)"
check "removal: the Trash list and the staging folder's own files are read in one read that never follows a link, issue #113" "0 0 1 3 2" \
  "$(grep -cE 'dataWithContentsOfFile|stringWithContentsOfFile' Sources/Core/Act/MMRemovalTrashList.m) $(grep -cE 'dataWithContentsOfFile|stringWithContentsOfFile' Sources/Core/Act/MMRemovalStaging.m) $(grep -c 'MMReadOwnPlain(path, ' Sources/Core/Act/MMRemovalTrashList.m) $(grep -cE 'OwnRead\(folder, kItems\)|OwnText\(folder, kMarker\)|OwnText\(folder, kIgnore\)' Sources/Core/Act/MMRemovalStaging.m) $(grep -cE 'MMReadOwnPlainAt\(dir, k(Items|Marker),' Sources/Core/Act/MMRemovalStaging.m)"
# The crash and live-use fixtures exercise the checkpoints. Check that the hook and its environment keys stay out of the app.
nm -j "$rm_dir/removaltest" >"$rm_dir/fixture-symbols" 2>/dev/null
rm_fixture_nm=$?
nm -arch all -j "$BIN" >"$rm_dir/release-symbols" 2>/dev/null && strings -a -arch all "$BIN" >"$rm_dir/release-strings" 2>/dev/null
rm_release_read=$?
check "removal: what a check uses to stop or hold in the move to the Trash is compiled only with MM_TESTS, issue #113" "0 1 0 0 0" \
  "$rm_fixture_nm $(grep -cxF '_MMRemovalTestStopTrash' "$rm_dir/fixture-symbols") $rm_release_read $(grep -cxF '_MMRemovalTestStopTrash' "$rm_dir/release-symbols") $(grep -cxE 'MINMACS_TEST_(STOP|HOLD)_TRASH' "$rm_dir/release-strings" 2>/dev/null)"
check "removal: a crash is settled at Core's start and before the next Wrap Up, and the start also sweeps what was left staged" "1 1 1" \
  "$(grep -c 'MMRemovalRecoverStaged()' Sources/Core/MMCore.m) $(grep -c '(void)MMRemovalRecoverStaged();' Sources/Core/Act/MMWrapUp.m) $(grep -c 'MMRemovalSweepStaged(&orphans)' Sources/Core/MMCore.m)"
check "removal: staging, finish, recovery, the sweep and the waiting list read a record only through the checked reader" "0 0 0 0 0" \
  "$(grep -c 'payload\[@' Sources/Core/Act/MMRemovalApply.m) $(grep -c 'payload\[@' Sources/Core/Act/MMRemovalRecover.m) $(grep -c 'payload\[@' Sources/Core/Act/MMRemovalWaiting.m) $(grep -c 'payload\[@' Sources/Core/Act/MMRemovalStaging.m) $(grep -c 'payload\[@' Sources/Core/Act/MMRemovalTrashStranded.m)"
check "removal: LocoHost's restore and restart read a stop's restart through the checked reader" 0 "$(grep -c 'payload\[@' Sources/Experts/LocoHost/MMLHCLI.m)"
check "removal: the device number is recorded and never compared" 0 "$(grep -c 'st_dev [!=]=' Sources/Core/Act/MMUndo.m)"
check "removal: a Wrap Up's record names the process that owns it" 1 "$(grep -c '@\"owner\": MMRemovalOwner()' Sources/Core/Act/MMWrapUp.m)"
check "removal: put-back and staging ask whether a thing is there with lstat, never a check that follows links" "0 0" \
  "$(grep -c 'fileExistsAtPath' Sources/Core/Act/MMRemovalApply.m) $(sed -n '/^- (NSString \*)moveBack:/,/^}/p' Sources/Core/Act/MMUndo.m | grep -c 'fileExistsAtPath')"
check "removal: MinMacs's own scans never walk into a staging folder beside a worktree" "1 1" \
  "$(grep -c 'hasPrefix:@\".minmacs-staged-\"' Sources/Core/Know/MMClutter.m) $(grep -c 'strncmp(e->fts_name, \".minmacs-staged-\", 16)' Sources/Core/Know/MMTreeDisk.m)"
check "removal: no expert, shell or UI file deletes a person's file itself" 0 \
  "$(grep -nE 'removeItemAt|unlink\(|rmdir\(|removefile\(|trashItemAtURL' Sources/Experts/*/*.m Sources/Shell/MMFixRunner.m Sources/Shell/MMWindow*.m Sources/UI/Window/*.m | grep -c .)"
# The Trash is reached through MMRemovalApply alone. The migration's one move of the old apps asks for the Trash
# in its own confirm and stays there in every choice.
check "removal: only MMRemovalApply and the migration send a thing to the Trash" 0 \
  "$(grep -nE 'MMUndo\.shared trash:|\[u trash:' Sources --include='*.m' -r | grep -vcE '^Sources/Core/Act/MMRemovalApply\.m:|^Sources/Core/Store/MMMigrate\.m:')"
check "removal: the cache, config-file and worktree paths each ask MMRemovalDecide" "yes yes yes yes" \
  "$(for p in 'MMRemovalDecide(MMRemovalClutter' 'MMRemovalDecide(MMRemovalToolCopy'; do grep -q "$p" Sources/Core/Act/MMClutterAct.m && printf 'yes ' || printf 'no '; done
     for p in 'MMRemovalDecide(MMRemovalWorktree' 'MMRemovalDecide(MMRemovalConfigFiles'; do grep -q "$p" Sources/Experts/WorkForest/MMWorkForest.m && printf 'yes ' || printf 'no '; done | sed 's/ $//')"
# D2: nothing is deleted at once. MMRemovalDecide says no delete in one place, and only the checks' own seam, compiled
# with MM_TESTS alone, makes a decision that deletes, to leave what an older MinMacs staged.
check "removal: MMRemovalDecide never answers delete now, and only an MM_TESTS seam does" "1 1 0" \
  "$(grep -c 'd.choice = MMRemovalTrash; d.thing = thing; d.deleteNow = NO;' Sources/Core/Act/MMRemoval.m) $(grep -c 'deleteNow = YES' Sources/Core/Act/MMRemoval.m) $(awk '/^#ifdef MM_TESTS/{t=1} /^#endif/{t=0} /deleteNow = YES/ && !t {n++} END{print n+0}' Sources/Core/Act/MMRemoval.m)"
check "removal: no setter of the old choice is left in the code" 0 \
  "$(grep -rnE 'MMSetRemovalChoice|MMRemovalSmart|MMRemovalDelete[^a-zA-Z]|MMRemovalNotChosenNote|MMRemovalChosen' Sources --include='*.m' --include='*.h' | grep -c .)"
check "removal: only MMRemoval.m reads the pref, and the log only names its row" 0 \
  "$(grep -rnE 'core\.removal|MMRemovalKey' Sources --include='*.m' | grep -v '^Sources/Core/Act/MMRemoval\.m:' | grep -vc '^Sources/Shell/MMWindowLog\.m:[0-9]*:    if (\[key isEqualToString:MMRemovalKey\]) return ')"
check "removal: each path lists what the fresh finding named, with which item lay there, before anything goes, and says deleted only after" "3 1 4" \
  "$(cat Sources/Core/Act/MMClutterAct.m Sources/Experts/WorkForest/MMWorkForest.m | grep -cE 'MMRemovalAsk(As)?\(record, ') $(grep -cF 'MMRemovalAskAs(record, i.members, self.judged);' Sources/Core/Act/MMClutterAct.m) $(cat Sources/Core/Act/MMClutterAct.m Sources/Experts/WorkForest/MMWorkForest.m | grep -c 'MMRemovalDone(record, nil);')"
check "removal: a Wrap Up deletes what its parts staged only after the last part, and puts it back when one fails" "1 1" \
  "$(grep -c 'freed += MMRemovalFinishStaged(ran);' Sources/Core/Act/MMWrapUp.m) $(grep -c 'MMRemovalPutBack(ran);' Sources/Core/Act/MMWrapUp.m)"
check "removal: git worktree remove never gets --force" 0 "$(grep -rnE '"--force"|@"-f"' Sources/Core/Act Sources/Experts/WorkForest | grep -c .)"
check "removal: no string in the code says for good" 0 "$(grep -rnE '@"[^"]*for good' Sources --include='*.m' --include='*.h' | grep -c .)"

if [ "$rm_r" = 0 ]; then
  echo "-- the pref, the decision, the delete and the records"
  "$rm_dir/removaltest" "$rm_dir/fx" "$ROOT/registry/clutter" >"$rm_dir/out.txt" 2>"$rm_dir/err.txt"
  rm_x=$?
  check "removal: the checks ran to the end" "0 END" "$rm_x $(tail -1 "$rm_dir/out.txt")"
  [ "$rm_x" = 0 ] || tail -10 "$rm_dir/err.txt"
  rm_tab=$(printf '\t')
  while IFS="$rm_tab" read -r rm_tag rm_name rm_want rm_got; do
    [ "$rm_tag" = CHECK ] && check "$rm_name" "$rm_want" "$rm_got"
    [ "$rm_tag" = NOTE ] && echo "  note  $rm_name"
  done <"$rm_dir/out.txt"

  echo "-- a check deletes only inside its own MINMACS_HOME"
  # The binary runs with MINMACS_HOME set to inner, and is asked to delete a fixture beside it and inner itself.
  printf 'outside\n' >"$rm_dir/outer/file.txt"
  rm_out=$(MINMACS_HOME="$rm_dir/inner" "$rm_dir/removaltest" --wall "$rm_dir/outer/file.txt" 2>/dev/null); rm_x=$?
  check "removal: a path outside MINMACS_HOME is refused" \
    "1 refused: MinMacs never deletes it: it is outside MINMACS_HOME, and a check deletes only its own fixtures" "$rm_x $rm_out"
  check "removal: and it is still there" outside "$(cat "$rm_dir/outer/file.txt" 2>/dev/null)"
  check "removal: MINMACS_HOME itself is refused" yes \
    "$(MINMACS_HOME="$rm_dir/inner" "$rm_dir/removaltest" --wall "$rm_dir/inner" 2>/dev/null | grep -q '^refused: MinMacs never deletes it' && [ -d "$rm_dir/inner" ] && echo yes || echo no)"
  check "removal: a link out of MINMACS_HOME is removed as a link, and its target stays" "0 gone outside" \
    "$(ln -s "$rm_dir/outer" "$rm_dir/inner/out-link"; MINMACS_HOME="$rm_dir/inner" "$rm_dir/removaltest" --wall "$rm_dir/inner/out-link" >/dev/null 2>&1; echo $?) $([ -L "$rm_dir/inner/out-link" ] && echo kept || echo gone) $(cat "$rm_dir/outer/file.txt" 2>/dev/null)"
  check "removal: a path that reaches out through a link is refused" "1 outside" \
    "$(ln -s "$rm_dir/outer" "$rm_dir/inner/via"; MINMACS_HOME="$rm_dir/inner" "$rm_dir/removaltest" --wall "$rm_dir/inner/via/file.txt" >/dev/null 2>&1; echo $?) $(cat "$rm_dir/outer/file.txt" 2>/dev/null)"

  echo "-- other spellings of a protected folder, with a fixture home"
  # CFFIXED_USER_HOME makes a folder inside the test home the home folder. On a disk that folds case, HOME names it too.
  mkdir -p "$rm_dir/inner/sub/home/Documents"; printf 'mine\n' >"$rm_dir/inner/sub/home/Documents/notes.txt"
  rm_wall() { CFFIXED_USER_HOME="$rm_dir/inner/sub/home" MINMACS_HOME="$rm_dir/inner" "$rm_dir/removaltest" --wall "$1" 2>/dev/null; }
  check "removal: the fixture home is refused by name" "refused: MinMacs never deletes it: it holds the home folder" "$(rm_wall "$rm_dir/inner/sub/home")"
  rm_wall "$rm_dir/inner/sub/HOME" >/dev/null; rm_x=$?
  check "removal: another spelling of it is refused too, and the notes stay" "1 mine" "$rm_x $(cat "$rm_dir/inner/sub/home/Documents/notes.txt" 2>/dev/null)"
  rm_wall "$rm_dir/inner/SUB" >/dev/null; rm_x=$?
  check "removal: so is another spelling of the folder that holds it" "1 mine" "$rm_x $(cat "$rm_dir/inner/sub/home/Documents/notes.txt" 2>/dev/null)"
  check "removal: a folder at the top of the fixture home is refused" "refused: MinMacs never deletes it: it is a folder at the top of the home folder mine" \
    "$(rm_wall "$rm_dir/inner/sub/home/Documents") $(cat "$rm_dir/inner/sub/home/Documents/notes.txt" 2>/dev/null)"
  mkdir -p "$rm_dir/inner/sub/home/Library/Caches/thing"
  check "removal: two levels down in the fixture home goes when named" "0 gone" \
    "$(rm_wall "$rm_dir/inner/sub/home/Library/Caches" >/dev/null; echo $?) $([ -e "$rm_dir/inner/sub/home/Library/Caches" ] && echo kept || echo gone)"
  check "removal: a path that is not a full path is refused, and nothing in the folder it ran in goes" "1 yes" \
    "$(cd "$rm_dir/inner/sub/home" && rm_wall Documents >/dev/null; echo $?) $([ -f "$rm_dir/inner/sub/home/Documents/notes.txt" ] && echo yes || echo no)"

  echo "-- the CLI"
  rm_home="$rm_dir/cli"; mkdir -p "$rm_home"
  . "$ROOT/test/lib/legacy-cli.sh"
  rm_cli() { MINMACS_HOME="$rm_home" "$fixture_cli" "$@" 2>&1; }
  rm_explain="Everything MinMacs removes keeps a way back: a worktree through git, the rest in the Trash or a recovery folder. MinMacs never deletes anything at once: what it put in the Trash is emptied from the Trash once its undo window passed, a day, or less while the disk fills fast."
  check "removal: the verb only reads, and says everything keeps a way back" "$rm_explain" "$(rm_cli removal)"
  check "removal: --json says trash and the same sentence" "trash True" "$(rm_cli removal --json | json "j['removal'] + ' ' + str(j['explain'] == '$rm_explain')")"
  rm_x=""
  for rm_w in smart trash delete Delete shred; do rm_cli removal "$rm_w" >/dev/null; rm_x="$rm_x $?"; done
  check "removal: no word sets a choice any more: smart, trash, delete and any other are usage errors" " 2 2 2 2 2" "$rm_x"
  rm_cli removal delete --dry-run >/dev/null; rm_x=$?
  check "removal: a dry run of a setter is a usage error too" 2 "$rm_x"
  # An old value of the pref, as an older MinMacs wrote it, changes nothing that is said.
  old_removal "$rm_home" delete
  check "removal: an old delete in the pref changes nothing the verb says" "$rm_explain trash" "$(rm_cli removal) $(rm_cli removal --json | json "j['removal']")"
  old_removal "$rm_home" smart
  check "removal: nor does an old smart" "$rm_explain" "$(rm_cli removal)"
  check "removal: help lists the verb" 1 "$("$BIN" help --json 2>/dev/null | json "sum(v['verb'] == 'removal' for v in j['verbs'])")"
  rm_cli removal delete abc:0.x >/dev/null; rm_x=$?
  check "removal: a second word is a usage error, so an id never does anything" 2 "$rm_x"
  rm_cli removal --delete abc:0.x >/dev/null; rm_x=$?
  check "removal: --delete without --waiting is a usage error" 2 "$rm_x"
  check "removal: help names the forms that change things" "--delete --put-back --close" "$("$BIN" help --json 2>/dev/null | json "' '.join([v for v in j['verbs'] if v['verb'] == 'removal'][0]['mutatingForms'])")"

  echo "-- what still waits in the staging folder, issue #67"
  check "removal: with nothing waiting, it says so" "Nothing waits in MinMacs's staging folder. 0" "$(rm_cli removal --waiting) $(rm_cli removal --waiting --json | json "len(j['waiting'])")"
  rm_ids=$(MINMACS_HOME="$rm_home" "$rm_dir/removaltest" --leave-waiting "$rm_home/fx" 2>/dev/null)
  rm_i1=$(echo "$rm_ids" | sed -n 1p); rm_i2=$(echo "$rm_ids" | sed -n 2p); rm_old=$(echo "$rm_ids" | sed -n 3p); rm_i3=$(echo "$rm_ids" | sed -n 4p)
  rm_unread=$(echo "$rm_ids" | sed -n 5p); rm_reads=$(echo "$rm_ids" | sed -n 6p)
  rm_j=$(rm_cli removal --waiting --json)
  check "removal: --waiting --json lists a delete that failed, an old path that is taken and a damaged record, each with its id and old path" "damaged delete-failed old-path-taken|$(printf '%s\n%s\n%s\n' "$rm_i1" "$rm_i2" "$rm_i3" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')|yes" \
    "$(echo "$rm_j" | json "' '.join(sorted(w['why'] for w in j['waiting'])) + '|' + ' '.join(sorted(w['id'] for w in j['waiting'])) + '|' + ('yes' if '$rm_old' in [w['oldPath'] for w in j['waiting']] else 'no')")"
  check "removal: the text list counts them and says what can be done with each" "3 items wait in MinMacs's staging folder for you to decide:|2|1" \
    "$(rm_cli removal --waiting | head -1)|$(rm_cli removal --waiting | grep -c 'Delete it with --delete, or put it back with --put-back.')|$(rm_cli removal --waiting | grep -c 'Put it back with --put-back.$')"
  rm_at=$(echo "$rm_j" | json "[w['stagedAt'] for w in j['waiting'] if w['id'] == '$rm_i1'][0]")
  rm_cli removal --waiting --delete "$rm_i1" >/dev/null; rm_x=$?
  check "removal: a delete needs the running app, and nothing goes" "3 yes" "$rm_x $([ -d "$rm_at" ] && echo yes || echo no)"
  check "removal: a dry run says what it would delete, and nothing goes" "Would delete node_modules yes" \
    "$(rm_cli removal --waiting --delete "$rm_i1" --dry-run | cut -d, -f1) $([ -d "$rm_at" ] && echo yes || echo no)"
  check "removal: a dry run of a put-back names where it would go" "Would put .env back at $rm_home/aside.env. Dry run. Nothing was changed." \
    "$(rm_cli removal --waiting --put-back "$rm_i2" --to "$rm_home/aside.env" --dry-run)"
  rm_out=$(rm_cli removal --waiting --delete "$rm_i3" --dry-run 2>&1); rm_x=$?
  check "removal: a dry run refuses as the real run would, for a damaged record" "1 yes" "$rm_x $(echo "$rm_out" | grep -q 'its record is damaged, so MinMacs does not delete it' && echo yes || echo no)"
  rm_out=$(rm_cli removal --waiting --put-back "$rm_i2" --dry-run 2>&1); rm_x=$?
  check "removal: a dry run refuses a put-back onto a taken old path" "1 yes" "$rm_x $(echo "$rm_out" | grep -q 'something already exists at' && echo yes || echo no)"
  rm_cli removal --waiting --delete --dry-run >/dev/null; rm_x=$?
  check "removal: --dry-run is never taken for an id" 2 "$rm_x"
  rm_cli removal --waiting --delete nope:0.x >/dev/null; rm_x=$?
  check "removal: an id that names nothing fails" 1 "$rm_x"
  rm_cli removal --waiting --to "$rm_home/x" >/dev/null; rm_x=$?
  check "removal: --to without --put-back is a usage error" 2 "$rm_x"
  rm_cli removal --waiting --put-back "$rm_i2" --to --dry-run >/dev/null 2>&1; rm_x=$?
  rm_cli removal --waiting --put-back "$rm_i2" --dry-run --to >/dev/null 2>&1; rm_y=$?
  rm_cli removal --waiting --put-back "$rm_i2" --to= --dry-run >/dev/null 2>&1; rm_z=$?
  check "removal: --to with no path, followed by a flag, last or empty, is a usage error, not a put-back at the old path" "2 2 2" "$rm_x $rm_y $rm_z"

  echo "-- a Wrap Up whose state cannot be read, closed by the person, issue #70"
  check "removal: --waiting --json names a Wrap Up whose state cannot be read, with what of it waits and no problem" "$rm_unread 0 None" \
    "$(echo "$rm_j" | json "' '.join('%s %s %s' % (u['rid'], u['waiting'], u['problem']) for u in j['unread'])")"
  check "removal: the text list names it and says how to close it" "The Wrap Up $rm_unread: cli, state unread. It has a state MinMacs cannot read, so it stays open. Nothing of it waits. Close it with --close $rm_unread." \
    "$(rm_cli removal --waiting | grep '^The Wrap Up ')"
  check "removal: a dry run of --close says it would close it, and that no file moves" "0 Would close the Wrap Up $rm_unread. That moves no file and deletes none. Dry run. Nothing was changed." \
    "$(rm_out=$(rm_cli removal --waiting --close "$rm_unread" --dry-run); echo "$? $rm_out")"
  rm_cli removal --waiting --close "$rm_unread" >/dev/null; rm_x=$?
  check "removal: a close needs the running app, and the Wrap Up is still named" "3 1" "$rm_x $(rm_cli removal --waiting --json | json "len(j['unread'])")"
  check "removal: a dry run refuses to close a Wrap Up whose state reads" "1 The Wrap Up $rm_reads would not be closed: it has ended already. Dry run. Nothing was changed." \
    "$(rm_out=$(rm_cli removal --waiting --close "$rm_reads" --dry-run); echo "$? $rm_out")"
  check "removal: a dry run of --close of an unknown id fails and says where the ids are" "1 The Wrap Up nope would not be closed: no record has that id. See minmacs removal --waiting. Dry run. Nothing was changed." \
    "$(rm_out=$(rm_cli removal --waiting --close nope --dry-run 2>&1); echo "$? $rm_out")"
  rm_cli removal --waiting --close "$rm_unread" --delete "$rm_i1" --dry-run >/dev/null; rm_x=$?
  rm_cli removal --close "$rm_unread" --dry-run >/dev/null; rm_y=$?
  rm_cli removal --waiting --close --dry-run >/dev/null; rm_z=$?
  check "removal: --close with --delete, without --waiting, or with a flag for an id is a usage error" "2 2 2" "$rm_x $rm_y $rm_z"

  echo "-- what MinMacs sent to the Trash and no record names, issue #113"
  rm_home="$rm_dir/cli-trash"; mkdir -p "$rm_home"
  rm_part=$(MINMACS_HOME="$rm_home" "$rm_dir/removaltest" --leave-in-trash "$rm_home/fx" 2>/dev/null)
  check "removal: --waiting lists an item in the Trash that no record names under its own line, each item on two lines, a newline in its name shown as \\n" \
    "4|Nothing waits in MinMacs's staging folder.|1 item MinMacs sent to the Trash lies where no record MinMacs can undo names it:|$rm_part:trash:nl\\nname.env  nl\\nname.env" \
    "$(rm_cli removal --waiting | wc -l | tr -d ' ')|$(rm_cli removal --waiting | sed -n 1p)|$(rm_cli removal --waiting | sed -n 2p)|$(rm_cli removal --waiting | sed -n 3p | cut -d, -f1)"
  check "removal: --waiting --json gives it as in the Trash, with its true name, and offers no act on it" "in-trash|True|False False|yes" \
    "$(rm_cli removal --waiting --json | json "j['waiting'][0]['why'] + '|' + str(j['waiting'][0]['name'] == 'nl\\nname.env') + '|' + str(j['waiting'][0]['canDelete']) + ' ' + str(j['waiting'][0]['canPutBack']) + '|' + ('yes' if '/Trash/' in j['waiting'][0]['stagedAt'] else 'no')")"
fi

echo "-- a build without MM_TESTS reads no Core test switch, whatever the environment says, issue #132"
# test/removal/envprobe.m prints the clutter rows, the disk reading, whether an item's volume UUID is read, how old a
# Wrap Up with no owner must be to be put back, where an item would be staged, and whether the time since the last
# key press is the one the environment names. It is built as the app is, and
# again with MM_TESTS, which must answer otherwise for each switch, so the probe sees what it is meant to.
# Without MINMACS_HOME the probe calls nothing that makes MinMacs's support folder or reads prefs, so it never writes
# the person's ~/Library; HOME points into the fixture as well. Each answer ends with the probe's exit status.
rm_eh="$rm_dir/envprobe-home"; rm_ei="$rm_eh/item"; mkdir -p "$rm_eh/home"; : >"$rm_ei"
rm_ep_cc="clang -fobjc-arc -O1 -mmacosx-version-min=14.0 -ISources -Wall -Wextra -Wno-unused-parameter -Wstrict-prototypes"
# shellcheck disable=SC2046
$rm_ep_cc $(find Sources/Core -name '*.m' ! -name MMRemovalApply.m ! -name MMRemovalRecover.m | LC_ALL=C sort) test/removal/envprobe.m \
  -framework Cocoa -framework IOKit -framework UserNotifications -lsqlite3 -o "$rm_dir/envprobe" >"$rm_dir/envprobe-clang.log" 2>&1
check "removal: test/removal/envprobe.m builds without MM_TESTS and with no warnings" "0 0" "$? $(grep -c 'warning:' "$rm_dir/envprobe-clang.log")"
# shellcheck disable=SC2046
$rm_ep_cc -DMM_TESTS $(find Sources/Core -name '*.m' ! -name MMRemovalApply.m ! -name MMRemovalRecover.m | LC_ALL=C sort) test/removal/envprobe.m \
  -framework Cocoa -framework IOKit -framework UserNotifications -lsqlite3 -o "$rm_dir/envprobe-tests" >"$rm_dir/envprobe-tests-clang.log" 2>&1
check "removal: the same probe builds with MM_TESTS and no warnings" "0 0" "$? $(grep -c 'warning:' "$rm_dir/envprobe-tests-clang.log")"
rm_esw="MINMACS_CLUTTER_ROWS MINMACS_TEST_VOLUME_USED MINMACS_TEST_NO_VOLUME_UUID MINMACS_STAGE_RECOVER_AFTER MINMACS_STAGE_BESIDE MINMACS_AWAY_SECONDS"
rm_eval() { case $1 in MINMACS_CLUTTER_ROWS) echo /envprobe/rows ;; MINMACS_TEST_VOLUME_USED|MINMACS_AWAY_SECONDS) echo 4242 ;;
  MINMACS_STAGE_RECOVER_AFTER) echo 0 ;; *) echo 1 ;; esac; }
# rm_ep BINARY home|nohome [KEY=VALUE...]: the probe's answer with no switch set but those given, then "exit N".
rm_ep() {
  rm_eb=$1; rm_ew=$2; shift 2
  # shellcheck disable=SC2086
  if [ "$rm_ew" = home ]; then env $(printf ' -u %s' $rm_esw) MINMACS_HOME="$rm_eh" "$@" "$rm_eb" "$rm_ei" 2>>"$rm_dir/envprobe.err"
  else env $(printf ' -u %s' $rm_esw) -u MINMACS_HOME HOME="$rm_eh/home" "$@" "$rm_eb" "$rm_ei" 2>>"$rm_dir/envprobe.err"; fi
  echo "exit $?"
}
rm_eph=$(rm_ep "$rm_dir/envprobe" home); rm_epn=$(rm_ep "$rm_dir/envprobe" nohome)
check "removal: envprobe in a test home: no rows named, no disk reading, the volume read, 15 minutes, a staging folder, a real idle time, exit 0" \
  "rows -|used 0|vol yes|recover 900|yes|away real|exit 0" \
  "$(printf '%s\n' "$rm_eph" | sed -n 1,4p | paste -sd'|' -)|$(printf '%s\n' "$rm_eph" | sed -n 5p | grep -q '^staging /' && echo yes || printf '%s\n' "$rm_eph" | sed -n 5p)|$(printf '%s\n' "$rm_eph" | sed -n '6,$p' | paste -sd'|' -)"
check "removal: envprobe without a test home: no rows named, a disk reading, the volume read, 15 minutes, nothing staged, a real idle time, exit 0" \
  "rows -|used disk|vol yes|recover 900|staging -|away real|exit 0" "$(printf '%s\n' "$rm_epn" | paste -sd'|' -)"
for rm_es in $rm_esw; do
  check "removal: with no MM_TESTS and no MINMACS_HOME, $rm_es changes nothing" "$rm_epn" \
    "$(rm_ep "$rm_dir/envprobe" nohome "$rm_es=$(rm_eval "$rm_es")")"
  # MINMACS_CLUTTER_ROWS is the test home's own row folders in every build, MMClutter.m, so only the others are asked.
  [ "$rm_es" = MINMACS_CLUTTER_ROWS ] && continue
  check "removal: with no MM_TESTS, $rm_es in a test home changes nothing" "$rm_eph" \
    "$(rm_ep "$rm_dir/envprobe" home "$rm_es=$(rm_eval "$rm_es")")"
done
check "removal: with no MM_TESTS and no MINMACS_HOME, all six together change nothing" "$rm_epn" \
  "$(rm_ep "$rm_dir/envprobe" nohome $(for rm_es in $rm_esw; do printf ' %s=%s' "$rm_es" "$(rm_eval "$rm_es")"; done))"
# The probe sees each switch: a build with MM_TESTS in a test home answers otherwise, on that switch's own line.
check "removal: with MM_TESTS and no switch, the probe answers as the shipped build" "$rm_eph" "$(rm_ep "$rm_dir/envprobe-tests" home)"
check "removal: a test home takes MINMACS_CLUTTER_ROWS as its row folders in either build" "rows /envprobe/rows|rows /envprobe/rows" \
  "$(rm_ep "$rm_dir/envprobe" home MINMACS_CLUTTER_ROWS=/envprobe/rows | sed -n 1p)|$(rm_ep "$rm_dir/envprobe-tests" home MINMACS_CLUTTER_ROWS=/envprobe/rows | sed -n 1p)"
check "removal: with MM_TESTS the probe sees MINMACS_TEST_VOLUME_USED" "used 4242" \
  "$(rm_ep "$rm_dir/envprobe-tests" home MINMACS_TEST_VOLUME_USED=4242 | sed -n 2p)"
check "removal: with MM_TESTS the probe sees MINMACS_TEST_NO_VOLUME_UUID" "vol no" \
  "$(rm_ep "$rm_dir/envprobe-tests" home MINMACS_TEST_NO_VOLUME_UUID=1 | sed -n 3p)"
check "removal: with MM_TESTS the probe sees MINMACS_STAGE_RECOVER_AFTER" "recover 0" \
  "$(rm_ep "$rm_dir/envprobe-tests" home MINMACS_STAGE_RECOVER_AFTER=0 | sed -n 4p)"
check "removal: with MM_TESTS the probe sees MINMACS_STAGE_BESIDE" "staging none: no folder of MinMacs's own is on its volume" \
  "$(rm_ep "$rm_dir/envprobe-tests" home MINMACS_STAGE_BESIDE=1 | sed -n 5p)"
check "removal: with MM_TESTS the probe sees MINMACS_AWAY_SECONDS" "away fake" \
  "$(rm_ep "$rm_dir/envprobe-tests" home MINMACS_AWAY_SECONDS=4242 | sed -n 6p)"
