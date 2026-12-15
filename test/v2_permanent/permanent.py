"""Exercise the real daemon, signed peer and actor against disposable checkouts."""
from concurrent.futures import ProcessPoolExecutor
import fcntl
import hashlib
import json
import os
from pathlib import Path
import resource
import subprocess as sp
import sys
import time
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1]/"v2_act"))
from reversible import Service as BaseService, binary, digest, git, make, wait, write
from fixtures import snapshot


class Service(BaseService):
    def call(self, *args, **kwargs):
        # Test activity samples the driver's direct children. Run the
        # short-lived signed port clients under one stable parent so a
        # client exiting mid-snapshot cannot masquerade as an unknown
        # workload. The actual fixture workloads remain direct children.
        client = SimpleNamespace(state=self.state)
        return peers.submit(BaseService.call, client, *args, **kwargs).result(timeout=10)


def setup(name, t3=False):
    global root, state, repo, tree, other, ident, output, child, owner, release, receipt, q
    root = binary.parent/("p%d%s" % (os.getpid(), name))
    repo, (tree, other) = make(root)
    state = root/"v2"
    q = root/".minmacs-quarantine"
    if t3:
        tree, other = other, tree
    if name == "mid-delete":
        tree, other = sorted((tree, other), key=lambda p: digest(digest(str(p))[:32]+"/node_modules"))
    ident = digest(str(tree))[:32]
    child = digest(ident+"/node_modules")[:32]
    output = tree/"node_modules"
    owner, release, receipt = [state/d/(ident+".json") for d in ("owners", "releases", "receipts")]


def produce(size=512, second=False):
    path = other if second else tree
    target = digest(str(path))[:32]
    folder = path/"node_modules"
    (folder/"sub").mkdir(parents=True)
    chain = ""
    for p in (folder/"a", folder/"sub/b", folder/"sub/c"):
        payload = os.urandom(size)
        p.write_bytes(payload)
        chain = digest(chain+":"+str(p.relative_to(path))+":"+hashlib.sha256(payload).hexdigest())
    write(state/"producers"/(target+".json"), dict(producer="npm", recipe="npm-ci",
          directory="node_modules", pid=2147483646, startTime=1, outputs=chain))


def deleted(s, target):
    args = s.plan(target, "permanent")
    ack = s.call("act", args)
    assert ack == s.call("act", args)
    s.call("act", dict(args, requestId="new"), "conflict")
    row = s.done(ack)
    assert row["outcome"] == "deleted" and row["mode"] == "permanent" and not row["canRestore"], row
    assert row["beforeBytes"] and row["afterBytes"], row
    s.call("undo", dict(rid=row["rid"], requestId="undo"), "conflict")
    assert not list((state/"returns").iterdir()) and not (root/".Trash").exists()
    assert not q.exists() or not list(q.iterdir())
    return row


def reclaim():
    setup("space")
    produce(8*1024*1024)
    with Service(root) as s:
        row = deleted(s, child)
        assert tree.is_dir() and not output.exists()
        assert row["afterBytes"] > row["beforeBytes"], row
        print("  24 MiB real output, free bytes", row["beforeBytes"], row["afterBytes"], flush=True)
    setup("cross")
    produce()
    before = snapshot(tree)
    alt = root/"alt"
    alt.mkdir(mode=0o700)
    with Service(root, "approve", "--quarantine-root", alt, "--fault", "foreign-volume") as s:
        row = s.done(s.call("act", s.plan(child, "permanent")), "failed")
        assert row["reason"] == "quarantine_refused" and not list(alt.iterdir()), row
    assert before == snapshot(tree)
    setup("mixed")
    produce()
    with Service(root) as s:
        parent = deleted(s, ident)
        live = s.inspect("jobs", id=parent["jobId"])
        assert len(live) == 2 and live[0] == parent and live[1]["rid"] != parent["rid"], live
        assert all(r["outcome"] == "deleted" and not r["canRestore"] for r in live)
        assert not tree.exists()
        journal = (state/"journal/0").read_bytes()
        assert journal.count(b"deleted\0") == 2
    with Service(root) as s:
        assert s.inspect("jobs", id=parent["jobId"]) == live


