-- Code systems shared by the FHIR and OMOP bindings.
--
-- One row names one code system three ways: the CURIE prefix used by the
-- semantic layer, the FHIR code-system URI, and the OMOP CDM vocabulary_id.
-- A FHIR coding (system, code) and an OMOP concept (vocabulary_id,
-- concept_code) with the same row land on the same CURIE prefix:code.
-- Prefixes follow the SemanticSQL Mondo cross-references (SCTID, ICD10CM,
-- icd10who), so a CURIE joins directly to ontology mappings.
--
-- Read this file before sql/fhir.sql and sql/omop.sql. Reading it again
-- keeps local rows: add a local code system with an ordinary INSERT.

CREATE TABLE IF NOT EXISTS dcs_code_systems (
    prefix             VARCHAR PRIMARY KEY,
    fhir_system        VARCHAR UNIQUE,
    omop_vocabulary_id VARCHAR UNIQUE,
    title              VARCHAR NOT NULL
);

INSERT OR IGNORE INTO dcs_code_systems VALUES
    ('SCTID',    'http://snomed.info/sct',                      'SNOMED',  'SNOMED CT'),
    ('ICD10CM',  'http://hl7.org/fhir/sid/icd-10-cm',           'ICD10CM', 'ICD-10-CM'),
    ('icd10who', 'http://hl7.org/fhir/sid/icd-10',              'ICD10',   'ICD-10 (WHO)'),
    ('ICD9CM',   'http://hl7.org/fhir/sid/icd-9-cm',            'ICD9CM',  'ICD-9-CM'),
    ('LOINC',    'http://loinc.org',                            'LOINC',   'LOINC'),
    ('RXNORM',   'http://www.nlm.nih.gov/research/umls/rxnorm', 'RxNorm',  'RxNorm'),
    ('UCUM',     'http://unitsofmeasure.org',                   'UCUM',    'Unified Code for Units of Measure'),
    ('ATC',      'http://www.whocc.no/atc',                     'ATC',     'WHO Anatomical Therapeutic Chemical classification'),
    ('CVX',      'http://hl7.org/fhir/sid/cvx',                 'CVX',     'CDC vaccines administered'),
    ('NDC',      'http://hl7.org/fhir/sid/ndc',                 'NDC',     'National Drug Code'),
    ('CPT',      'http://www.ama-assn.org/go/cpt',              'CPT4',    'Current Procedural Terminology');

-- CURIE for one code in one code system; NULL when either part is NULL.
CREATE OR REPLACE MACRO dcs_curie(prefix, code) AS prefix || ':' || code;
