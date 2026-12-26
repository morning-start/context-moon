# core/store

- `schema_v12.sql` / `schema.mbt`: upstream Context Mode schema baseline v12 (shared `context.db` data contract).
- `Store::open`: creates a fresh DB at `user_version=0` by executing the v12 DDL and sets `user_version=12`; opening an existing v12 DB just verifies the version; any other version is rejected.
- `Store` is the seam M1's project/db pool and index code will use; it is not a full query layer.