def update(path, **changes):
    write(path, {**json.loads(path.read_text()), **changes})


def refs():
    return git("-C", repo, "show-ref")


def positive(method, t3):
    setup(method+str(t3), t3)
    remote = root/"origin.git"
    git("init", "-q", "--bare", "-b", "main", remote)
    git("-C", repo, "push", "-q", remote, "main")
    if method != "local":
        # Model three different histories. The API attests the original PR
        # head regardless of the commit GitHub put on the base branch.
        (tree/"a").write_text("feature")
        git("-C", tree, "commit", "-qam", "feature")
        head = git("-C", tree, "rev-parse", "HEAD")
        update(release, head=head)
        if method == "merge":
            git("-C", repo, "merge", "--no-ff", "-qm", "merge", tree.name)
        elif method == "squash":
            git("-C", repo, "merge", "--squash", "-q", tree.name)
            git("-C", repo, "commit", "-qm", "squash")
        else:
            git("-C", repo, "commit", "--allow-empty", "-qm", "advance")
            git("-C", repo, "switch", "-qc", "rebased", head)
            git("-C", repo, "rebase", "-q", "main")
            git("-C", repo, "switch", "-q", "main")
            git("-C", repo, "merge", "--ff-only", "-q", "rebased")
            assert git("-C", repo, "rev-parse", "main") != head
        update(owner, targetOid="", confirmedAt=0)
        write(receipt, dict(repoId="1234", baseRefName="main", state="MERGED", headRefOid=head))
    else:
        head = git("-C", tree, "rev-parse", "HEAD")
        update(owner, pr=0)
    git("-C", repo, "push", "-q", remote, "main", tree.name)
    assert head in git("--git-dir", remote, "show-ref", "--heads", tree.name)
    git("-C", repo, "push", "-q", remote, "--delete", tree.name)
    assert git("--git-dir", remote, "show-ref", "--heads").splitlines() == [
        git("-C", repo, "rev-parse", "main")+" refs/heads/main"]
    assert not git("-C", repo, "branch", "-r")
    before = refs()
    with Service(root) as s:
        if method != "local":
            wait(lambda: any(r["reason"] == "github_pending" for r in s.inspect("trees", id=ident)))
            pending = s.call("propose", dict(mode="permanent", findingIds=[ident]))
            assert pending["pending"] and not pending["planHash"], pending
        deleted(s, ident)
    assert not tree.exists() and other.is_dir() and before == refs()
    assert git("-C", repo, "rev-parse", tree.name+"^{commit}") == head
    print("  branch and commit preserved", method, tree.name, flush=True)


