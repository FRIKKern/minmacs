import ctypes as c
import hashlib
import json
import os
from pathlib import Path
import sqlite3
import struct
import subprocess
import sys
import tempfile
import time

host = "ab"*16


def digest(data):
    return hashlib.sha256(data.encode()).hexdigest()


def write(path, value):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    path.write_text(json.dumps(value))
    path.chmod(0o600)


def git(*args):
    # A commit can return while detached maintenance still holds objects/maintenance.lock.
    # Run it synchronously so removing the lock cannot change the next probe's snapshot.
    return subprocess.check_output(["git", "-c", "user.name=Fixture", "-c", "user.email=fixture@example.org",
                                    "-c", "commit.gpgsign=false", "-c", "maintenance.autoDetach=false",
                                    "-c", "gc.autoDetach=false", *args], timeout=5, text=True).strip()


class Row(c.Structure):
    _fields_ = [(key, c.c_uint64) for key in ("bytes", "dev", "ino", "expires", "observed", "measuredWall")] + [
        (key, c.c_char * n) for key, n in zip(("id", "owner", "kind", "reason", "fingerprint", "rid", "grade"),
                                            (33, 24, 12, 48, 65, 65, 2))]


def make(root):
    root.mkdir(mode=0o700)
    v2 = root / "v2"
    v2.mkdir(mode=0o700)
    (v2 / "core.lock").write_text(host)
    (v2 / "core.lock").chmod(0o600)
    repo = root / "repo"
    git("init", "-q", "-b", "main", repo)
    (repo / "a").write_text("one")
    (repo / "Sources").mkdir()
    (repo / "Sources/File.txt").write_text("two")
    (repo / ".gitignore").write_text(".env\nnode_modules/\nextra\n")
    (repo / "package-lock.json").write_text("{}")
    git("-C", repo, "add", ".")
    git("-C", repo, "commit", "-qm", "fixture")
    git("-C", repo, "remote", "add", "origin", "https://github.com/fixture/repo.git")
    head = git("-C", repo, "rev-parse", "HEAD")
    paths = [root / "pilot-worktrees/pilot", root / ".t3/worktrees/repo/linked"]
    now = int(time.time())
    for path in paths:
        git("-C", repo, "worktree", "add", "-q", "-b", path.name, path)
        tree = digest(str(path))[:32]
        release = dict(host=host, treeId=tree, repoId="1234", head=head, session="session", generation=1,
                       expiresAt=now+600)
        owner = dict(session="session", generation=1, pid=2147483646, startTime=1, repoId="1234",
                     commonId=digest(str(repo / ".git")), repository="fixture/repo", targetBranch="main",
                     targetOid=head, confirmedAt=now, pr=10)
        write(v2 / "releases" / (tree+".json"), release)
        write(v2 / "owners" / (tree+".json"), owner)
    staged = root / "staged/record-1"
    staged.mkdir(parents=True)
    (staged / ".minmacs").write_text("record-1")
    (staged / ".minmacs").chmod(0o600)
    (staged / "0.kept").write_bytes(b"kept")
    # Start with a checkpointed WAL-mode image and no sidecars, even on
    # systems where the writer keeps an empty WAL after closing.
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        seed = Path(tmp) / "seed.sqlite"
        db = sqlite3.connect(seed)
        mode = db.execute("PRAGMA journal_mode=WAL").fetchone()
        assert mode == ("wal",)
        db.execute("create table rows(row integer primary key, rid text, tbl text, state text)")
        db.executemany("insert into rows(rid,tbl,state) values ('record-1','undo',?)", [("started",), ("waiting",)])
        db.commit()
        checkpoint = db.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()
        assert checkpoint == (0, 0, 0)
        db.close()
        (root / "minmacs.sqlite").write_bytes(seed.read_bytes())
    assert not (root / "minmacs.sqlite-wal").exists()
    return repo, paths


def snapshot(root):
    result = {}
    for path in root.rglob("*"):
        st = path.lstat()
        result[path] = (st.st_ino, st.st_mtime_ns, st.st_size,
                        None if path.is_symlink() or not path.is_file() else hashlib.sha256(path.read_bytes()).digest())
    return result


