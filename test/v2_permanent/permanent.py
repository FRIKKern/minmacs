"""Real daemon, signed peer and actor on disposable checkouts. Owner dialogs are simulated."""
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
    def verified(self, *ids):
        wait(lambda: set(ids) <= {r["id"] for r in self.inspect("trees")
                                  if r["class"] == "P" and r["reason"] == "verified"})

    def permanent(self, first):
        self.verified(first, second)
        plan = self.call("propose", dict(mode="permanent", findingIds=[first, second]))
        assert plan["planId"] and [item["id"] for item in plan["targets"]] == [first, second], plan
        def canonical(value):
            return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
        excluded = digest(canonical(plan["exclusions"]))
        targets = [dict(id=item["id"], fingerprint=digest(excluded+canonical(item))) for item in plan["preview"]]
        assert plan["targets"] == targets
        pulse = json.loads((self.state/"system.pulse.v1.json").read_bytes())
        bound = dict(expiresAt=plan["expiresAtMonoMs"]//1000, host=pulse["host"], mode="permanent",
                     policyVersion=1, run=pulse["run"], targets=targets, uid=os.getuid())
        assert digest(canonical(bound)) == plan["planHash"]
        return dict(planId=plan["planId"], planHash=plan["planHash"], reclaim="permanent", requestId=first)

    def call(self, *args, **kwargs):
        # Test activity samples the driver's direct children. Run the
        # short-lived signed port clients under one stable parent so a
        # client exiting mid-snapshot cannot masquerade as an unknown
        # workload. The actual fixture workloads remain direct children.
        client = SimpleNamespace(state=self.state)
        return peers.submit(BaseService.call, client, *args, **kwargs).result(timeout=10)


def setup(name, t3=False, batch=True):
    global root, state, repo, tree, other, ident, output, child, owner, release, receipt, q
    root = binary.parent/("p%d%s" % (os.getpid(), name))
    repo, (tree, other) = make(root)
    state = root/"v2"
    q = root/".minmacs-quarantine"
    if t3:
        tree, other = other, tree
    ident = digest(str(tree))[:32]
    child = digest(ident+"/node_modules")[:32]
    output = tree/"node_modules"
    owner, release, receipt = [state/d/(ident+".json") for d in ("owners", "releases", "receipts")]

    # Use a real independent P2 as the second finding. Keep the subject
    # first in canonical order so faults always interrupt the intended rid.
    if batch:
        companion()


def companion():
    global later, second
    aux = root/"aux"
    extra, (src, _) = make(aux)
    old = digest(str(src))[:32]
    for i in range(1_000_000):
        later = root/"pilot-worktrees"/("batch%d" % i)
        key = digest(str(later))[:32]
        second = digest(key+"/node_modules")[:32]
        if second > max(ident, child):
            break
    else:
        raise AssertionError("no later fixture ID")
    git("-C", extra, "worktree", "move", src, later)
    for directory in ("owners", "releases"):
        evidence = json.loads((aux/"v2"/directory/(old+".json")).read_text())
        if directory == "releases":
            evidence["treeId"] = key
        write(state/directory/(key+".json"), evidence)
    produce(path=later)


