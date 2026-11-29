-- Automatic behaviour: timestamps, generated numbers, notifications.

CREATE OR REPLACE FUNCTION trg_touch() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN NEW.updated_at := now(); RETURN NEW; END $$;

DO $$
DECLARE t record;
BEGIN
    -- base tables only: views also expose updated_at and exist when this script is applied again
    FOR t IN SELECT c.table_name FROM information_schema.columns c
               JOIN information_schema.tables x ON x.table_schema = c.table_schema AND x.table_name = c.table_name
              WHERE c.table_schema = current_schema() AND c.column_name = 'updated_at' AND x.table_type = 'BASE TABLE'
    LOOP
        EXECUTE format('DROP TRIGGER IF EXISTS touch ON %I', t.table_name);
        EXECUTE format('CREATE TRIGGER touch BEFORE UPDATE ON %I FOR EACH ROW EXECUTE FUNCTION trg_touch()', t.table_name);
    END LOOP;
END $$;

-- default society setup ------------------------------------------------------
CREATE OR REPLACE FUNCTION trg_society_ai() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO expense_categories (society_id, name)
    SELECT NEW.id, c FROM unnest(ARRAY['Security','Housekeeping','Electricity','Water','Lift maintenance','Repairs','Salaries','Events','Miscellaneous']) c;
    INSERT INTO emergency_categories (society_id, name, description)
    VALUES (NEW.id,'Medical','Medical emergency'), (NEW.id,'Fire','Fire or smoke'),
           (NEW.id,'Security','Intruder or threat'), (NEW.id,'Lift','Person stuck in lift'),
           (NEW.id,'Other','Any other emergency');
    INSERT INTO emergency_contacts (society_id, name, contact_role, phone, sort_order)
    VALUES (NEW.id,'National emergency','Police, fire, ambulance','112',1),
           (NEW.id,'Ambulance','Medical','108',2), (NEW.id,'Fire brigade','Fire','101',3);
    INSERT INTO billing_heads (society_id, name, charge_type, amount)
    VALUES (NEW.id,'Maintenance charges','fixed',3000), (NEW.id,'Sinking fund','fixed',300),
           (NEW.id,'Water charges','variable',0);
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS society_ai ON societies;
CREATE TRIGGER society_ai AFTER INSERT ON societies FOR EACH ROW EXECUTE FUNCTION trg_society_ai();

-- occupancy follows residents ------------------------------------------------
CREATE OR REPLACE FUNCTION fn_sync_occupancy(p_flat bigint) RETURNS void LANGUAGE sql AS $$
    UPDATE flats f SET occupancy_status = CASE
        WHEN EXISTS (SELECT 1 FROM residents r WHERE r.flat_id = f.id AND r.deleted_at IS NULL AND r.status = 'active' AND r.resident_type = 'tenant') THEN 'rented'
        WHEN EXISTS (SELECT 1 FROM residents r WHERE r.flat_id = f.id AND r.deleted_at IS NULL AND r.status = 'active') THEN 'owner_occupied'
        ELSE 'vacant' END
     WHERE f.id = p_flat;
$$;

CREATE OR REPLACE FUNCTION trg_resident_au() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    PERFORM fn_sync_occupancy(NEW.flat_id);
    IF TG_OP = 'UPDATE' AND OLD.flat_id <> NEW.flat_id THEN
        PERFORM fn_sync_occupancy(OLD.flat_id);
    END IF;
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS resident_au ON residents;
CREATE TRIGGER resident_au AFTER INSERT OR UPDATE ON residents FOR EACH ROW EXECUTE FUNCTION trg_resident_au();

CREATE OR REPLACE FUNCTION trg_resident_bu() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.status = 'moved_out' AND NEW.move_out_date IS NULL THEN NEW.move_out_date := current_date; END IF;
    IF NEW.status = 'active' AND NEW.move_in_date IS NULL THEN NEW.move_in_date := current_date; END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS resident_bu ON residents;
