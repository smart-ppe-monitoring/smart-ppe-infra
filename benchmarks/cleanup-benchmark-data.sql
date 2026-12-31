-- Safely remove ONLY synthetic k6 benchmark records from ppe_incident_db.
-- Never truncates or touches real development data.

\set ON_ERROR_STOP on

WITH target_incidents AS (
  SELECT id
  FROM incidents
  WHERE description LIKE '[benchmark-k6:%'
),
deleted_outbox AS (
  DELETE FROM outbox_events
  WHERE aggregate_id IN (SELECT id::text FROM target_incidents)
     OR payload::text LIKE '%benchmark-k6-%'
  RETURNING id
),
deleted_evidences AS (
  DELETE FROM evidences
  WHERE incident_id IN (SELECT id FROM target_incidents)
     OR storage_key LIKE '%benchmark-k6-%'
  RETURNING id
),
deleted_incidents AS (
  DELETE FROM incidents
  WHERE id IN (SELECT id FROM target_incidents)
  RETURNING id
)
SELECT
  (SELECT count(*) FROM deleted_incidents) AS deleted_incidents,
  (SELECT count(*) FROM deleted_evidences) AS deleted_evidences,
  (SELECT count(*) FROM deleted_outbox) AS deleted_outbox;

SELECT count(*) AS remaining_benchmark_incidents
FROM incidents
WHERE description LIKE '[benchmark-k6:%';
