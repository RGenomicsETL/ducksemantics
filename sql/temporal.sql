-- Temporal semantics over append-only statements.
--
-- A statement relation has columns subject, predicate and recorded_at, plus
-- any value and source columns. Rows are never updated: a newer row for the
-- same subject and predicate supersedes the older one.

-- The statements in force at `moment`: for each subject and predicate, the
-- latest row recorded at or before it. `statements` names the relation.
CREATE OR REPLACE MACRO dcs.main.dcs_as_of(statements, moment) AS TABLE
  SELECT *
  FROM query_table(statements)
  WHERE recorded_at <= moment
  QUALIFY row_number() OVER (PARTITION BY subject, predicate ORDER BY recorded_at DESC) = 1;

-- Subjects and predicates whose statement in force differs between two
-- moments, with both rows' recording times. A side is NULL when no statement
-- was in force then.
CREATE OR REPLACE MACRO dcs.main.dcs_changed_between(statements, earlier, later) AS TABLE
  SELECT coalesce(a.subject, b.subject) AS subject,
         coalesce(a.predicate, b.predicate) AS predicate,
         a.recorded_at AS earlier_recorded_at,
         b.recorded_at AS later_recorded_at
  FROM dcs.dcs_as_of(statements, earlier) a
  FULL JOIN dcs.dcs_as_of(statements, later) b
    ON a.subject = b.subject AND a.predicate = b.predicate
  WHERE a.recorded_at IS DISTINCT FROM b.recorded_at;