def produce(size=512, path=None):
    path = path or tree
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
    args = s.permanent(target)
    ack = s.call("act", args)
    assert ack == s.call("act", args)
    s.call("act", dict(args, requestId="new"), "conflict")
    row = s.done(ack)
    assert row["outcome"] == "deleted" and row["mode"] == "permanent" and not row["canRestore"], row
    assert row["beforeBytes"] and row["afterBytes"], row
    s.call("undo", dict(rid=row["rid"], requestId="undo"), "conflict")
    assert not (later/"node_modules").exists()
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
        row = s.done(s.call("act", s.permanent(child)), "failed")
        assert row["reason"] == "quarantine_refused" and not list(alt.iterdir()), row
    assert before == snapshot(tree)
    setup("mixed")
    produce()
    with Service(root) as s:
        parent = deleted(s, ident)
        live = s.inspect("jobs", id=parent["jobId"])
        assert len(live) == 4 and live[0] == parent and len({r["rid"] for r in live}) == 4, live
        assert all(r["outcome"] == "deleted" and not r["canRestore"] for r in live)
        assert not tree.exists()
        journal = (state/"journal/0").read_bytes()
        assert journal.count(b"deleted\0") == 4
    with Service(root) as s:
        replay = s.inspect("jobs", id=parent["jobId"])
        assert replay[0] == parent and {r["rid"]: r for r in replay} == {r["rid"]: r for r in live}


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
        args = s.permanent(ident)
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
        elif case == "missing_release":
            release.unlink()
        elif case == "invalid_release":
            update(release, generation=0)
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
            assert old == refs() and before == after and (later/"node_modules").is_dir(), case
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
    for case in ("missing_release", "invalid_release", "wrong_repo", "wrong_base", "unmerged",
                 "head_changed", "expired", "lockfile",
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
            if verb == "undo":
                args = dict(rid=rid)
            else:
                args = s.permanent(ident) if mode == "permanent" else s.plan(ident)
            args["requestId"] = "simulate-"+mode
            # M3b exposes neither verb in the shipping CLI.
            cli = sp.run([sys.argv[4], verb, "--json", json.dumps(args)], stdin=sp.DEVNULL,
                         capture_output=True, timeout=5)
            assert cli.returncode == 2 and b"unknown verb" in cli.stderr, cli
            # A caller outside the peer list and a simulated AX press
            # through an enrolled peer without fresh owner authentication.
            write(s.allow, [])
            s.call(verb, args, "denied")
            write(s.allow, s.enrolled)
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
            args = s.permanent(ident)
            if decision == "marker":
                (state/"DELETE_STOP").touch()
            if decision in ("marker", "stop"):
                s.call("act", args, "denied")
            else:
                s.call("act", dict(args, reclaim="reversible"), "invalid")
                write(s.allow, [s.daemon, s.actor, dict(s.peer, cdhash="0"*40)])
                s.call("act", args, "denied")
                write(s.allow, s.enrolled)
                ack = s.call("act", args)
                assert s.done(ack, "failed")["reason"] == "denied"
                assert s.call("act", args) == ack
                s.call("act", dict(args, requestId="another"), "conflict")
        assert before == snapshot(tree)

    setup("changed-during-review")
    before = snapshot(tree), snapshot(later)
    with Service(root, "approve", "--fault", "reviewed") as s:
        ack = s.call("act", s.permanent(ident))
        wait((state/"review-ready").exists)
        # Withhold the later finding's release while simulated approval
        # is pending. The whole plan must fail before the first effect.
        (state/"releases"/(digest(str(later))[:32]+".json")).unlink()
        (state/"continue").touch()
        assert s.done(ack, "failed")["reason"] == "missing_release"
        assert before == (snapshot(tree), snapshot(later))

    setup("consent")
    before = snapshot(tree), snapshot(later)
    with Service(root, "approve", "--fault", "job") as s:
        args = s.permanent(ident)
        ack = s.call("act", args)
        wait((state/"fault-hit").exists)
    # Consent was durable but no target had started. Neither restart nor
    # retry may turn that interrupted summary into an executable plan.
    for _ in range(2):
        with Service(root) as s:
            summary, = s.inspect("jobs", id=ack["jobId"])
            assert summary["status"] == "failed" and summary["reason"] == "interrupted", summary
            assert s.call("act", args) == ack
            s.call("act", dict(args, requestId="another"), "conflict")
            assert before == (snapshot(tree), snapshot(later))

    setup("daemon-exit")
    before = snapshot(later)
    with Service(root, "approve", "--fault", "between-trees") as s:
        args = s.permanent(ident)
        ack = s.call("act", args)
        wait((state/"first-done").exists)
        assert not tree.exists()
    # The daemon has exited. Let its old worker observe the disconnect
    # before a new daemon can publish a pulse or acquire the host lock.
    (state/"continue").touch()
    def released():
        try:
            os.close(lock(state))
            return True
        except BlockingIOError:
            return False
    wait(released)
    with Service(root) as s:
        assert s.call("act", args) == ack
        assert s.inspect("jobs", id=ack["jobId"])[0]["status"] == "partial"
        assert before == snapshot(later)

    setup("config", batch=False)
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
    untouched = snapshot(later)
    original = snapshot(output)
    st = output.stat()
    with Service(root, "approve", "--fault", step) as s:
        args = s.permanent(child)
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
        assert later.is_dir() and untouched == snapshot(later)
        if variant:
            assert s.inspect("jobs", id="actor")[0]["reason"] == "reconcile_blocked"
            assert preserved == snapshot(q)
        else:
            rows = s.inspect("jobs", id=ack["jobId"])
            assert rows and not list(q.iterdir()), rows
            if step in ("prepared", "q-manifest", "q-renamed", "isolated"):
                assert snapshot(output) == original and output.stat().st_ino == st.st_ino
            else:
                aggregate, target = rows
                assert aggregate["status"] == "partial" and not aggregate["canRestore"], rows
                assert aggregate["rid"] != target["rid"]
                assert s.call("act", args) == ack
                s.call("act", dict(args, requestId="again"), "conflict")
                assert untouched == snapshot(later)
                assert not output.exists() and target["outcome"] == "deleted" and not target["canRestore"], rows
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
    for fault in ("committing-sync", "before-seal", "directory-sync", "commit-directory-sync"):
        setup(fault)
        produce()
        original = snapshot(output)
        inode = output.stat().st_ino
        with Service(root, "approve", "--fault", fault) as s:
            ack = s.call("act", s.permanent(child))
            if fault == "before-seal":
                wait((state/"fault-hit").exists)
            else:
                s.done(ack, "unknown")
        folder, = q.iterdir()
        held = folder/"payload"
        renamed = fault == "commit-directory-sync"
        assert held.stat().st_ino == inode and (folder/"commit").exists() == renamed
        assert (folder/"commit.tmp").exists() == (fault == "directory-sync")
        assert {held/k.relative_to(output): v for k, v in original.items()} == snapshot(held)
        assert b"committing\0" in (state/"journal/0").read_bytes()
        preserved = snapshot(q)
        for _ in range(2):
            with Service(root) as s:
                if renamed:
                    # The seal survived. Reconciliation must verify and
                    # sync it before finishing the consented transaction.
                    summary, row = s.inspect("jobs", id=ack["jobId"])
                    assert row["outcome"] == "deleted" and not row["canRestore"], row
                    assert not list(q.iterdir()) and not s.inspect("jobs", id="actor")
                else:
                    blocked(s)
                    assert preserved == snapshot(q)
                assert not output.exists()
        print("  two restarts after", fault, flush=True)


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
            args = s.permanent(ident if nested else child)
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
            s.call("act", s.permanent(child))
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
    for case in ("completed", "intact", "partial", "registration", "studio", "branch", "manifest",
                 "repo-lock", "missing-before", "missing-after", "prepared-only", "last", "sibling"):
        setup("p1"+case)
        if case == "last":
            git("-C", repo, "worktree", "remove", "--", other)
        original = snapshot(tree)
        step = "p1-after" if case in ("completed", "branch", "missing-after", "last", "sibling") else "p1-before"
        with Service(root, "approve", "--fault", step) as s:
            ack = s.call("act", s.permanent(ident))
            wait((state/"fault-hit").exists)
        manifest, = (state/"journal").glob("*.p1.manifest")
        assert str(tree).encode() in manifest.read_bytes()
        if case.startswith("missing-"):
            for segment in (state/"journal").glob("[0-5]"):
                segment.unlink()
        elif case == "prepared-only":
            with (state/"journal/0").open("r+b") as journal:
                journal.truncate(2*432)  # prepared job and prepared P1
        elif case == "manifest":
            manifest.write_bytes(b"broken")
        elif case == "partial":
            (tree/"a").unlink()
        elif case == "registration":
            tree.rename(root/"moved")
        elif case == "sibling":
            (repo/".git/worktrees"/other.name/"config.worktree").write_text("[core]\nfilemode = false\n")
        elif case == "branch":
            git("-C", repo, "commit", "--allow-empty", "-qm", "advance")
            git("-C", repo, "update-ref", "refs/heads/"+tree.name, "main")
        elif case == "studio":
            (state/"DELETE_STOP").touch()
        elif case == "repo-lock":
            fd = lock(repo/".git")
        evidence = snapshot(state/"journal")
        before = snapshot(tree), snapshot(repo/".git"), tree.exists()
        try:
            for _ in range(2):
                with Service(root) as s:
                    if case in ("completed", "intact", "last"):
                        summary, row = s.inspect("jobs", id=ack["jobId"])
                        assert not row["canRestore"]
                        if case in ("completed", "last"):
                            assert row["outcome"] == "deleted" and not tree.exists(), row
                        else:
                            assert row["status"] == "failed" and row["reason"] == "interrupted", row
                            assert original == snapshot(tree)
                    else:
                        blocked(s)
                        assert evidence == snapshot(state/"journal")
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
        ack = s.call("act", s.permanent(ident))
        wait((state/"git-pid").exists)
        start = time.monotonic()
        pid = int((state/"git-pid").read_text())
        identity = start_time(pid)
        def status(expected):
            rows = s.inspect("jobs", id=ack["jobId"])
            if expected == "deleted":
                return rows[0] if rows[0]["outcome"] == expected else None
            return next((r for r in rows[1:] if r["outcome"] == expected), None)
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
        row = s.done(s.call("act", s.permanent(ident)), "unknown")
        assert row["reason"] == "reconcile_blocked" and release.with_suffix(".lock").exists()
        assert not tree.exists()
    with Service(root) as s:
        blocked(s)
    release.with_suffix(".lock").unlink()
    with Service(root) as s:
        summary, recovered = s.inspect("jobs", id=row["jobId"])
        assert recovered["outcome"] == "deleted" and not recovered["canRestore"]


def orphan():
    setup("orphan")
    try:
        with Service(root, "approve", "--fault", "orphan-git") as s:
            ack = s.call("act", s.permanent(ident))
            wait((state/"fault-hit").exists)
            assert (state/"fault-hit").read_text() == "orphan-git"
            pid = int((state/"git-pid").read_text())
            identity = start_time(pid)
        manifest, = (state/"journal").glob("*.p1.manifest")
        evidence = snapshot(state/"journal")
        with Service(root) as replacement:
            # The host lock refuses startup even before repo reconciliation.
            replacement.call("inspect", dict(domain="jobs"), "unavailable")
            assert_locked(state)
            assert_locked(repo/".git")
            assert start_time(pid) == identity and tree.is_dir()
            assert manifest.exists() and snapshot(state/"journal") == evidence
    finally:
        (state/"git-continue").touch()

    def finished():
        try:
            os.close(lock(state))
            os.close(lock(repo/".git"))
            return not tree.exists()
        except BlockingIOError:
            return False
    wait(finished)
    assert not (state/"git-signal").exists()
    for _ in range(2):
        with Service(root) as s:
            assert not s.inspect("jobs", id="actor") and not manifest.exists()
            summary, row = s.inspect("jobs", id=ack["jobId"])
            assert row["outcome"] == "deleted" and not row["canRestore"], row


def nested():
    setup("nested")
    produce()
    with Service(root, "approve", "--fault", "nested-done") as s:
        args = s.permanent(ident)
        plan = s.call("propose", dict(mode="permanent", findingIds=[ident, second]))
        parent, sibling = plan["preview"]
        nested_output, = parent["subtargets"]
        assert parent["path"] == str(tree) and nested_output["path"] == str(output)
        assert nested_output["id"] == child and nested_output["bytes"] > 0
        assert sibling["class"] == "P2" and sibling["path"] == str(later/"node_modules")
        ack = s.call("act", args)
        wait((state/"fault-hit").exists)
    assert tree.is_dir() and not output.exists()
    before = snapshot(tree)
    for _ in range(2):
        with Service(root) as s:
            summary, *parts = s.inspect("jobs", id=ack["jobId"])
            assert summary["status"] == "partial" and (later/"node_modules").is_dir()
            parent, part = sorted(parts, key=lambda r: r["status"] != "partial")
            assert parent["status"] == "partial" and parent["reason"] == "interrupted", parent
            assert parent["rid"] != part["rid"] and part["outcome"] == "deleted", part
            assert not parent["canRestore"] and not part["canRestore"]
            assert not s.inspect("jobs", id="actor") and before == snapshot(tree)


def pair(s, mode):
    ids = sorted((ident, digest(str(other))[:32]))
    s.verified(*ids)
    plan = s.call("propose", dict(mode=mode, findingIds=ids))
    assert [item["id"] for item in plan["targets"]] == ids, plan
    return s.call("act", dict(reclaim=mode, planId=plan["planId"],
                  planHash=plan["planHash"], requestId="pair"))


def reversible():
    for restart in (False, True):
        setup("undo"+str(restart), batch=False)
        first, second = sorted((tree, other), key=lambda path: digest(str(path))[:32])

        def undo(s):
            assert not s.inspect("jobs", id="actor")
            rows = s.inspect("jobs", id=ack["jobId"])
            assert len({r["rid"] for r in rows}) == 3 and rows[0]["status"] == "partial", rows
            assert rows[0]["rid"] == ack["jobId"] and not rows[0]["canRestore"]
            success, = [r for r in rows if r["canRestore"]]
            assert success["status"] == "done" and any(r["status"] == "failed" for r in rows)
            s.done(s.call("undo", dict(rid=success["rid"], requestId="undo")), "restored")
            assert (first/"a").read_text() == "one" and (second/"a").read_text() == "keep"

        with Service(root, "approve", "--fault", "between-trees") as s:
            ack = pair(s, "reversible")
            wait((state/"first-done").exists)
            assert not first.exists()
            (second/"a").write_text("keep")
            (state/"continue").touch()
            s.done(ack, "partial")
            if not restart:
                undo(s)
        with Service(root) as s:
            if restart:
                undo(s)
            assert not s.inspect("jobs", id="actor") and first.is_dir()


def siblings():
    for change in ("", "config", "refs", "HEAD", "third-HEAD", "third-config"):
        setup("pair"+change, batch=False)
        third = root/"unrelated"
        git("-C", repo, "worktree", "add", "-qb", "unrelated", third)
        admin = repo/".git/worktrees"/third.name
        first, second = sorted((tree, other), key=lambda path: digest(str(path))[:32])
        original = snapshot(second)
        flags = ("--fault", "between-trees") if change else ()
        with Service(root, "approve", *flags) as s:
            ack = pair(s, "permanent")
            if change:
                wait((state/"first-done").exists)
                assert not first.exists() and second.is_dir()
                if change == "third-HEAD":
                    head = admin/"HEAD"
                    old = head.stat()
                    head.write_bytes(head.read_bytes().replace(b"unrelated", b"elsewhere"))
                    os.utime(head, ns=(old.st_atime_ns, old.st_mtime_ns))
                elif change == "third-config":
                    (admin/"config.worktree").write_text("[core]\nfilemode = false\n")
                elif change == "config":
                    git("-C", repo, "config", "user.name", "Changed")
                elif change == "refs":
                    git("-C", repo, "branch", "unexpected")
                else:
                    # Change only common HEAD, preserving the checkout refs.
                    (repo/".git/HEAD").write_text(git("-C", repo, "rev-parse", "main")+"\n")
                (state/"continue").touch()
            def finished():
                rows = s.inspect("jobs", id=ack["jobId"])
                return len(rows) == 3 and all(r["status"] != "pending_approval" for r in rows) and rows
            rows = wait(finished)
            assert not first.exists() and third.is_dir() and all(not r["canRestore"] for r in rows)
            assert len({r["rid"] for r in rows}) == 3 and rows[0]["rid"] == ack["jobId"]
            if change:
                assert snapshot(second) == original and {r["status"] for r in rows} == {"done", "failed", "partial"}, rows
                assert any(r["reason"] == "identity_changed" for r in rows)
            else:
                assert not second.exists() and all(r["outcome"] == "deleted" for r in rows), rows
        print("  same repository", change or "both removed", flush=True)


if __name__ == "__main__":
    with ProcessPoolExecutor(max_workers=1) as peers:
        globals()[sys.argv[3]]()
