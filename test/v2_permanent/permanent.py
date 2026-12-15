"""Exercise the real daemon, signed peer and actor against disposable checkouts."""
import hashlib
import json
import os
from pathlib import Path
import resource
import subprocess as sp
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]/"v2_act"))
from reversible import Service, binary, digest, git, make, wait, write
from fixtures import snapshot


def setup(name):
    global root, state, repo, tree, other, ident, output, child, owner, release, receipt, q
    root = binary.parent/("p%d%s" % (os.getpid(), name))
    repo, (tree, other) = make(root)
    state = root/"v2"
    q = root/".minmacs-quarantine"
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
        deleted(s, ident)
        assert not tree.exists()
        journal = (state/"journal/0").read_bytes()
        assert journal.count(b"deleted\0") == 2


def update(path, **changes):
    write(path, {**json.loads(path.read_text()), **changes})


def refs():
    return git("-C", repo, "show-ref")


def positive(method):
    setup(method)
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
            git("-C", repo, "cherry-pick", head)
        update(owner, targetOid="", confirmedAt=0)
        write(receipt, dict(repoId="1234", baseRefName="main", state="MERGED", headRefOid=head))
        assert not git("-C", repo, "branch", "-r")
    else:
        head = git("-C", tree, "rev-parse", "HEAD")
        update(owner, pr=0)
    before = refs()
    with Service(root) as s:
        if method != "local":
            wait(lambda: any(r["reason"] == "github_pending" for r in s.inspect("trees", id=ident)))
            pending = s.call("propose", dict(mode="permanent", findingIds=[ident]))
            assert pending["pending"] and not pending["planHash"], pending
        deleted(s, ident)
    assert not tree.exists() and other.is_dir() and before == refs()
    assert git("-C", repo, "rev-parse", tree.name+"^{commit}") == head
    print("  branch and commit preserved", method, flush=True)


def negative(case, reason):
    setup(case)
    flags = ("--fault", case) if case in ("late-env", "lost-watch") else ()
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
        elif case in ("cwd", "opened"):
            active = sp.Popen([sys.executable, "-I", "-c",
                "import sys; f=open(sys.argv[1]); print(1,flush=True); sys.stdin.read()",
                tree/"a" if case == "opened" else repo/"a"], cwd=tree if case == "cwd" else root,
                stdin=sp.PIPE, stdout=sp.PIPE)
            assert active.stdout.readline() == b"1\n"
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
                assert active.poll() is None
        finally:
            if active:
                active.communicate(timeout=3)
                assert active.returncode == 0
        print("  veto", case, reason, flush=True)


def proof():
    for method in ("local", "merge", "squash", "rebase"):
        positive(method)
    for case in ("wrong_repo", "wrong_base", "unmerged", "head_changed", "expired", "lockfile",
                 "live_session", "missing_token", "generation", "session", "head"):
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
                         ("late-env", "late_change"), ("lost-watch", "late_change")):
        negative(case, reason)


def approval():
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
    for variant in ("studio", "changed", "foreign", "swap", "corrupt", "manifest"):
        crash("committing", variant)
    for variant in ("occupied", "partial"):
        crash("isolated", variant)


if __name__ == "__main__":
    globals()[sys.argv[3]]()