def run(root, binary):
    repo, (path, other) = make(root)
    tree = digest(str(path))[:32]
    def probe(*args, override=None, incomplete=False, binding=None):
        assert not (repo / ".git/objects/maintenance.lock").exists(), args
        before = snapshot(root)
        cmd = [binary, host, *args, "--root", root]
        if override:
            cmd += ["--git", override]
        env = None if binding is None else dict(os.environ, GIT_BIN=binding)
        result = subprocess.check_output(cmd, timeout=6, env=env)
        assert snapshot(root) == before, args
        version, count, partial, _ = struct.unpack("=IIII", result[:16])
        assert version == 1 and bool(partial) == incomplete and len(result) == 16+count*c.sizeof(Row)
        return list((Row*count).from_buffer_copy(result[16:]))

    def check(reason, grade="V", job="tree", override=None):
        row, = probe(job, tree, override=override)
        assert (row.reason.decode(), row.grade.decode()) == (reason, grade), (reason, row.reason, row.grade)

    assert {r.owner for r in probe("discover")} == {b"pilot-worktrees", b"t3-worktrees"}
    second = root / ".t3/worktrees"
    second.rename(second.with_name("saved"))
    assert len(probe("discover")) == 1
    second.symlink_to("saved")
    assert len(probe("discover", incomplete=True)) == 1
    second.unlink()
    second.with_name("saved").rename(second)
    check("verified", "P")
    assert probe("tree", digest(str(other))[:32])[0].grade == b"P"
    binary_row, = probe("resolve")
    slot = {b"clt": 0, b"xcode": 1}[binary_row.id]
    binding = f"{slot}:{binary_row.dev}:{binary_row.ino}"
    assert probe("tree", tree, binding=binding)[0].grade == b"P"
    for bad in ("+"+binding, " "+binding, binding+":0", f"{2**32+slot}:{binary_row.dev}:{binary_row.ino}",
                f"{slot}:{binary_row.dev}:{2**64}"):
        assert probe("tree", tree, binding=bad)[0].reason == b"git_unavailable"
    assert probe("staged")[0].reason == b"waiting"
    deep = root / "staged/record-1"
    for _ in range(49):
        deep = deep / "sub"
        deep.mkdir()
    assert probe("staged", incomplete=True)[0].bytes == 2**64-1
    for _ in range(49):
        deep.rmdir()
        deep = deep.parent
    db = sqlite3.connect(root / "minmacs.sqlite")
    db.execute("insert into rows(rid,tbl,state) values ('record-1','undo','done')")
    db.commit()
    assert (root / "minmacs.sqlite-wal").stat().st_size > 32
    assert probe("staged")[0].reason == b"done"
    db.close()
    assert probe("disk5")[0].bytes == 2**64-1
    data = root / ".codex"
    data.mkdir()
    (data / "opaque").write_bytes(bytes(12345))
    os.link(data / "opaque", data / "alias")
    assert probe("disk4")[0].bytes == (data / "opaque").stat().st_blocks*512
    trap = root / "git-trap"
    trap.write_text("#!/bin/sh\ntouch '"+str(root / "ran")+"'\nexit 1\n")
    trap.chmod(0o700)
    config = repo / ".git/config"
    original = config.read_text()
    for key in ("core.fsmonitor", "core.hooksPath", "filter.x.clean", "include.path", "includeIf.gitdir:/.path",
                "core.sshCommand", "protocol.file.allow", "diff.x.command", "merge.x.driver"):
        git("-C", repo, "config", key, str(trap))
        check("unsafe_config", override=trap)
        config.write_text(original)
    admin = Path((path / ".git").read_text().strip().split(": ", 1)[1])
    for name, reason in (("locked", "locked"), ("MERGE_HEAD", "git_in_progress"), ("REBASE_HEAD", "git_in_progress"),
                         ("config.worktree", "unsafe_config")):
        f = admin / name
        f.write_text("[core]\n hooksPath = /tmp\n")
        check(reason, override=trap)
        f.unlink()
    for name, reason in (("untracked", "dirty"), (".gitmodules", "nested_repo"), ("extra", "ignored_non_p2")):
        (path / name).write_text("kept")
        check(reason)
        (path / name).unlink()
    git("-C", path, "config", "core.ignoreCase", "true")
    for original_name, changed in (("Sources/File.txt", "Sources/file.txt"), ("Sources", "sources")):
        (path / original_name).rename(path / changed)
        check("path_case_drift" if (path / original_name).exists() else "dirty")
        (path / changed).rename(path / original_name)
    git("-C", path, "config", "core.filemode", "false")
    (path / "a").chmod(0o755)
    assert not git("-C", path, "status", "--porcelain")
    check("dirty")
    (path / "a").chmod(0o644)
    config.write_text(original)
    git("-C", path, "update-index", "--assume-unchanged", "a")
    check("unsupported_index")
    git("-C", path, "update-index", "--no-assume-unchanged", "a")
    (path / "a").write_text("changed")
    check("dirty")
    git("-C", path, "stash", "push", "-q")
    check("stash")
    git("-C", path, "stash", "drop", "-q")
    git("-C", path, "switch", "--detach", "-q")
    check("detached_or_unregistered")
    git("-C", path, "switch", "-q", path.name)
    (path / ".env").write_text("preserve")
    parent, item = probe("tree", tree)
    st = (path / ".env").stat()
    assert (parent.grade, parent.reason) == (b"V", b"contains_config")
    assert (item.grade, item.dev, item.ino, item.bytes) == (b"R", st.st_dev, st.st_ino, st.st_size)
    assert item.rid.decode() == tree and item.fingerprint != parent.fingerprint
    (path / ".env").unlink()
    (path / "nested/.git").mkdir(parents=True)
    check("nested_repo")
    (path / "nested/.git").rmdir()
    (path / "nested").rmdir()
    (path / "link").symlink_to(other)
    check("link_or_special")
    (path / "link").unlink()
    os.link(path / "a", path / "second")
    check("hardlink")
    (path / "second").unlink()
    modules = path / "node_modules"
    modules.mkdir()
    (modules / "a").write_text("output")
    check("ignored_non_p2")
    write(root / "v2/producers" / (tree+".json"), dict(producer="npm", recipe="npm-ci",
          directory="node_modules", pid=2147483646, startTime=1, outputs=digest(":node_modules/a:"+digest("output"))))
    check("verified", "P")
    # Port J. An unrelated process can occupy either released checkout,
    # including a producer's ignored output after the recorded PID exited.
    for target, cwd, opened in ((path, path, None), (other, root, other / "a"),
                                (path, root, modules / "a")):
        with subprocess.Popen([sys.executable, "-I", "-c",
                               "import sys; f=open(sys.argv[1]) if len(sys.argv)>1 else None; "
                               "print(1,flush=True); sys.stdin.read()", *([opened] if opened else [])],
                              cwd=cwd, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as active:
            try:
                assert active.stdout.readline() == b"1\n"
                busy, = probe("tree", digest(str(target))[:32])
                assert (busy.grade, busy.reason) == (b"V", b"active"), busy.reason
            finally:
                active.communicate(timeout=3)
    (modules / "a").write_text("unexpected")
    check("ignored_non_p2")
    (modules / "a").unlink()
    modules.rmdir()
    release = root / "v2/releases" / (tree+".json")
    owner = root / "v2/owners" / (tree+".json")
    receipt = root / "v2/receipts" / (tree+".json")
    rel, own = json.loads(release.read_text()), json.loads(owner.read_text())
    release.unlink()
    check("missing_release")
    for field, value, why in (("host", "other", "invalid_release"), ("treeId", "other", "invalid_release"),
                              ("head", "f"*40, "head_changed"), ("repoId", "other", "wrong_repo"),
                              ("generation", 2, "reopened"), ("expiresAt", 1, "expired")):
        write(release, {**rel, field: value})
        check(why)
    write(release, rel)
    lock = release.with_suffix(".lock")
    lock.touch()
    check("lockfile")
    lock.unlink()
    start = int(subprocess.check_output([binary.parent / "start", str(os.getpid())]))
    write(owner, dict(own, pid=os.getpid(), startTime=start))
    check("live_session")
    write(owner, dict(own, confirmedAt=int(time.time())-300))
    check("github_pending")
    write(owner, dict(own, targetOid=""))
    check("missing_token", job="github")
    for error in ("offline", "rate_limited"):
        receipt.parent.mkdir(exist_ok=True)
        receipt.write_text(error)
        check(error, job="github")
    merged = dict(repoId="1234", baseRefName="main", headRefOid=rel["head"], state="MERGED")
    for field, value, why in (("repoId", "456", "wrong_repo"), ("baseRefName", "wrong", "wrong_base"),
                              ("headRefOid", "e"*40, "head_changed"), ("state", "OPEN", "unmerged")):
        write(receipt, {**merged, field: value})
        check(why, job="github")
    # Receipt comparison uses the original PR head. In the squash and rebase
    # cases create distinct heads absent from the local main history.
    for method in ("merge", "squash", "rebase"):
        if method != "merge":
            git("-C", path, "commit", "--allow-empty", "-qm", method)
            check("head_changed", job="github")
        head = git("-C", path, "rev-parse", "HEAD")
        write(release, dict(rel, head=head))
        write(receipt, dict(merged, headRefOid=head))
        check("verified", "P", job="github")
    print("  both roots, private WAL, hostile config, Git status, releases, producer and receipt vetoes passed")


if __name__ == "__main__":
    run(Path(sys.argv[1]), Path(sys.argv[2]))
