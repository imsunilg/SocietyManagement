-- Runs on every start (idempotent): migration bookkeeping used by the runner.
CREATE TABLE IF NOT EXISTS schema_migrations (
    name        text PRIMARY KEY,
    checksum    text NOT NULL,
    applied_at  timestamptz NOT NULL DEFAULT now()
);

CREATE OR REPLACE FUNCTION fn_migration_checksum(p_name text) RETURNS jsonb
LANGUAGE sql STABLE AS $$
    SELECT to_jsonb((SELECT checksum FROM schema_migrations WHERE name = p_name));
$$;

CREATE OR REPLACE FUNCTION fn_migration_record(p_name text, p_checksum text) RETURNS jsonb
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO schema_migrations(name, checksum) VALUES (p_name, p_checksum)
    ON CONFLICT (name) DO UPDATE SET checksum = excluded.checksum, applied_at = now();
    RETURN 'true'::jsonb;
END $$;
