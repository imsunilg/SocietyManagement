-- Used when the database is copied to another computer: row counts to verify the copy and the uploaded
-- files that have to travel with it.
CREATE OR REPLACE FUNCTION fn_snapshot_info() RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE
    v_table  text;
    v_count  bigint;
    v_counts jsonb := '{}';
BEGIN
    FOR v_table IN
        SELECT table_name::text FROM information_schema.tables
         WHERE table_schema = current_schema() AND table_type = 'BASE TABLE'
         ORDER BY table_name
    LOOP
        EXECUTE format('SELECT count(*) FROM %I.%I', current_schema(), v_table) INTO v_count;
        v_counts := v_counts || jsonb_build_object(v_table, v_count);
    END LOOP;

    RETURN jsonb_build_object(
        'tables', v_counts,
        'files', (SELECT coalesce(jsonb_agg(path ORDER BY path), '[]') FROM files WHERE storage = 'local'));
END $$;