def negative(case, reason):
    setup(case)
    flags = ("--fault", case) if case in ("late-env", "lost-watch", "watch-event") else ()
    with Service(root, "approve", *flags) as s:
        args = s.plan(ident, "permanent")
        active = None
        if case in ("wrong_repo", "wrong_base", "unmerged", "missing_token", "head_changed"):
            head = json.loads(release.read_text())["head"]
            update(owner, targetOid="", confirmedAt=0)
            if case != "missing_token":
                write(receipt, dict(repoId="999" if case == "wrong_repo" else "1234",
                    baseRefName="dev" if case == "wrong_base" else "main",
                    state="OPEN" if case == "unmerged" else "MERGED",
                    headRefOid="f"*40 if case == "head_changed" else head))
        elif case == "offline":
            update(owner, targetOid="", confirmedAt=0)
            receipt.parent.mkdir(mode=0o700)
            receipt.write_text("offline")
            receipt.chmod(0o600)
        elif case == "head":
            git("-C", tree, "commit", "-qm", "new", "--allow-empty")
        elif case == "expired":
            update(release, expiresAt=1)
        elif case == "generation":
            update(owner, generation=2)
        elif case == "session":
            update(owner, session="new")
        elif case == "lockfile":
            release.with_suffix(".lock").touch()
        elif case == "live_session":
            start = int(sp.check_output([binary/"start", str(os.getpid())]))
            update(owner, pid=os.getpid(), startTime=start)
        elif case == "dirty":
            (tree/"a").write_text("changed")
        elif case == "stash":
            (tree/"a").write_text("changed")
            git("-C", tree, "stash", "push", "-q")
        elif case == "inode":
            tree.rename(tree.with_name("original"))
            tree.mkdir()
            (tree/"a").write_text("replacement")
        elif case == "config":
            (tree/".env").write_text("private")
        elif case in ("cwd", "opened", "T3", "Claude", "Codex", "build", "runner"):
            # Simulate workload occupancy without invoking any agent or build.
            # The observer checks vnodes, independent of process spelling.
            use_cwd = case in ("cwd", "T3", "build")
            workload = """
import signal, sys
def caught(sig, frame):
    print(sig, flush=True)
for sig in signal.valid_signals() - {signal.SIGKILL, signal.SIGSTOP}:
    signal.signal(sig, caught)
f = open(sys.argv[1])
print(sys.argv[2], flush=True)
sys.stdin.read()
"""
            active = sp.Popen([sys.executable, "-I", "-c", workload,
                repo/"a" if use_cwd else tree/"a", case], cwd=tree if use_cwd else root,
                stdin=sp.PIPE, stdout=sp.PIPE, text=True)
            assert active.stdout.readline().strip() == case
            identity = active.pid, start_time(active.pid)
        try:
            before, old = snapshot(tree.parent), refs()
            row = s.done(s.call("act", args), "failed")
            assert row["reason"] == reason and not row["canRestore"], (case, row)
            after = snapshot(tree.parent)
            if case == "late-env":
                late = tree/"Sources/.env"
                assert late.read_bytes() == b"late"
                del after[late]
                assert before.pop(late.parent)[0] == after.pop(late.parent)[0]
            assert old == refs() and before == after, case
            if active:
                assert active.poll() is None and identity == (active.pid, start_time(active.pid))
        finally:
            if active:
                signals, _ = active.communicate(timeout=3)
                assert active.returncode == 0 and not signals, (case, signals)
        print("  veto", case, reason, flush=True)


def proof():
    for method in ("local", "merge", "squash", "rebase"):
        for t3 in (False, True):
            positive(method, t3)
    for case in ("wrong_repo", "wrong_base", "unmerged", "head_changed", "expired", "lockfile",
                 "live_session", "missing_token", "offline", "generation", "session", "head"):
        negative(case, "reopened" if case in ("generation", "session") else "head_changed" if case == "head" else case)


def watch():
    setup("large")
    for i in range(1500):
        (tree/("sub%d" % i)).mkdir()
    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    resource.setrlimit(resource.RLIMIT_NOFILE, (256, hard))
    try:
        with Service(root, "approve", "--fault", "check-watch") as s:
            deleted(s, ident)
            assert not tree.exists() and (state/"watch-ok").read_text() == "4"
            print("  1500 directories, RLIMIT_NOFILE=256, four watch descriptors", flush=True)
    finally:
        resource.setrlimit(resource.RLIMIT_NOFILE, (soft, hard))
    for case, reason in (("dirty", "dirty"), ("stash", "stash"), ("inode", "unverified"),
                         ("cwd", "active"), ("opened", "active"), ("config", "contains_config"),
                         ("late-env", "late_change"), ("lost-watch", "late_change"), ("watch-event", "late_change")):
        negative(case, reason)
    for case in ("T3", "Claude", "Codex", "build", "runner"):
        negative(case, "active")


def clients():
    setup("clients")
    # An actual restorable rid makes a failed undo meaningful.
    with Service(root) as s:
        rid = s.done(s.call("act", s.plan(digest(str(other))[:32])))["rid"]
        assert not other.exists()
    before = snapshot(tree), snapshot(state/"returns"), refs()
    with Service(root, "cancel") as s:
        for mode in ("reversible", "permanent", "undo"):
            verb = "undo" if mode == "undo" else "act"
            args = dict(rid=rid) if verb == "undo" else s.plan(ident, mode)
            args["requestId"] = "simulate-"+mode
            # M3b exposes neither verb in the shipping CLI.
            cli = sp.run([sys.argv[4], verb, "--json", json.dumps(args)], stdin=sp.DEVNULL,
                         capture_output=True, timeout=5)
            assert cli.returncode == 2 and b"unknown verb" in cli.stderr, cli
            # A caller outside the peer list and a simulated AX press
            # through an enrolled peer without fresh owner authentication.
            write(s.allow, [])
            s.call(verb, args, "denied")
            write(s.allow, [s.peer])
            row = s.done(s.call(verb, args), "failed")
            assert row["reason"] == "denied" and not other.exists()
            assert before == (snapshot(tree), snapshot(state/"returns"), refs())
            assert not q.exists() and not (root/".Trash").exists()