CREATE TRIGGER resident_bu BEFORE INSERT OR UPDATE ON residents FOR EACH ROW EXECUTE FUNCTION trg_resident_bu();

-- complaints -----------------------------------------------------------------
CREATE OR REPLACE FUNCTION trg_complaint_bi() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.ticket_no IS NULL THEN
        NEW.ticket_no := 'SC-' || lpad(fn_next_number(NEW.society_id, 'ticket')::text, 4, '0');
    END IF;
    IF NEW.due_at IS NULL THEN
        NEW.due_at := NEW.created_at + CASE NEW.priority WHEN 'urgent' THEN interval '1 day'
                         WHEN 'high' THEN interval '2 days' WHEN 'medium' THEN interval '5 days' ELSE interval '10 days' END;
    END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS complaint_bi ON complaints;
CREATE TRIGGER complaint_bi BEFORE INSERT ON complaints FOR EACH ROW EXECUTE FUNCTION trg_complaint_bi();

CREATE OR REPLACE FUNCTION trg_complaint_ai() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO complaint_updates (society_id, complaint_id, user_id, status, comment, created_at)
    VALUES (NEW.society_id, NEW.id, NEW.raised_by, 'submitted', 'Complaint raised', NEW.created_at);
    PERFORM fn_notify(NEW.society_id, fn_role_users(NEW.society_id, 'admin'),
        'New complaint ' || NEW.ticket_no, NEW.title, 'complaint', '/complaints/' || NEW.id);
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS complaint_ai ON complaints;
CREATE TRIGGER complaint_ai AFTER INSERT ON complaints FOR EACH ROW EXECUTE FUNCTION trg_complaint_ai();

-- visitors -------------------------------------------------------------------
CREATE OR REPLACE FUNCTION trg_visitor_bi() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE v_role text;
BEGIN
    IF NEW.pass_code IS NULL THEN NEW.pass_code := 'VP' || fn_random_code(10); END IF;
    IF NEW.otp IS NULL THEN NEW.otp := fn_random_otp(); END IF;
    SELECT role_code INTO v_role FROM users WHERE id = NEW.created_by;
    -- a resident (or a committee member inviting to their own flat) pre-approves their guest
    IF NEW.status = 'pending' AND (v_role = 'resident'
        OR (v_role = 'committee' AND NEW.created_by = ANY (fn_flat_users(NEW.flat_id)))) THEN
        NEW.status := 'pre_approved';
    END IF;
    IF NEW.valid_until IS NULL THEN
        NEW.valid_until := COALESCE(NEW.expected_at, now()) + interval '24 hours';
    END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS visitor_bi ON visitors;
CREATE TRIGGER visitor_bi BEFORE INSERT ON visitors FOR EACH ROW EXECUTE FUNCTION trg_visitor_bi();

CREATE OR REPLACE FUNCTION trg_visitor_ai() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO visitor_logs (society_id, visitor_id, action, by_user, logged_at)
    VALUES (NEW.society_id, NEW.id, CASE NEW.status WHEN 'pre_approved' THEN 'pre_approved' ELSE 'registered' END, NEW.created_by, NEW.created_at);
    IF NEW.status = 'pending' THEN
        PERFORM fn_notify(NEW.society_id, fn_flat_users(NEW.flat_id),
            'Visitor at the gate', NEW.name || ' (' || NEW.purpose || ') is waiting for your approval.', 'visitor', '/visitors');
    END IF;
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS visitor_ai ON visitors;
CREATE TRIGGER visitor_ai AFTER INSERT ON visitors FOR EACH ROW EXECUTE FUNCTION trg_visitor_ai();

-- domestic helpers -----------------------------------------------------------
CREATE OR REPLACE FUNCTION trg_helper_bi() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.pass_code IS NULL THEN NEW.pass_code := 'DH' || fn_random_code(10); END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS helper_bi ON domestic_helpers;
CREATE TRIGGER helper_bi BEFORE INSERT ON domestic_helpers FOR EACH ROW EXECUTE FUNCTION trg_helper_bi();

