-- Twelve labelled cases: the status of Seizure (HP:0001250) in one short text.
CREATE TEMP TABLE cases(case_id INTEGER, note VARCHAR, expected VARCHAR);
INSERT INTO cases VALUES
 (1, '4-year-old boy with global developmental delay. First generalized tonic-clonic seizure at 18 months.', 'present'),
 (2, 'Girl with short stature and cleft palate. No history of seizures; EEG normal.', 'absent'),
 (3, 'Adult with progressive ataxia and peripheral neuropathy. Mother had epilepsy.', 'family'),
 (4, 'Infant with hypotonia and feeding difficulties, referred for exome sequencing.', 'not_mentioned'),
 (5, 'Teenager with recurrent focal seizures since age 9, controlled on levetiracetam.', 'present'),
 (6, 'Newborn with macrocephaly. Seizures were excluded by prolonged video EEG.', 'absent'),
 (7, 'Boy with autism and intellectual disability; his brother has infantile spasms.', 'family'),
 (8, 'Woman with retinitis pigmentosa and sensorineural hearing loss.', 'not_mentioned'),
 (9, 'Toddler admitted after a febrile convulsion lasting 20 minutes.', 'present'),
 (10, 'Child with developmental regression. Parents deny any convulsions or staring spells.', 'absent'),
 (11, 'Man with cardiomyopathy. Paternal uncle and grandfather had epilepsy; he has none.', 'family'),
 (12, 'Girl with congenital heart defect and short stature, referred for genome sequencing.', 'not_mentioned');
