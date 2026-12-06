-- As-of semantics over append-only statements.
CREATE TABLE assertion(subject VARCHAR, predicate VARCHAR, value VARCHAR, source VARCHAR, recorded_at TIMESTAMP);
INSERT INTO assertion VALUES
  ('var:1', 'classification', 'Uncertain significance', 'release 2024-03', '2024-03-04'),
  ('var:1', 'classification', 'Likely pathogenic',      'release 2025-09', '2025-09-01'),
  ('var:1', 'classification', 'Pathogenic',             'release 2026-11', '2026-11-02'),
  ('var:1', 'review_status',  'single submitter',       'release 2024-03', '2024-03-04'),
  ('var:2', 'classification', 'Benign',                 'release 2024-03', '2024-03-04'),
  ('var:3', 'classification', 'Benign',                 'release 2025-09', '2025-09-01');

SELECT CASE WHEN list(subject || '|' || predicate || '|' || value ORDER BY subject, predicate) =
  ['var:1|classification|Uncertain significance', 'var:1|review_status|single submitter',
   'var:2|classification|Benign']
  THEN true ELSE error('dcs_as_of returns the statements in force') END
FROM dcs.dcs_as_of('assertion', TIMESTAMP '2024-06-10');

-- The boundary is inclusive, and nothing is in force before the first record.
SELECT CASE WHEN (SELECT value FROM dcs.dcs_as_of('assertion', TIMESTAMP '2025-09-01')
                  WHERE subject = 'var:1' AND predicate = 'classification') = 'Likely pathogenic'
  AND (SELECT count(*) FROM dcs.dcs_as_of('assertion', TIMESTAMP '2020-01-01')) = 0
  AND (SELECT count(*) FROM dcs.dcs_as_of('assertion', NULL::TIMESTAMP)) = 0
  THEN true ELSE error('dcs_as_of boundaries') END;

-- Every column of the relation comes back, including ones the macro does not name.
SELECT CASE WHEN (SELECT source FROM dcs.dcs_as_of('assertion', TIMESTAMP '2026-12-01')
                  WHERE subject = 'var:1' AND predicate = 'classification') = 'release 2026-11'
  THEN true ELSE error('dcs_as_of keeps the columns of the relation') END;

-- var:1 was reclassified, var:3 is new, var:2 and the review status did not change.
SELECT CASE WHEN list(subject || '|' || predicate || '|' || coalesce(earlier_recorded_at::DATE::VARCHAR, 'none')
                      || '|' || later_recorded_at::DATE::VARCHAR ORDER BY subject) =
  ['var:1|classification|2024-03-04|2026-11-02', 'var:3|classification|none|2025-09-01']
  THEN true ELSE error('dcs_changed_between') END
FROM dcs.dcs_changed_between('assertion', TIMESTAMP '2024-06-10', TIMESTAMP '2026-12-01');

SELECT CASE WHEN (SELECT count(*) FROM dcs.dcs_changed_between('assertion', TIMESTAMP '2026-12-01', TIMESTAMP '2026-12-01')) = 0
  THEN true ELSE error('dcs_changed_between of one moment is empty') END;

-- What each past decision could know when it was made, against what is in force now.
CREATE TABLE decision(case_id VARCHAR, subject VARCHAR, decided_at TIMESTAMP);
INSERT INTO decision VALUES ('case-7', 'var:1', '2024-06-10'), ('case-9', 'var:2', '2025-01-20');
SELECT CASE WHEN list(d.case_id || '|' || known.value || '|' || current.value ORDER BY d.case_id) =
  ['case-7|Uncertain significance|Pathogenic', 'case-9|Benign|Benign']
  THEN true ELSE error('ASOF JOIN composes with dcs_as_of') END
FROM decision d
ASOF JOIN (SELECT * FROM assertion WHERE predicate = 'classification') known
  ON known.subject = d.subject AND known.recorded_at <= d.decided_at
JOIN dcs.dcs_as_of('assertion', TIMESTAMP '2026-12-01') current
  ON current.subject = d.subject AND current.predicate = 'classification';
