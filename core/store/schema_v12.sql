-- Upstream Context Mode schema baseline v12 (context-mode@2.2.25, commit db51100).
-- This is the data contract shared with upstream; keep DDL compatible.
CREATE TABLE events (
  seq            INTEGER PRIMARY KEY AUTOINCREMENT,
  session_id     TEXT NOT NULL,
  worktree       TEXT NOT NULL,
  agent          TEXT NOT NULL,
  kind           TEXT NOT NULL CHECK (kind IN ('prompt','edit','cmd','toolerr','index','cost','decision')),
  tool           TEXT,
  key            TEXT,
  path           TEXT,
  ok             INTEGER,
  exit_code      INTEGER,
  bytes          INTEGER,
  body           TEXT,
  turn           INTEGER NOT NULL,
  sandbox_bytes  INTEGER NOT NULL DEFAULT 0,
  returned_bytes INTEGER NOT NULL DEFAULT 0,
  created_at     INTEGER NOT NULL,
  accessed_at    INTEGER NOT NULL,
  subagent       TEXT,
  call_id        TEXT
);
CREATE TABLE meta (
  key   TEXT PRIMARY KEY,
  value TEXT NOT NULL
);
CREATE TABLE sources (
  id          INTEGER PRIMARY KEY AUTOINCREMENT,
  session_id  TEXT NOT NULL,
  worktree    TEXT NOT NULL,
  agent       TEXT NOT NULL,
  kind        TEXT NOT NULL CHECK (kind IN ('path','content','url')),
  label       TEXT NOT NULL,
  bytes_total INTEGER NOT NULL,
  chunk_count INTEGER NOT NULL,
  created_ts  INTEGER NOT NULL,
  created_at  TEXT NOT NULL,
  accessed_ts INTEGER NOT NULL,
  unit_lo     INTEGER,
  unit_hi     INTEGER,
  chunk_lo    INTEGER,
  chunk_hi    INTEGER
);
CREATE VIRTUAL TABLE "chunks" USING fts5(
  source_id UNINDEXED,
  session_id UNINDEXED,
  worktree UNINDEXED,
  agent UNINDEXED,
  ord UNINDEXED,
  body,
  title,
  tokenize = 'porter unicode61 remove_diacritics 2'
);
CREATE VIRTUAL TABLE chunks_tri USING fts5(
  body,
  title,
  tokenize = 'trigram',
  content = ''
);
CREATE VIRTUAL TABLE chunks_vocab USING fts5vocab(chunks, 'row');
CREATE VIRTUAL TABLE line_units USING fts5(
  body,
  source_id UNINDEXED,
  session_id UNINDEXED,
  ord UNINDEXED,
  tokenize = 'porter unicode61 remove_diacritics 2'
);
CREATE INDEX idx_events_call_id ON events(call_id) WHERE call_id IS NOT NULL;
CREATE UNIQUE INDEX idx_events_cost_session_turn ON events(session_id, turn) WHERE kind = 'cost';
CREATE INDEX idx_events_session_kind_key_seq ON events(session_id, kind, key, seq);
CREATE INDEX idx_events_session_kind_seq ON events(session_id, kind, seq);
CREATE INDEX idx_events_session_seq_state ON events(session_id, seq, kind, ok, path, turn);
CREATE INDEX idx_events_worktree_seq ON events(worktree, seq, session_id, kind);
CREATE INDEX idx_sources_accessed ON sources(accessed_ts);
CREATE INDEX idx_sources_session ON sources(session_id, id);
PRAGMA user_version = 12;