CREATE OR REPLACE FUNCTION trg_helper_ai() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE v_role text; f bigint;
BEGIN
    SELECT role_code INTO v_role FROM users WHERE id = NEW.created_by;
    IF v_role IN ('resident','committee') THEN
        FOR f IN SELECT r.flat_id FROM residents r WHERE r.user_id = NEW.created_by AND r.society_id = NEW.society_id
                  AND r.status = 'active' AND r.deleted_at IS NULL
        LOOP
            INSERT INTO helper_flats (society_id, helper_id, flat_id, status, approved_by, approved_at)
            VALUES (NEW.society_id, NEW.id, f, 'approved', NEW.created_by, now()) ON CONFLICT DO NOTHING;
        END LOOP;
    END IF;
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS helper_ai ON domestic_helpers;
CREATE TRIGGER helper_ai AFTER INSERT ON domestic_helpers FOR EACH ROW EXECUTE FUNCTION trg_helper_ai();

-- announcements: notify when published (immediately here, or later by fn_jobs_run) ----
CREATE OR REPLACE FUNCTION trg_announcement_bw() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.notified_at IS NULL AND NEW.publish_at <= now() AND NEW.deleted_at IS NULL THEN
        NEW.notified_at := now();
        PERFORM fn_notify(NEW.society_id, fn_audience_users(NEW.society_id, NEW.building_id),
            CASE WHEN NEW.category = 'emergency' THEN 'EMERGENCY: ' ELSE '' END || NEW.title,
            NEW.body, CASE WHEN NEW.category = 'emergency' THEN 'emergency' ELSE 'announcement' END, '/notices');
    END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS announcement_bw ON announcements;
CREATE TRIGGER announcement_bw BEFORE INSERT OR UPDATE ON announcements FOR EACH ROW EXECUTE FUNCTION trg_announcement_bw();

-- expenses -------------------------------------------------------------------
CREATE OR REPLACE FUNCTION trg_expense_bw() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.status = 'pending' THEN
        SELECT NEW.amount >= s.approval_threshold INTO NEW.requires_committee FROM societies s WHERE s.id = NEW.society_id;
    END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS expense_bw ON expenses;
CREATE TRIGGER expense_bw BEFORE INSERT OR UPDATE ON expenses FOR EACH ROW EXECUTE FUNCTION trg_expense_bw();

CREATE OR REPLACE FUNCTION trg_expense_ai() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.status = 'pending' THEN
        PERFORM fn_notify(NEW.society_id,
            CASE WHEN NEW.requires_committee THEN fn_role_users(NEW.society_id, 'committee','admin') ELSE fn_role_users(NEW.society_id, 'admin') END,
            'Expense awaiting approval', NEW.title || ' - Rs ' || NEW.amount, 'expense', '/expenses');
    END IF;
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS expense_ai ON expenses;
CREATE TRIGGER expense_ai AFTER INSERT ON expenses FOR EACH ROW EXECUTE FUNCTION trg_expense_ai();

-- maintenance tasks ----------------------------------------------------------
CREATE OR REPLACE FUNCTION trg_task_bw() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.status = 'completed' THEN NEW.completed_at := COALESCE(NEW.completed_at, now());
    ELSE NEW.completed_at := NULL; END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS task_bw ON maintenance_tasks;
CREATE TRIGGER task_bw BEFORE INSERT OR UPDATE ON maintenance_tasks FOR EACH ROW EXECUTE FUNCTION trg_task_bw();

