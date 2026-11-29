-- Generic, permission-aware CRUD. Table and column names come only from entity_registry (quoted with %I),
-- values are bound through jsonb_populate_record or quoted with %L.
-- Dynamic query parameters: $1 society, $2 user, $3 flat ids, $4 building ids, $5 is super admin.

CREATE OR REPLACE FUNCTION fn_permission(p_role text, p_entity text, p_action text)
RETURNS role_permissions LANGUAGE plpgsql STABLE AS $$
DECLARE p role_permissions;
BEGIN
    SELECT * INTO p FROM role_permissions WHERE role_code = p_role AND entity = p_entity;
    IF NOT FOUND OR NOT (CASE p_action WHEN 'view' THEN p.can_view WHEN 'create' THEN p.can_create
                                       WHEN 'edit' THEN p.can_edit ELSE p.can_delete END) THEN
        RAISE EXCEPTION 'You do not have permission to % these records.', p_action USING ERRCODE = 'SC403';
    END IF;
    RETURN p;
END $$;

CREATE OR REPLACE FUNCTION fn_registry(p_entity text) RETURNS entity_registry
LANGUAGE plpgsql STABLE AS $$
DECLARE r entity_registry;
BEGIN
    SELECT * INTO r FROM entity_registry WHERE entity = p_entity;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Unknown resource.' USING ERRCODE = 'SC404';
    END IF;
    RETURN r;
END $$;

CREATE OR REPLACE FUNCTION fn_scope_sql(p_scope text, p_owner text, p_flat text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE p_scope
        WHEN 'society' THEN 'true'
        WHEN 'flat' THEN CASE WHEN p_flat IS NULL THEN 'false' ELSE format('v.%I = ANY ($3)', p_flat) END
        WHEN 'own' THEN CASE WHEN p_owner IS NULL THEN 'false' ELSE format('v.%I = $2', p_owner) END
        ELSE '(' || CASE WHEN p_flat IS NULL THEN 'false' ELSE format('v.%I = ANY ($3)', p_flat) END
             || ' OR ' || CASE WHEN p_owner IS NULL THEN 'false' ELSE format('v.%I = $2', p_owner) END || ')'
    END;
$$;

-- Role specific visibility rules that go beyond society / flat / owner scope.
CREATE OR REPLACE FUNCTION fn_extra_filter(p_entity text, p_role text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE
        WHEN p_entity = 'announcements' AND p_role = 'resident' THEN
            'v.state = ''live'' AND (v.building_id IS NULL OR v.building_id = ANY ($4))'
        WHEN p_entity = 'announcements' AND p_role = 'security' THEN 'v.state = ''live'''
        WHEN p_entity = 'documents' AND p_role IN ('resident','security') THEN 'v.visibility = ''all'''
        WHEN p_entity = 'documents' AND p_role = 'committee' THEN 'v.visibility IN (''all'',''committee'')'
        WHEN p_entity = 'amenities' AND p_role IN ('resident','security') THEN 'v.is_active'
        WHEN p_entity = 'polls' AND p_role = 'resident' THEN
            '(v.audience = ''all'' OR (v.audience = ''owners'' AND EXISTS (SELECT 1 FROM residents r WHERE r.user_id = $2 AND r.society_id = $1 AND r.resident_type = ''owner'' AND r.status = ''active'' AND r.deleted_at IS NULL)))'
        WHEN p_entity = 'helpers' AND p_role = 'resident' THEN '(v.flat_id_list && $3 OR v.created_by = $2)'
        WHEN p_entity = 'helper_logs' AND p_role = 'resident' THEN 'v.flat_id_list && $3'
        WHEN p_entity = 'listings' AND p_role <> 'admin' THEN '(v.is_live OR v.user_id = $2)'
        ELSE 'true'
    END;
$$;

-- Per-viewer fields merged into each row.
CREATE OR REPLACE FUNCTION fn_row_extra(p_entity text, p_row jsonb, p_uid bigint) RETURNS jsonb
LANGUAGE plpgsql STABLE AS $$
DECLARE
    v_id bigint := (p_row->>'id')::bigint;
    v_open boolean;
BEGIN
    IF p_entity = 'polls' THEN
        v_open := (p_row->>'is_open')::boolean;
        -- results stay hidden until voting closes
        RETURN jsonb_build_object(
            'my_option_id', (SELECT option_id FROM votes WHERE poll_id = v_id AND user_id = p_uid),
            'options', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', o.id, 'label', o.label,
                            'votes', CASE WHEN v_open THEN NULL ELSE (SELECT count(*) FROM votes x WHERE x.option_id = o.id) END)
                            ORDER BY o.position, o.id), '[]') FROM poll_options o WHERE o.poll_id = v_id));
    ELSIF p_entity = 'events' THEN
        RETURN COALESCE((SELECT jsonb_build_object('my_status', status, 'my_attendees', attendees)
                           FROM event_registrations WHERE event_id = v_id AND user_id = p_uid), '{}');
    END IF;
    RETURN '{}';