def approval():
    clients()
    for decision in ("cancel", "unavailable", "stop", "marker"):
        setup(decision)
        before = snapshot(tree)
        flags = ("--studio-stop",) if decision == "stop" else ()
        with Service(root, decision if not flags and decision != "marker" else "approve", *flags) as s:
            args = s.plan(ident, "permanent")
            if decision == "marker":
                (state/"DELETE_STOP").touch()
            if decision in ("marker", "stop"):
                s.call("act", args, "denied")
            else:
                s.call("act", dict(args, reclaim="reversible"), "invalid")
                write(s.allow, [dict(s.peer, cdhash="0"*40)])
                s.call("act", args, "denied")
                write(s.allow, [s.peer])
                ack = s.call("act", args)
                assert s.done(ack, "failed")["reason"] == "denied"
                assert s.call("act", args) == ack
                s.call("act", dict(args, requestId="another"), "conflict")
        assert before == snapshot(tree)
    setup("config")
    (tree/".env").write_text("local")
    with Service(root) as s:
        config = digest(ident+"/.env")[:32]
        wait(lambda: any(r["class"] == "R" for r in s.inspect("trees")))
        for item in (ident, config):
            result = s.call("propose", dict(mode="permanent", findingIds=[item, digest(str(other))[:32]]))
            assert result["rejected"] and not result["planId"], result
        assert (tree/".env").read_text() == "local" and other.is_dir()


def crash(step, variant=""):
    setup(step+variant)
    produce()
    if step == "mid-delete":
        produce(second=True)
    untouched = snapshot(other)
    original = snapshot(output)
    st = output.stat()
    with Service(root, "approve", "--fault", step) as s:
        args = s.plan(child, "permanent")
        if step == "mid-delete" and not variant:
            # Ensure the other target sorts later, regardless of the temporary root.
            second = digest(digest(str(other))[:32]+"/node_modules")[:32]
            s.plan(second, "permanent")
            plan = s.call("propose", dict(mode="permanent", findingIds=[child, second]))
            assert [item["id"] for item in plan["targets"]] == [child, second]
            args.update(planId=plan["planId"], planHash=plan["planHash"])
        ack = s.call("act", args)
        wait((state/"fault-hit").exists)
    assert (state/"fault-hit").read_text() == step
    if step not in ("prepared", "q-manifest"):
        folder, = q.iterdir()
        held = folder/"payload"
        if step != "payload_absent":
            assert (held.stat().st_dev, held.stat().st_ino) == (st.st_dev, st.st_ino)
            assert not output.exists() and (folder/"manifest").is_file()
        if variant == "studio":
            (state/"DELETE_STOP").touch()
        elif variant == "partial":
            (held/"a").unlink()
        elif variant == "changed":
            (held/"a").write_bytes(b"new")
        elif variant == "foreign":
            (held/"new").touch()
        elif variant == "swap":
            held.rename(root/"old")
            held.mkdir()
        elif variant == "missing":
            (state/"journal/0").unlink()
        elif variant == "seal":
            (folder/"commit").write_bytes(b"broken")
        elif variant == "corrupt":
            with (state/"journal/0").open("r+b") as f:
                f.write(b"xxxx")
        elif variant == "occupied":
            output.mkdir()
        elif variant == "manifest":
            (folder/"manifest").write_bytes(b"broken")
        if variant:
            preserved = snapshot(q)
    with Service(root) as s:
        assert other.is_dir() and untouched == snapshot(other)
        if variant:
            assert s.inspect("jobs", id="actor")[0]["reason"] == "reconcile_blocked"
            assert preserved == snapshot(q)
        else:
            rows = s.inspect("jobs", id=ack["jobId"])
            assert rows and not list(q.iterdir()), rows
            if step in ("prepared", "q-manifest", "q-renamed", "isolated"):
                assert snapshot(output) == original and output.stat().st_ino == st.st_ino
            else:
                assert not output.exists() and rows[0]["outcome"] == "deleted" and not rows[0]["canRestore"], rows
    print("  restart", step, variant or "verified", flush=True)


