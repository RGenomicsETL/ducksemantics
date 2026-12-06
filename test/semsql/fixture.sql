-- A small ontology with the SemanticSQL schema, written into the catalog
-- `onto` (an in-memory DuckDB database or a SQLite file; see test/run.sh).
-- Rows copy the shape of mondo.db: CURIE subjects, literal values in
-- `value`, IRIs in `object`, and synonym types on OWL axiom blank nodes.
CREATE TABLE onto.statements (stanza TEXT, subject TEXT, predicate TEXT, object TEXT,
                              value TEXT, datatype TEXT, language TEXT, graph TEXT);
CREATE TABLE onto.entailed_edge (subject TEXT, predicate TEXT, object TEXT);
CREATE TABLE onto.prefix (prefix TEXT, base TEXT);
INSERT INTO onto.prefix VALUES ('MONDO', 'http://purl.obolibrary.org/obo/MONDO_');
INSERT INTO onto.statements (subject, predicate, object, value) VALUES
    ('X:1', 'rdf:type', 'owl:Class', NULL),
    ('X:1', 'rdfs:label', NULL, 'cardiovascular disorder'),
    ('X:2', 'rdf:type', 'owl:Class', NULL),
    ('X:2', 'rdfs:label', NULL, 'myocardial infarction'),
    ('X:2', 'IAO:0000115', NULL, 'Necrosis of the myocardium.'),
    ('X:2', 'rdfs:subClassOf', 'X:1', NULL),
    ('X:2', 'oio:hasExactSynonym', NULL, 'heart attack'),
    ('X:2', 'oio:hasExactSynonym', NULL, 'MI'),
    ('X:2', 'oio:hasDbXref', NULL, 'ICD10CM:I21'),
    ('X:2', 'oio:hasDbXref', NULL, 'SCTID:22298006'),
    ('X:2', 'skos:exactMatch', 'ICD10CM:I21', NULL),
    ('X:2', 'rdfs:subClassOf', '_:b1', NULL),
    ('_:b0', 'owl:annotatedSource', 'X:2', NULL),
    ('_:b0', 'owl:annotatedProperty', 'oio:hasExactSynonym', NULL),
    ('_:b0', 'owl:annotatedTarget', NULL, 'MI'),
    ('_:b0', 'oio:hasSynonymType', 'obo:mondo#ABBREVIATION', NULL),
    ('X:3', 'rdf:type', 'owl:Class', NULL),
    ('X:3', 'rdfs:label', NULL, 'acute myocardial infarction'),
    ('X:3', 'rdfs:subClassOf', 'X:2', NULL),
    ('X:3', 'oio:hasRelatedSynonym', NULL, 'Heart  Attack'),
    ('X:3', 'oio:hasBroadSynonym', NULL, 'MI'),
    ('X:9', 'rdf:type', 'owl:Class', NULL),
    ('X:9', 'rdfs:label', NULL, 'obsolete heart attack'),
    ('X:9', 'oio:hasExactSynonym', NULL, 'heart attack'),
    ('X:9', 'owl:deprecated', NULL, 'true'),
    ('X:9', 'IAO:0100001', 'X:2', NULL),
    ('X:8', 'rdf:type', 'owl:Class', NULL),
    ('X:8', 'rdfs:label', NULL, 'Ménière disease'),
    ('X:8', 'owl:deprecated', NULL, 'true'),
    ('X:8', 'oio:consider', 'X:1', NULL),
    ('X:8', 'oio:consider', 'X:2', NULL);
INSERT INTO onto.entailed_edge VALUES
    ('X:1', 'rdfs:subClassOf', 'X:1'),
    ('X:2', 'rdfs:subClassOf', 'X:2'), ('X:2', 'rdfs:subClassOf', 'X:1'),
    ('X:3', 'rdfs:subClassOf', 'X:3'), ('X:3', 'rdfs:subClassOf', 'X:2'),
    ('X:3', 'rdfs:subClassOf', 'X:1'),
    ('X:3', 'RO:0004026', 'UBERON:0002349');
