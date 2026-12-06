-- dcs_macro_definitions() exports every macro of the dcs catalog as a TEMP
-- macro statement, in install order.
SELECT CASE WHEN (SELECT list(name ORDER BY name) FROM dcs_macro_definitions()) =
  (SELECT list(DISTINCT function_name ORDER BY function_name) FROM duckdb_functions() WHERE database_name = 'dcs')
  AND (SELECT count(*) FROM dcs_macro_definitions()) > 0
  THEN true ELSE error('dcs_macro_definitions names the macros of the dcs catalog') END;

SELECT CASE WHEN list(install_order ORDER BY install_order) = range(1, count(*) + 1)
  THEN true ELSE error('install_order counts from one without gaps') END
FROM dcs_macro_definitions();

SELECT CASE WHEN bool_and(starts_with(sql, 'CREATE OR REPLACE TEMP MACRO ' || name || '(')
  AND NOT contains(sql, 'dcs.') AND NOT ends_with(sql, ';') AND sql = rtrim(sql))
  THEN true ELSE error('each definition is one unqualified TEMP macro statement') END
FROM dcs_macro_definitions();

-- A macro is defined after the macros it calls.
SELECT CASE WHEN (SELECT install_order FROM dcs_macro_definitions() WHERE name = 'dcs_normalize')
  < (SELECT install_order FROM dcs_macro_definitions() WHERE name = 'dcs_annotate')
  AND (SELECT install_order FROM dcs_macro_definitions() WHERE name = 'dcs_as_of')
  < (SELECT install_order FROM dcs_macro_definitions() WHERE name = 'dcs_changed_between')
  THEN true ELSE error('definitions come in dependency order') END;
