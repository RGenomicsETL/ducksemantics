-- The `dcs` catalog: an in-memory database that holds the SQL macros of
-- DuckClinSemantics. The extension runs the files named in sql/load.list, in
-- order, at LOAD; this file is the first. To use the macros without the
-- extension, read the same files with the DuckDB CLI, starting with this one.
--
-- An in-memory catalog holds no user data, is visible to every connection of
-- the instance, and goes away with it. A database attached as `dcs` that is
-- not in memory is an error, so the macros never persist into a user file.
--
-- Macros call each other through the `dcs.` qualifier because DuckDB resolves
-- names inside a macro body against the search path of the caller, not the
-- catalog of the macro.
SELECT error('a database attached as dcs is not in memory; detach it before loading duckclinsemantics')
FROM duckdb_databases() WHERE database_name = 'dcs' AND path IS NOT NULL;
ATTACH IF NOT EXISTS ':memory:' AS dcs;