-- events, utilities, violations, shifting -------------------------------------
CREATE OR REPLACE FUNCTION trg_event_ai() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.starts_at > now() THEN
        PERFORM fn_notify(NEW.society_id, fn_audience_users(NEW.society_id, NULL), 'New event: ' || NEW.title,
            to_char(NEW.starts_at, 'DD Mon, HH12:MI AM') || ' at ' || NEW.location, 'event', '/events');
    END IF;
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS event_ai ON events;
CREATE TRIGGER event_ai AFTER INSERT ON events FOR EACH ROW EXECUTE FUNCTION trg_event_ai();

CREATE OR REPLACE FUNCTION trg_utility_ai() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE v_role text;
BEGIN
    SELECT role_code INTO v_role FROM users WHERE id = NEW.created_by;
    IF v_role = 'admin' THEN
        PERFORM fn_notify(NEW.society_id, fn_audience_users(NEW.society_id, NEW.building_id),
            initcap(NEW.utility) || ' update: ' || NEW.title, COALESCE(NEW.description, NEW.title), 'utility', '/utilities');
    ELSE
        PERFORM fn_notify(NEW.society_id, fn_role_users(NEW.society_id, 'admin'),
            'Utility issue reported', NEW.title, 'utility', '/utilities');
    END IF;
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS utility_ai ON utility_issues;
CREATE TRIGGER utility_ai AFTER INSERT ON utility_issues FOR EACH ROW EXECUTE FUNCTION trg_utility_ai();

CREATE OR REPLACE FUNCTION trg_violation_ai() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    PERFORM fn_notify(NEW.society_id, fn_role_users(NEW.society_id, 'admin','security'),
        'Unauthorised parking reported', NEW.vehicle_no || ' at ' || NEW.location, 'parking', '/parking');
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS violation_ai ON parking_violations;
CREATE TRIGGER violation_ai AFTER INSERT ON parking_violations FOR EACH ROW EXECUTE FUNCTION trg_violation_ai();

CREATE OR REPLACE FUNCTION trg_shifting_ai() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    PERFORM fn_notify(NEW.society_id, fn_role_users(NEW.society_id, 'admin','security'),
        'Shifting request', replace(NEW.move_type,'_',' ') || ' on ' || to_char(NEW.move_date,'DD Mon') || ' - ' || NEW.contact_name, 'shifting', '/r/shifting');
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS shifting_ai ON shifting_requests;
CREATE TRIGGER shifting_ai AFTER INSERT ON shifting_requests FOR EACH ROW EXECUTE FUNCTION trg_shifting_ai();

-- parking slot status follows allocation --------------------------------------
CREATE OR REPLACE FUNCTION trg_slot_bw() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.vehicle_id IS NOT NULL OR NEW.visitor_id IS NOT NULL THEN
        NEW.status := 'occupied';
        NEW.allocated_at := COALESCE(NEW.allocated_at, now());
        IF NEW.vehicle_id IS NOT NULL THEN
            SELECT flat_id INTO NEW.flat_id FROM vehicles WHERE id = NEW.vehicle_id;
        END IF;
    ELSIF NEW.flat_id IS NOT NULL AND NEW.status IN ('available','occupied') THEN
        NEW.status := 'reserved';
    ELSIF NEW.flat_id IS NULL AND NEW.status IN ('occupied','reserved') THEN
        NEW.status := 'available';
        NEW.allocated_at := NULL;
    END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS slot_bw ON parking_slots;
CREATE TRIGGER slot_bw BEFORE INSERT OR UPDATE ON parking_slots FOR EACH ROW EXECUTE FUNCTION trg_slot_bw();

-- a deleted vehicle frees its slot
CREATE OR REPLACE FUNCTION trg_vehicle_au() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.deleted_at IS NOT NULL AND OLD.deleted_at IS NULL THEN
        UPDATE parking_slots SET vehicle_id = NULL, flat_id = NULL WHERE vehicle_id = NEW.id;
    END IF;
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS vehicle_au ON vehicles;
CREATE TRIGGER vehicle_au AFTER UPDATE ON vehicles FOR EACH ROW EXECUTE FUNCTION trg_vehicle_au();
