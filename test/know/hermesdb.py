"""Makes a fake Hermes state.db for the Know checks, in WAL mode, with only the turn lease table MinMacs reads.
Usage: hermesdb.py <state.db path> <holder pid> <seconds until the lease expires, negative for an expired one>
There is no sessions or messages table, so a reader that asked for the conversation would find nothing.
The file is closed when it returns, so no -wal or -shm file is left. Times are in seconds, as Hermes writes them."""
import os, sqlite3, sys, time

path, pid, ttl = sys.argv[1], int(sys.argv[2]), float(sys.argv[3])
os.makedirs(os.path.dirname(path), exist_ok=True)
for x in (path, path + "-wal", path + "-shm"):
    if os.path.exists(x): os.remove(x)
db = sqlite3.connect(path)
db.execute("PRAGMA journal_mode=WAL")
db.execute("CREATE TABLE session_turn_leases (conversation_id TEXT PRIMARY KEY, holder TEXT NOT NULL, expires_at REAL NOT NULL)")
db.execute("INSERT INTO session_turn_leases VALUES ('conv-fixture', ?, ?)",
           ("pid=%d:turn=sess-fixture:task-1:0a1b2c3d:platform=cli" % pid, time.time() + ttl))
db.commit(); db.execute("PRAGMA wal_checkpoint(TRUNCATE)"); db.close()
for x in (path + "-wal", path + "-shm"):
    if os.path.exists(x): os.remove(x)