END $$;

CREATE OR REPLACE FUNCTION fn_crud_where(p_reg entity_registry, p_perm role_permissions) RETURNS text
LANGUAGE sql STABLE AS $$
    SELECT CASE WHEN p_reg.entity = 'societies'
                THEN '($5 OR v.id IN (SELECT us.society_id FROM user_societies us WHERE us.user_id = $2))'
                ELSE 'v.society_id = $1' END
        || ' AND ' || fn_scope_sql(p_perm.view_scope, p_reg.owner_col, p_reg.flat_col)
        || ' AND ' || fn_extra_filter(p_reg.entity, p_perm.role_code);
$$;

CREATE OR REPLACE FUNCTION fn_crud_list(p_ctx jsonb, p_entity text, p_params jsonb DEFAULT '{}')
RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE
    a record;
    reg entity_registry;
    perm role_permissions;
    v_where text;
    v_cols text[];
    f record;
    v_search text := NULLIF(trim(p_params->>'search'), '');
    v_sort text := NULLIF(p_params->>'sort', '');
    v_dir text;
    v_page int := GREATEST(COALESCE((p_params->>'page')::int, 1), 1);
    v_size int := LEAST(GREATEST(COALESCE((p_params->>'page_size')::int, 20), 1), 500);
    v_part text;
    v_result jsonb;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    reg := fn_registry(p_entity);
    perm := fn_permission(a.role, p_entity, 'view');
    IF p_entity <> 'societies' THEN PERFORM fn_require_society(a.sid); END IF;

    SELECT array_agg(column_name::text) INTO v_cols FROM information_schema.columns
     WHERE table_schema = current_schema() AND table_name = reg.view_name;

    v_where := fn_crud_where(reg, perm);

    FOR f IN SELECT key, value FROM jsonb_each_text(COALESCE(p_params->'filters', '{}')) LOOP
        IF f.key = ANY (reg.filter_cols) AND f.key = ANY (v_cols) AND COALESCE(f.value, '') <> '' THEN
            v_where := v_where || format(' AND v.%I::text = ANY (string_to_array(%L, '',''))', f.key, f.value);
        END IF;
    END LOOP;

    IF v_search IS NOT NULL AND cardinality(reg.search_cols) > 0 THEN
        v_search := '%' || replace(replace(replace(v_search, '\', '\\'), '%', '\%'), '_', '\_') || '%';
        SELECT string_agg(format('v.%I::text ILIKE %L', c, v_search), ' OR ') INTO v_part
          FROM unnest(reg.search_cols) c WHERE c = ANY (v_cols) AND NOT (c = ANY (perm.hidden_cols));
        IF v_part IS NOT NULL THEN v_where := v_where || ' AND (' || v_part || ')'; END IF;
    END IF;

    IF reg.date_col IS NOT NULL THEN
        IF NULLIF(p_params->>'date_from', '') IS NOT NULL THEN
            v_where := v_where || format(' AND v.%I >= %L::date', reg.date_col, p_params->>'date_from');
        END IF;
        IF NULLIF(p_params->>'date_to', '') IS NOT NULL THEN
            v_where := v_where || format(' AND v.%I < %L::date + 1', reg.date_col, p_params->>'date_to');
        END IF;
    END IF;

    IF v_sort IS NULL THEN
        v_sort := reg.default_sort; v_dir := reg.default_dir;
    ELSE
        v_dir := CASE WHEN left(v_sort, 1) = '-' THEN 'desc' ELSE 'asc' END;
        v_sort := ltrim(v_sort, '-');
        IF NOT (v_sort = ANY (v_cols)) OR v_sort = ANY (perm.hidden_cols) THEN
            v_sort := reg.default_sort; v_dir := reg.default_dir;
        END IF;
    END IF;

    EXECUTE format(
        'WITH f AS (SELECT v.*, (%s) AS _writable FROM %I v WHERE %s),
              p AS (SELECT f.*, row_number() OVER (ORDER BY f.%I %s NULLS LAST, f.id DESC) AS _rn FROM f
                     ORDER BY _rn LIMIT %s OFFSET %s)
         SELECT jsonb_build_object(
            ''total'', (SELECT count(*) FROM f),
            ''items'', COALESCE((SELECT jsonb_agg((to_jsonb(p) - ''_rn'' - $6) || fn_row_extra(%L, to_jsonb(p), $2) ORDER BY p._rn) FROM p), ''[]''::jsonb))',
        fn_scope_sql(perm.write_scope, reg.owner_col, reg.flat_col), reg.view_name, v_where,
        v_sort, v_dir, v_size, (v_page - 1) * v_size, p_entity)
      INTO v_result
     USING a.sid, a.uid, a.flat_ids, a.building_ids, a.is_super, perm.hidden_cols;

    RETURN v_result || jsonb_build_object('page', v_page, 'page_size', v_size);
END $$;

CREATE OR REPLACE FUNCTION fn_crud_get(p_ctx jsonb, p_entity text, p_id bigint)
RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE
    a record;
    reg entity_registry;
    perm role_permissions;
    v_result jsonb;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    reg := fn_registry(p_entity);
    perm := fn_permission(a.role, p_entity, 'view');
    EXECUTE format('SELECT (to_jsonb(x) - $6) || fn_row_extra(%L, to_jsonb(x), $2)
                      FROM (SELECT v.*, (%s) AS _writable FROM %I v WHERE %s AND v.id = $7) x',
                   p_entity, fn_scope_sql(perm.write_scope, reg.owner_col, reg.flat_col), reg.view_name, fn_crud_where(reg, perm))
       INTO v_result
      USING a.sid, a.uid, a.flat_ids, a.building_ids, a.is_super, perm.hidden_cols, p_id;
    IF v_result IS NULL THEN
        RAISE EXCEPTION 'Record not found.' USING ERRCODE = 'SC404';
    END IF;
    RETURN v_result;
END $$;

-- Business rules that restrict editing or deleting depending on the record state.
CREATE OR REPLACE FUNCTION fn_write_guard(p_entity text, p_role text, p_super boolean, p_row jsonb, p_action text)
RETURNS void LANGUAGE plpgsql STABLE AS $$
DECLARE
    v_id bigint := (p_row->>'id')::bigint;
    v_status text := p_row->>'status';
    v_msg text;
BEGIN
    IF p_entity = 'complaints' AND p_role <> 'admin' AND v_status <> 'submitted' THEN
        v_msg := 'This complaint is already being handled and can no longer be changed.';
    ELSIF p_entity = 'expenses' AND v_status NOT IN ('pending','rejected') THEN
        v_msg := 'Approved or paid expenses cannot be changed.';
    ELSIF p_entity = 'visitors' AND p_role <> 'admin' AND v_status NOT IN ('pending','pre_approved','approved') THEN
        v_msg := 'This visitor record can no longer be changed.';
    ELSIF p_entity = 'listings' AND p_role <> 'admin' AND v_status = 'removed' THEN
        v_msg := 'This listing was removed by a moderator.';
    ELSIF p_entity = 'shifting' AND p_role <> 'admin' AND p_action = 'delete' AND v_status <> 'requested' THEN
        v_msg := 'Only new requests can be cancelled.';
    ELSIF p_action = 'delete' THEN
        IF p_entity = 'societies' AND NOT p_super THEN
            v_msg := 'Only the super administrator can delete a society.';
        ELSIF p_entity = 'buildings' AND EXISTS (SELECT 1 FROM flats WHERE building_id = v_id AND deleted_at IS NULL) THEN
            v_msg := 'Remove the flats in this building first.';
        ELSIF p_entity = 'flats' AND EXISTS (SELECT 1 FROM residents WHERE flat_id = v_id AND status = 'active' AND deleted_at IS NULL) THEN
            v_msg := 'This flat still has active residents.';
        ELSIF p_entity = 'flats' AND EXISTS (SELECT 1 FROM maintenance_bills WHERE flat_id = v_id AND status NOT IN ('paid','cancelled')) THEN
            v_msg := 'This flat has unpaid bills.';
        ELSIF p_entity = 'amenities' AND EXISTS (SELECT 1 FROM amenity_bookings WHERE amenity_id = v_id AND status IN ('pending','approved') AND booking_date >= current_date) THEN
            v_msg := 'This amenity has upcoming bookings. Cancel them or mark the amenity inactive.';
        ELSIF p_entity = 'expense_categories' AND EXISTS (SELECT 1 FROM expenses WHERE category_id = v_id AND deleted_at IS NULL) THEN
            v_msg := 'This category is used by existing expenses.';
        ELSIF p_entity = 'staff' AND EXISTS (SELECT 1 FROM maintenance_tasks WHERE staff_id = v_id AND status IN ('pending','in_progress') AND deleted_at IS NULL) THEN
            v_msg := 'Reassign the open tasks of this staff member first.';
        END IF;
    END IF;
    IF v_msg IS NOT NULL THEN
        RAISE EXCEPTION '%', v_msg USING ERRCODE = 'SC409';
    END IF;
END $$;

CREATE OR REPLACE FUNCTION fn_crud_clean(p_reg entity_registry, p_perm role_permissions, p_data jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE AS $$
    SELECT COALESCE(jsonb_object_agg(key, value), '{}') FROM jsonb_each(p_data)
     WHERE key = ANY (p_reg.writable_cols) AND NOT (key = ANY (p_perm.locked_cols));
$$;

CREATE OR REPLACE FUNCTION fn_crud_create(p_ctx jsonb, p_entity text, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
    a record;
    reg entity_registry;
    perm role_permissions;
    d jsonb;
    c text;
    v_cols text;
    v_vals text;
    v_id bigint;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    reg := fn_registry(p_entity);
    perm := fn_permission(a.role, p_entity, 'create');
    IF p_entity <> 'societies' THEN PERFORM fn_require_society(a.sid); END IF;

    d := jsonb_strip_nulls(fn_crud_clean(reg, perm, p_data));

    IF reg.flat_col IS NOT NULL AND reg.flat_col <> 'id' AND perm.write_scope IN ('flat','flat_or_own') THEN
        IF NOT d ? reg.flat_col AND cardinality(a.flat_ids) > 0 THEN
            d := d || jsonb_build_object(reg.flat_col, a.flat_ids[1]);
        END IF;
        IF NOT d ? reg.flat_col OR NOT ((d->>reg.flat_col)::bigint = ANY (a.flat_ids)) THEN
            RAISE EXCEPTION 'You can only add records for your own flat.' USING ERRCODE = 'SC403';
        END IF;
    END IF;

    FOREACH c IN ARRAY reg.required_cols LOOP
        IF NOT d ? c OR trim(d->>c) = '' THEN
            RAISE EXCEPTION '% is required.', initcap(replace(replace(c, '_id', ''), '_', ' ')) USING ERRCODE = 'SC400';
        END IF;
    END LOOP;

    IF reg.owner_col IS NOT NULL THEN d := d || jsonb_build_object(reg.owner_col, a.uid); END IF;
    IF p_entity <> 'societies' THEN
        PERFORM fn_check_refs(reg.table_name, d, a.sid, a.uid, a.role);
        d := d || jsonb_build_object('society_id', a.sid);
    END IF;

    SELECT string_agg(quote_ident(key), ','), string_agg('r.' || quote_ident(key), ',')
      INTO v_cols, v_vals FROM jsonb_object_keys(d) key;
    EXECUTE format('INSERT INTO %I (%s) SELECT %s FROM jsonb_populate_record(NULL::%I, $1) r RETURNING id',
                   reg.table_name, v_cols, v_vals, reg.table_name)
       INTO v_id USING d;

    IF p_entity = 'societies' THEN
        INSERT INTO user_societies (user_id, society_id) VALUES (a.uid, v_id) ON CONFLICT DO NOTHING;
        a.sid := v_id;
    END IF;
    PERFORM fn_audit(p_ctx, a.sid, 'create', p_entity, v_id, d);
    BEGIN
        RETURN fn_crud_get(p_ctx || jsonb_build_object('sid', a.sid), p_entity, v_id);
    EXCEPTION WHEN SQLSTATE 'SC404' OR SQLSTATE 'SC403' THEN
        RETURN jsonb_build_object('id', v_id);  -- created, but outside the caller's view
    END;
END $$;

CREATE OR REPLACE FUNCTION fn_crud_find(p_reg entity_registry, p_perm role_permissions, p_ctx jsonb, p_id bigint)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
    a record;
    v_row jsonb;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    EXECUTE format('SELECT to_jsonb(v) FROM %I v WHERE v.id = $7 AND %s AND %s %s FOR UPDATE',
            p_reg.table_name,
            CASE WHEN p_reg.entity = 'societies'
                 THEN '($5 OR v.id IN (SELECT us.society_id FROM user_societies us WHERE us.user_id = $2))'
                 ELSE 'v.society_id = $1' END,
            fn_scope_sql(p_perm.write_scope, p_reg.owner_col, p_reg.flat_col),
            CASE WHEN p_reg.soft_delete THEN 'AND v.deleted_at IS NULL' ELSE '' END)
       INTO v_row USING a.sid, a.uid, a.flat_ids, a.building_ids, a.is_super, NULL::text[], p_id;
    IF v_row IS NULL THEN
        RAISE EXCEPTION 'Record not found, or you cannot change it.' USING ERRCODE = 'SC404';
    END IF;
    RETURN v_row;
END $$;

CREATE OR REPLACE FUNCTION fn_crud_update(p_ctx jsonb, p_entity text, p_id bigint, p_data jsonb)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
    a record;
    reg entity_registry;
    perm role_permissions;
    d jsonb;
    c text;
    v_row jsonb;
    v_set text;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    reg := fn_registry(p_entity);
    perm := fn_permission(a.role, p_entity, 'edit');
    v_row := fn_crud_find(reg, perm, p_ctx, p_id);
    PERFORM fn_write_guard(p_entity, a.role, a.is_super, v_row, 'edit');

    d := fn_crud_clean(reg, perm, p_data);
    IF d = '{}' THEN
        RAISE EXCEPTION 'Nothing to update.' USING ERRCODE = 'SC400';
    END IF;
    FOREACH c IN ARRAY reg.required_cols LOOP
        IF d ? c AND COALESCE(trim(d->>c), '') = '' THEN
            RAISE EXCEPTION '% is required.', initcap(replace(replace(c, '_id', ''), '_', ' ')) USING ERRCODE = 'SC400';
        END IF;
    END LOOP;
    IF reg.flat_col IS NOT NULL AND reg.flat_col <> 'id' AND perm.write_scope IN ('flat','flat_or_own')
       AND d ? reg.flat_col AND NOT COALESCE((d->>reg.flat_col)::bigint = ANY (a.flat_ids), false) THEN
        RAISE EXCEPTION 'You can only use your own flat.' USING ERRCODE = 'SC403';
    END IF;
    IF p_entity <> 'societies' THEN
        PERFORM fn_check_refs(reg.table_name, d, a.sid, a.uid, a.role);
    END IF;

    SELECT string_agg(format('%1$I = r.%1$I', key), ',') INTO v_set FROM jsonb_object_keys(d) key;
    EXECUTE format('UPDATE %I t SET %s FROM jsonb_populate_record(NULL::%I, $1) r WHERE t.id = $2',
                   reg.table_name, v_set, reg.table_name)
      USING d, p_id;

    PERFORM fn_audit(p_ctx, CASE WHEN p_entity = 'societies' THEN p_id ELSE a.sid END, 'update', p_entity, p_id, d);
    BEGIN
        RETURN fn_crud_get(p_ctx, p_entity, p_id);
    EXCEPTION WHEN SQLSTATE 'SC404' THEN
        RETURN jsonb_build_object('id', p_id);  -- the change moved it out of the caller's view
    END;
END $$;

CREATE OR REPLACE FUNCTION fn_crud_delete(p_ctx jsonb, p_entity text, p_id bigint)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
    a record;
    reg entity_registry;
    perm role_permissions;
    v_row jsonb;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    reg := fn_registry(p_entity);
    perm := fn_permission(a.role, p_entity, 'delete');
    v_row := fn_crud_find(reg, perm, p_ctx, p_id);
    PERFORM fn_write_guard(p_entity, a.role, a.is_super, v_row, 'delete');

    IF reg.soft_delete THEN
        EXECUTE format('UPDATE %I SET deleted_at = now() WHERE id = $1', reg.table_name) USING p_id;
    ELSE
        EXECUTE format('DELETE FROM %I WHERE id = $1', reg.table_name) USING p_id;
    END IF;
    PERFORM fn_audit(p_ctx, CASE WHEN p_entity = 'societies' THEN p_id ELSE a.sid END, 'delete', p_entity, p_id, v_row);
    RETURN jsonb_build_object('deleted', true);
END $$;

CREATE OR REPLACE FUNCTION fn_permissions_matrix(p_ctx jsonb) RETURNS jsonb
LANGUAGE plpgsql STABLE AS $$
DECLARE a record;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin');
    RETURN (SELECT jsonb_agg(jsonb_build_object('role', p.role_code, 'entity', p.entity, 'label', r.label,
                'can_view', p.can_view, 'can_create', p.can_create, 'can_edit', p.can_edit, 'can_delete', p.can_delete,
                'view_scope', p.view_scope) ORDER BY r.label, p.role_code)
              FROM role_permissions p JOIN entity_registry r ON r.entity = p.entity);
END $$;

CREATE OR REPLACE FUNCTION fn_permission_update(p_ctx jsonb, p_role text, p_entity text, p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE a record;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    IF NOT a.is_super THEN
        RAISE EXCEPTION 'Only the super administrator can change role permissions.' USING ERRCODE = 'SC403';
    END IF;
    IF p_role = 'admin' THEN
        RAISE EXCEPTION 'Administrator permissions are fixed.' USING ERRCODE = 'SC409';
    END IF;
    UPDATE role_permissions SET
        can_view   = COALESCE((p_data->>'can_view')::boolean, can_view),
        can_create = COALESCE((p_data->>'can_create')::boolean, can_create),
        can_edit   = COALESCE((p_data->>'can_edit')::boolean, can_edit),
        can_delete = COALESCE((p_data->>'can_delete')::boolean, can_delete)
     WHERE role_code = p_role AND entity = p_entity;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Permission not found.' USING ERRCODE = 'SC404';
    END IF;
    PERFORM fn_audit(p_ctx, a.sid, 'update', 'role_permissions', NULL, p_data || jsonb_build_object('role', p_role, 'resource', p_entity));
    RETURN 'true'::jsonb;
END $$;
