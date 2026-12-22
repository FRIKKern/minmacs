# The files and the log around the released app's launch, for test/shell/released.sh.
#   released.py seed <user> <support>     files of a person's, and a log that stopped 36 hours ago
#   released.py tree <user> <support>     every path but the log's own files, with what each holds
#   released.py log <support> <since>     the log after a run, as one line
import hashlib
import math
import os
import pathlib
import sqlite3
import sys
import time

LOG = ("minmacs.sqlite", "minmacs.sqlite-wal", "minmacs.sqlite-shm")
RECENT, HOURLY = "core.disk.free.recent", "core.disk.free"


def seed(user, support):
    for name in ("Documents/letter.txt", ".Trash/old item", "Library/Caches/tool/blob", "code/app/node_modules/a/index.js",
                 "code/app/.git/worktrees/gone/gitdir", "Library/Application Support/Other/data"):
        path = user / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("keep " + name)
    for name in ("staged/fixture/item", "core/trashed/record.json", "quiet/holds.json"):
        path = support / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("{}")
    db = sqlite3.connect(support / LOG[0])
    db.execute("CREATE TABLE points (series TEXT NOT NULL, bucket INTEGER NOT NULL, at REAL NOT NULL, value REAL NOT NULL,"
               " PRIMARY KEY (series, bucket))")
    hour = math.floor(time.time() / 3600)
    # 100 hours that fall, ending 36 hours ago, and the hour before this one, which the app quit in: three points, mean 50 GB.
    rows = [(HOURLY, h, h * 3600, 9e10 - (h - hour) * 1e8) for h in range(hour - 136, hour - 36)]
    rows += [(RECENT, (at := (hour - 1) * 3600 + n * 600) // 300, at, 4e10 + n * 1e10) for n in range(3)]
    db.executemany("INSERT INTO points VALUES (?,?,?,?)", rows)
    db.commit()
    db.close()
    print(hour - 1)


def tree(user, support):
    own = {support / name for name in LOG}
    for folder, folders, files in os.walk(user):
        folders.sort()
        for name in sorted(files) + folders:
            path = pathlib.Path(folder, name)
            if path in own:
                continue
            s = path.lstat()
            # A folder's own time moves when the log's -wal file comes and goes in it, so only files carry one.
            what = "folder" if path.is_dir() else f"{s.st_size} {s.st_mtime_ns} {hashlib.sha256(path.read_bytes()).hexdigest()}"
            print(path.relative_to(user), oct(s.st_mode), s.st_ino, what)


def log(support, since):
    db = sqlite3.connect((support / LOG[0]).as_uri() + "?mode=ro", uri=True)
    one = lambda sql, *a: db.execute(sql, a).fetchone()[0]
    fresh = db.execute("SELECT value FROM points WHERE series=? AND at>?", (RECENT, since)).fetchall()
    disk = os.statvfs(support)
    near = all(abs(v - disk.f_bavail * disk.f_frsize) < 50e9 for v, in fresh)
    print("rows", one("SELECT count(*) FROM rows"), "series", one("SELECT count(DISTINCT series) FROM points"),
          "fresh", "yes" if fresh and near else "no", "old", one("SELECT count(*) FROM points WHERE series=? AND at<?", HOURLY, since - 30 * 3600))


user = pathlib.Path(sys.argv[2])
if sys.argv[1] == "seed":
    seed(user, pathlib.Path(sys.argv[3]))
elif sys.argv[1] == "tree":
    tree(user, pathlib.Path(sys.argv[3]))
elif sys.argv[1] == "newest":
    print(sqlite3.connect((user / LOG[0]).as_uri() + "?mode=ro", uri=True).execute(
        "SELECT max(at) FROM points WHERE series=?", (RECENT,)).fetchone()[0])
elif sys.argv[1] == "hour":
    row = sqlite3.connect((user / LOG[0]).as_uri() + "?mode=ro", uri=True).execute(
        "SELECT value FROM points WHERE series=? AND bucket=?", (HOURLY, int(sys.argv[3]))).fetchone()
    print("none" if row is None else round(row[0]))
else:
    log(user, float(sys.argv[3]))