def recovery():
    for step in ("prepared", "q-manifest", "q-renamed", "isolated", "committing", "mid-delete", "payload_absent"):
        crash(step)
    for variant in ("studio", "changed", "foreign", "swap", "corrupt", "manifest", "missing", "seal"):
        crash("committing", variant)
    crash("payload_absent", "seal")
    for variant in ("occupied", "partial"):
        crash("isolated", variant)


def blocked(s):
    assert s.inspect("jobs", id="actor")[0]["reason"] == "reconcile_blocked"


def durability():
    for fault in ("committing-sync", "before-seal", "directory-sync"):
        setup(fault)
        produce()
        original = snapshot(output)
        inode = output.stat().st_ino
        with Service(root, "approve", "--fault", fault) as s:
            ack = s.call("act", s.plan(child, "permanent"))
            if fault == "before-seal":
                wait((state/"fault-hit").exists)
            else:
                s.done(ack, "unknown")
        folder, = q.iterdir()
        held = folder/"payload"
        assert held.stat().st_ino == inode and not (folder/"commit").exists()
        assert {held/k.relative_to(output): v for k, v in original.items()} == snapshot(held)
        assert b"committing\0" in (state/"journal/0").read_bytes()
        preserved = snapshot(q)
        for _ in range(2):
            with Service(root) as s:
                blocked(s)
                assert preserved == snapshot(q) and not output.exists()
        print("  unsealed payload preserved twice", fault, flush=True)


