# Packaging

`minmacs.rb.in` is the Homebrew cask for the tap, FRIKKern/homebrew-tap. `release.sh` fills it from the zip it built and writes `minmacs.rb` next to the zip. Nothing in this repo writes to the tap.

## 2.0 candidate and rollback

For M6 use the universal archive from the approved build in an isolated
trial area. Verify the archive SHA-256 against the independently approved
value before use. Leave the installed app, login item and CLI links intact.
Do not use `--install`, the cask or the main-branch installer for this trial.
Studio stays read-only under DELETE STOP until explicitly released.

The app carries the daemon, actor, probe and four subprocesses in
`Contents/Helpers`. Their shared registry is in `Contents/Resources/registry`.
Sign the helpers first. The release script checks both slices before
packaging and again after extraction. It emits `peer-candidates.json` from
the extracted app. An administrator must review and publish it separately
following the [actor startup order](../docs/2.0/contracts/actor.md).

For rollback, stop new submissions, revoke the trial enrollment and stop the
trial daemon at a safe job boundary. Verify the trial actor has exited.
Preserve the journal, returns, quarantine and archive for reconciliation.
Keep the actor disabled and resume the last approved read-only build after
checking its hash. Never automate cleanup, journal replay or a 1.2 replacement.

The separate developer install path in `build.sh` verifies a staged copy
before swapping it in. It refuses to replace 1.x and retains the previous
2.x bundle at the printed location. A failed replacement attempts to put
the original bundle back. Do not treat a retained bundle as approved until
its hash and read-only status are verified.

## Approved release installs

Outside the isolated trial, `install.sh` verifies the staged copy before
requesting quit. A fresh install can still use the default legacy release.
An upgrade requires two 2.x bundles. An installed 1.x app is never
replaced, so installing 1.x over 1.x is refused too, as is 2.x over 1.x.
Linked apps and a standalone `minmacs` are refused. An unrelated
standalone `locohost` stays in place.

Each install holds `Applications/.MinMacs.install.lock` while it runs. A
second install reports the lock and its age. A lock older than ten
minutes is reported as stale, with the `rmdir` command that clears it.
Nothing removes it for you. Check that no `install.sh` is running first.

An install that fails before the swap leaves its staged copy in
`Applications/.MinMacs.<six characters>/new.app`. It prints that path and
the copy's age, and the next install reports it again. No install uses the
copy, writes over it or removes it. There is no command to paste, since what
a path names can change before it is run. Check that no install is running
and what the folder holds, then move the copy to the Trash yourself. An app
named `previous.app` beside it is an earlier app: check that one first.

Save the printed paths to `previous.app` and any replaced CLI links.
A failed swap, link update, version check or launch request triggers
rollback. If another file occupies the destination, the installer reports
the saved path for manual recovery. After a successful upgrade, verify
the retained build before any manual rollback. With the app stopped,
move the new bundle aside and return the verified previous bundle to
its original path. Restore any saved links to their original names in
`.local/bin` after moving the replacement links aside.

## Publishing a release

`release.sh` stops before anything leaves this Mac. A person does the rest:

1. Read `RELEASE_NOTES.md` in the release folder that `release.sh` printed.
2. Tag the commit that `release.txt` names, `git tag -a v<version>`, and push the tag.
3. Make the GitHub release for the tag with those notes, and attach `MinMacs-<version>.zip` and `MinMacs-<version>.zip.sha256`.
4. Copy `minmacs.rb` to `Casks/minmacs.rb` in the tap and commit it there.

The tap holds a formula named `minmacs` for 1.x, which builds from source. A cask and a formula with the same name make `brew install frikkern/tap/minmacs` pick the formula. When the cask goes in, the formula comes out of the tap in the same commit, or moves to a name such as `minmacs@1`.

`.github/workflows/release.yml` attaches `MinMacs.app.zip` on a tag push. The cask's URL names `MinMacs-<version>.zip`, the file `release.sh` makes. Upload that file, or change the workflow to make the same name.

## Signing and notarizing, issue #40

`build.sh` chooses its signing identity in this order.

1. A set `MINMACS_SIGN_IDENTITY` takes precedence. It accepts a certificate name or hash, with an empty value or `-` selecting ad hoc signing.
2. With a terminal on standard input, and `MINMACS_UNATTENDED` unset or different from `1`, it looks for a Keychain signing identity and falls back to ad hoc signing.
3. With no terminal on standard input or with `MINMACS_UNATTENDED=1`, it signs ad hoc without looking up Keychain identities.

A Developer ID signature and notarization need an Apple Developer account, decision 13. When `MINMACS_SIGN_HOOK` names an executable, `release.sh` calls it to sign and notarize the app.

```sh
MINMACS_SIGN_HOOK=packaging/sign.sh ./release.sh
```

The hook is called twice:

- `<hook> sign <path to MinMacs.app>` signs the app in place, with the hardened runtime. It exits 0 on success.
- `<hook> notarize <path to the zip> <path to MinMacs.app>` sends the zip to the notary service, waits for it, and staples the ticket to the app. It exits 0 on success.

After each call `release.sh` checks the app with `codesign --verify --deep --strict`. After `notarize` it zips the stapled app again. The Gatekeeper check, `spctl --assess`, is the hook's, since an ad-hoc build always fails it. A hook that exits non-zero stops the release. Without a hook the notes and the cask say the build is ad-hoc signed and not notarized. `packaging/sign.sh.example` shows the commands #40 is expected to use. It is not run by anything.

The hardened runtime blocks Apple events unless the signature carries `com.apple.security.automation.apple-events`, so MinMacs could not ask for Automation or read and close browser tabs. `packaging/MinMacs.entitlements` holds that one entitlement and nothing more. `build.sh` signs with it, `sign.sh.example` signs with it, and `release.sh` stops when the hook's signature holds any other entitlements than that file's. `./test.sh perms` checks that every permission the code asks for has its usage description in Info.plist and, where the hardened runtime needs one, its entitlement, and that the file holds no other.
