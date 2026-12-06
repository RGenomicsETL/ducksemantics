-- Typed fields for one joint decision-model request. Options are maps from
-- keys to descriptions; a NULL description names a choice by its key alone.
CREATE OR REPLACE MACRO dcs.main.dcs_choice(id, question, options) AS
  struct_pack(id := id::VARCHAR, type := 'choice', question := question::VARCHAR,
              options := options::MAP(VARCHAR, VARCHAR));

-- Clef's noul question: the model template supplies true/false descriptions.
CREATE OR REPLACE MACRO dcs.main.dcs_boolean(id, question) AS
  struct_pack(id := id::VARCHAR, type := 'boolean', question := question::VARCHAR,
              options := NULL::MAP(VARCHAR, VARCHAR));

-- A score is an ordered list of described levels, numbered from zero.
CREATE OR REPLACE MACRO dcs.main.dcs_score(id, question, levels) AS
  struct_pack(id := id::VARCHAR, type := 'score', question := question::VARCHAR,
              options := map(list_transform(range(len(levels)), lambda i: i::VARCHAR), levels::VARCHAR[]));