def lock(path):
    fd = os.open(path, os.O_RDONLY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BaseException:
        os.close(fd)
        raise
    return fd


def assert_locked(path):
    try:
        os.close(lock(path))
    except BlockingIOError:
        return
    raise AssertionError("unlocked "+str(path))


def locks():
    for nested in (False, True):
        setup("lock"+str(nested))
        produce()
        before = snapshot(tree)
        with Service(root) as s:
            args = s.plan(ident if nested else child, "permanent")
            fd = lock(repo/".git")
            try:
                row = s.done(s.call("act", args), "failed")
                assert row["reason"] == "repository_busy", row
                assert snapshot(tree) == before and not q.exists()
            finally:
                os.close(fd)
    for step in ("isolated", "committing"):
        setup("lock"+step)
        produce()
        with Service(root, "approve", "--fault", step) as s:
            s.call("act", s.plan(child, "permanent"))
            wait((state/"fault-hit").exists)
        before = snapshot(q)
        fd = lock(repo/".git")
        try:
            with Service(root) as s:
                blocked(s)
                assert before == snapshot(q)
        finally:
            os.close(fd)
        with Service(root) as s:
            assert not s.inspect("jobs", id="actor") and not list(q.iterdir())
            assert output.exists() == (step == "isolated")


def interrupted():
    for case in ("completed", "intact", "partial", "registration", "studio", "branch", "manifest", "repo-lock"):
        setup("p1"+case)
        original = snapshot(tree)
        step = "p1-after" if case in ("completed", "branch") else "p1-before"
        with Service(root, "approve", "--fault", step) as s:
            ack = s.call("act", s.plan(ident, "permanent"))
            wait((state/"fault-hit").exists)
        manifest, = (state/"journal").glob("*.p1.manifest")
        assert str(tree).encode() in manifest.read_bytes()
        if case == "manifest":
            manifest.write_bytes(b"broken")
        elif case == "partial":
            (tree/"a").unlink()
        elif case == "registration":
            tree.rename(root/"moved")
        elif case == "branch":
            git("-C", repo, "commit", "--allow-empty", "-qm", "advance")
            git("-C", repo, "update-ref", "refs/heads/"+tree.name, "main")
        elif case == "studio":
            (state/"DELETE_STOP").touch()
        elif case == "repo-lock":
            fd = lock(repo/".git")
        before = snapshot(tree), snapshot(repo/".git"), tree.exists()
        try:
            for _ in range(2):
                with Service(root) as s:
                    if case in ("completed", "intact"):
                        row, = s.inspect("jobs", id=ack["jobId"])
                        assert not row["canRestore"]
                        if case == "completed":
                            assert row["outcome"] == "deleted" and not tree.exists(), row
                        else:
                            assert row["status"] == "failed" and row["reason"] == "interrupted", row
                            assert original == snapshot(tree)
                    else:
                        blocked(s)
                    assert before == (snapshot(tree), snapshot(repo/".git"), tree.exists())
        finally:
            if case == "repo-lock":
                os.close(fd)
        print("  interrupted worktree", case, flush=True)


def start_time(pid):
    return int(sp.check_output([binary/"start", str(pid)]))


def overtime():
    setup("slow")
    with Service(root, "approve", "--fault", "slow-git") as s:
        ack = s.call("act", s.plan(ident, "permanent"))
        wait((state/"git-pid").exists)
        start = time.monotonic()
        pid = int((state/"git-pid").read_text())
        identity = start_time(pid)
        def status(expected):
            row, = s.inspect("jobs", id=ack["jobId"])
            return row if row["outcome"] == expected else None
        try:
            row = wait(lambda: status("unknown"), 2)
            assert row["reason"] == "git_overtime" and time.monotonic()-start < 1.5, row
            assert b"git_overtime\0" in (state/"journal/0").read_bytes()
            for _ in range(2):
                assert_locked(state)
                assert_locked(repo/".git")
                assert start_time(pid) == identity and tree.is_dir() and status("unknown")
                time.sleep(.1)
        finally:
            (state/"git-continue").touch()
        assert not wait(lambda: status("deleted"))["canRestore"]
        assert not tree.exists() and not (state/"git-signal").exists()
        os.close(lock(repo/".git"))
    with Service(root) as s:
        assert status("deleted")
    setup("post")
    with Service(root, "approve", "--fault", "post-reservation") as s:
        row = s.done(s.call("act", s.plan(ident, "permanent")), "unknown")
        assert row["reason"] == "reconcile_blocked" and release.with_suffix(".lock").exists()
        assert not tree.exists()
    with Service(root) as s:
        blocked(s)
    release.with_suffix(".lock").unlink()
    with Service(root) as s:
        recovered, = s.inspect("jobs", id=row["jobId"])
        assert recovered["outcome"] == "deleted" and not recovered["canRestore"]


def siblings():
    for change in ("", "config", "refs", "HEAD"):
        setup("pair"+change)
        ids = sorted((ident, digest(str(other))[:32]))
        first, second = sorted((tree, other), key=lambda path: digest(str(path))[:32])
        original = snapshot(second)
        flags = ("--fault", "between-trees") if change else ()
        with Service(root, "approve", *flags) as s:
            for target in ids:
                s.plan(target, "permanent")
            plan = s.call("propose", dict(mode="permanent", findingIds=ids))
            ack = s.call("act", dict(reclaim="permanent", planId=plan["planId"],
                         planHash=plan["planHash"], requestId="pair"))
            if change:
                wait((state/"first-done").exists)
                assert not first.exists() and second.is_dir()
                if change == "config":
                    git("-C", repo, "config", "user.name", "Changed")
                elif change == "refs":
                    git("-C", repo, "branch", "unexpected")
                else:
                    # Change only common HEAD, preserving the checkout refs.
                    (repo/".git/HEAD").write_text(git("-C", repo, "rev-parse", "main")+"\n")
                (state/"continue").touch()
            def finished():
                rows = s.inspect("jobs", id=ack["jobId"])
                return len(rows) == 2 and all(r["status"] != "pending_approval" for r in rows) and rows
            rows = wait(finished)
            assert not first.exists() and all(not r["canRestore"] for r in rows)
            if change:
                assert snapshot(second) == original and {r["status"] for r in rows} == {"failed", "partial"}, rows
                assert any(r["reason"] == "identity_changed" for r in rows)
            else:
                assert not second.exists() and all(r["outcome"] == "deleted" for r in rows), rows
        print("  same repository", change or "both removed", flush=True)


if __name__ == "__main__":
    with ProcessPoolExecutor(max_workers=1) as peers:
        globals()[sys.argv[3]]()
