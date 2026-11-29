-- Read models used by the generic list/get functions. Soft-deleted rows are filtered here.
DO $$
DECLARE v record;
BEGIN
    FOR v IN SELECT table_name FROM information_schema.views WHERE table_schema = current_schema() LOOP
        EXECUTE format('DROP VIEW IF EXISTS %I CASCADE', v.table_name);
    END LOOP;
END $$;

CREATE VIEW v_societies AS
SELECT s.*, s.id AS society_id,
       (SELECT count(*) FROM buildings b WHERE b.society_id = s.id AND b.deleted_at IS NULL) AS building_count,
       (SELECT count(*) FROM flats f WHERE f.society_id = s.id AND f.deleted_at IS NULL) AS flat_count,
       (SELECT count(*) FROM residents r WHERE r.society_id = s.id AND r.deleted_at IS NULL AND r.status = 'active') AS resident_count
  FROM societies s WHERE s.deleted_at IS NULL;

CREATE VIEW v_buildings AS
SELECT b.*,
       (SELECT count(*) FROM flats f WHERE f.building_id = b.id AND f.deleted_at IS NULL) AS flat_count,
       (SELECT count(*) FROM flats f WHERE f.building_id = b.id AND f.deleted_at IS NULL AND f.occupancy_status <> 'vacant') AS occupied_count
  FROM buildings b WHERE b.deleted_at IS NULL;

CREATE VIEW v_flats AS
SELECT f.*, b.name AS building_name, b.wing,
       o.full_name AS owner_name, o.phone AS owner_phone, t.full_name AS tenant_name,
       COALESCE((SELECT sum(m.amount + m.late_fee - m.paid_amount) FROM maintenance_bills m
                  WHERE m.flat_id = f.id AND m.status <> 'cancelled' AND m.deleted_at IS NULL), 0) AS outstanding
  FROM flats f
  JOIN buildings b ON b.id = f.building_id
  LEFT JOIN LATERAL (SELECT r.full_name, r.phone FROM residents r WHERE r.flat_id = f.id AND r.resident_type = 'owner'
        AND r.status = 'active' AND r.deleted_at IS NULL ORDER BY r.is_primary DESC, r.id LIMIT 1) o ON true
  LEFT JOIN LATERAL (SELECT r.full_name FROM residents r WHERE r.flat_id = f.id AND r.resident_type = 'tenant'
        AND r.status = 'active' AND r.deleted_at IS NULL ORDER BY r.is_primary DESC, r.id LIMIT 1) t ON true
 WHERE f.deleted_at IS NULL;

CREATE VIEW v_residents AS
SELECT r.*, f.flat_no, f.building_id, b.name AS building_name, u.status AS login_status
  FROM residents r
  JOIN flats f ON f.id = r.flat_id
  JOIN buildings b ON b.id = f.building_id
  LEFT JOIN users u ON u.id = r.user_id
 WHERE r.deleted_at IS NULL;

CREATE VIEW v_tenant_renewals AS
SELECT v.*, (v.agreement_end_date - current_date) AS days_left
  FROM v_residents v
 WHERE v.resident_type = 'tenant' AND v.status = 'active' AND v.agreement_end_date IS NOT NULL
   AND v.agreement_end_date <= current_date + 90;

CREATE VIEW v_family_members AS
SELECT m.*, f.flat_no FROM family_members m JOIN flats f ON f.id = m.flat_id WHERE m.deleted_at IS NULL;

CREATE VIEW v_shifting AS
SELECT s.*, f.flat_no FROM shifting_requests s JOIN flats f ON f.id = s.flat_id WHERE s.deleted_at IS NULL;

CREATE VIEW v_billing_heads AS SELECT * FROM billing_heads WHERE deleted_at IS NULL;

CREATE VIEW v_flat_charges AS
SELECT c.*, f.flat_no, h.name AS head_name, h.charge_type
  FROM flat_charges c JOIN flats f ON f.id = c.flat_id JOIN billing_heads h ON h.id = c.billing_head_id
 WHERE c.deleted_at IS NULL;

CREATE VIEW v_bill_cycles AS
SELECT c.*, to_char(c.period_month, 'Mon YYYY') AS period_label,
       COALESCE(x.collected, 0) AS collected, COALESCE(x.outstanding, 0) AS outstanding
  FROM bill_cycles c
  LEFT JOIN LATERAL (SELECT sum(paid_amount) AS collected, sum(amount + late_fee - paid_amount) AS outstanding
        FROM maintenance_bills m WHERE m.cycle_id = c.id AND m.status <> 'cancelled') x ON true;

CREATE VIEW v_bills AS
SELECT m.*, f.flat_no, f.building_id, b.name AS building_name, to_char(m.period_month, 'Mon YYYY') AS period_label,
       m.amount + m.late_fee AS total_amount, m.amount + m.late_fee - m.paid_amount AS balance,
       (SELECT r.full_name FROM residents r WHERE r.flat_id = m.flat_id AND r.status = 'active' AND r.deleted_at IS NULL
         ORDER BY r.is_primary DESC, r.id LIMIT 1) AS resident_name
  FROM maintenance_bills m JOIN flats f ON f.id = m.flat_id JOIN buildings b ON b.id = f.building_id
 WHERE m.deleted_at IS NULL;

CREATE VIEW v_payments AS
SELECT p.*, f.flat_no, m.bill_no,
       COALESCE(u.full_name, (SELECT r.full_name FROM residents r WHERE r.flat_id = p.flat_id AND r.status = 'active'
           AND r.deleted_at IS NULL ORDER BY r.is_primary DESC, r.id LIMIT 1)) AS paid_by,
       a.full_name AS approved_by_name, (p.proof_file_id IS NOT NULL) AS has_proof
  FROM payments p
  JOIN flats f ON f.id = p.flat_id
  LEFT JOIN maintenance_bills m ON m.id = p.bill_id
  LEFT JOIN users u ON u.id = p.user_id
  LEFT JOIN users a ON a.id = p.approved_by
 WHERE p.deleted_at IS NULL;

CREATE VIEW v_receipts AS SELECT * FROM v_payments WHERE status = 'success';

CREATE VIEW v_complaints AS
SELECT c.*, f.flat_no, u.full_name AS raised_by_name, s.full_name AS staff_name, s.staff_role,
       (SELECT count(*) FROM complaint_attachments a WHERE a.complaint_id = c.id) AS attachment_count,
       (c.status NOT IN ('resolved','rejected') AND c.due_at < now()) AS is_overdue
  FROM complaints c
  LEFT JOIN flats f ON f.id = c.flat_id
  LEFT JOIN users u ON u.id = c.raised_by
  LEFT JOIN staff s ON s.id = c.assigned_staff_id
 WHERE c.deleted_at IS NULL;

CREATE VIEW v_visitors AS
SELECT v.*, f.flat_no,
       (SELECT r.full_name FROM residents r WHERE r.flat_id = v.flat_id AND r.status = 'active' AND r.deleted_at IS NULL
         ORDER BY r.is_primary DESC, r.id LIMIT 1) AS host_name,
       u.full_name AS created_by_name
  FROM visitors v JOIN flats f ON f.id = v.flat_id LEFT JOIN users u ON u.id = v.created_by
 WHERE v.deleted_at IS NULL;

CREATE VIEW v_visitor_logs AS
SELECT l.*, v.name AS visitor_name, v.visitor_type, v.flat_id, f.flat_no, u.full_name AS by_name
  FROM visitor_logs l JOIN visitors v ON v.id = l.visitor_id JOIN flats f ON f.id = v.flat_id
  LEFT JOIN users u ON u.id = l.by_user;

CREATE VIEW v_helpers AS
SELECT h.id, h.society_id, h.created_by, h.full_name, h.helper_type, h.phone, h.address, h.id_proof_type, h.id_proof_last4,
       h.photo_file_id, h.pass_code, h.status, h.created_at, h.updated_at,
       COALESCE((SELECT array_agg(hf.flat_id) FROM helper_flats hf WHERE hf.helper_id = h.id AND hf.status <> 'revoked'), '{}') AS flat_id_list,
       (SELECT string_agg(f.flat_no, ', ' ORDER BY f.flat_no) FROM helper_flats hf JOIN flats f ON f.id = hf.flat_id
         WHERE hf.helper_id = h.id AND hf.status = 'approved') AS flat_nos,
       EXISTS (SELECT 1 FROM helper_logs l WHERE l.helper_id = h.id AND l.exit_at IS NULL) AS is_inside
  FROM domestic_helpers h WHERE h.deleted_at IS NULL;

CREATE VIEW v_helper_flats AS
SELECT hf.*, h.full_name AS helper_name, h.helper_type, h.phone, f.flat_no
  FROM helper_flats hf JOIN domestic_helpers h ON h.id = hf.helper_id AND h.deleted_at IS NULL JOIN flats f ON f.id = hf.flat_id;

CREATE VIEW v_helper_logs AS
SELECT l.*, h.full_name AS helper_name, h.helper_type, u.full_name AS recorded_by_name,
       COALESCE((SELECT array_agg(hf.flat_id) FROM helper_flats hf WHERE hf.helper_id = h.id AND hf.status = 'approved'), '{}') AS flat_id_list
  FROM helper_logs l JOIN domestic_helpers h ON h.id = l.helper_id LEFT JOIN users u ON u.id = l.recorded_by;

CREATE VIEW v_announcements AS
SELECT a.*, b.name AS building_name, u.full_name AS author_name,
       CASE WHEN a.publish_at > now() THEN 'scheduled'
            WHEN a.expires_at IS NOT NULL AND a.expires_at <= now() THEN 'expired' ELSE 'live' END AS state
  FROM announcements a LEFT JOIN buildings b ON b.id = a.building_id LEFT JOIN users u ON u.id = a.created_by
 WHERE a.deleted_at IS NULL;

CREATE VIEW v_amenities AS SELECT * FROM amenities WHERE deleted_at IS NULL;

CREATE VIEW v_bookings AS
SELECT k.*, a.name AS amenity_name, a.amenity_type, f.flat_no, u.full_name AS booked_by
  FROM amenity_bookings k JOIN amenities a ON a.id = k.amenity_id JOIN flats f ON f.id = k.flat_id JOIN users u ON u.id = k.user_id
 WHERE k.deleted_at IS NULL;

CREATE VIEW v_staff AS
SELECT s.*,
       (SELECT count(*) FROM maintenance_tasks t WHERE t.staff_id = s.id AND t.deleted_at IS NULL AND t.status IN ('pending','in_progress')) AS open_tasks,
       (SELECT count(*) FROM maintenance_tasks t WHERE t.staff_id = s.id AND t.deleted_at IS NULL AND t.status = 'completed') AS done_tasks,
       (SELECT a.status FROM staff_attendance a WHERE a.staff_id = s.id AND a.attendance_date = current_date) AS today_status
  FROM staff s WHERE s.deleted_at IS NULL;

CREATE VIEW v_attendance AS
SELECT a.*, s.full_name AS staff_name, s.staff_role FROM staff_attendance a JOIN staff s ON s.id = a.staff_id;

CREATE VIEW v_tasks AS
SELECT t.*, s.full_name AS staff_name, s.staff_role, c.ticket_no
  FROM maintenance_tasks t JOIN staff s ON s.id = t.staff_id LEFT JOIN complaints c ON c.id = t.complaint_id
 WHERE t.deleted_at IS NULL;

CREATE VIEW v_vendors AS
SELECT v.*, COALESCE((SELECT sum(e.amount) FROM expenses e WHERE e.vendor_id = v.id AND e.status = 'paid' AND e.deleted_at IS NULL), 0) AS total_paid,
       COALESCE((SELECT sum(e.amount) FROM expenses e WHERE e.vendor_id = v.id AND e.status = 'approved' AND e.deleted_at IS NULL), 0) AS amount_due
  FROM vendors v WHERE v.deleted_at IS NULL;

CREATE VIEW v_expense_categories AS
SELECT c.*, COALESCE((SELECT sum(e.amount) FROM expenses e WHERE e.category_id = c.id AND e.status IN ('approved','paid') AND e.deleted_at IS NULL), 0) AS total_spent
  FROM expense_categories c WHERE c.deleted_at IS NULL;

CREATE VIEW v_expenses AS
SELECT e.*, c.name AS category_name, v.name AS vendor_name, u.full_name AS created_by_name, a.full_name AS approved_by_name
  FROM expenses e JOIN expense_categories c ON c.id = e.category_id
  LEFT JOIN vendors v ON v.id = e.vendor_id LEFT JOIN users u ON u.id = e.created_by LEFT JOIN users a ON a.id = e.approved_by
 WHERE e.deleted_at IS NULL;

CREATE VIEW v_incomes AS
SELECT i.*, u.full_name AS created_by_name FROM incomes i LEFT JOIN users u ON u.id = i.created_by WHERE i.deleted_at IS NULL;

CREATE VIEW v_polls AS
SELECT p.*, u.full_name AS author_name, (p.closes_at > now()) AS is_open,
       (SELECT count(*) FROM votes v WHERE v.poll_id = p.id) AS vote_count
  FROM polls p LEFT JOIN users u ON u.id = p.created_by WHERE p.deleted_at IS NULL;

CREATE VIEW v_lost_found AS
SELECT i.*, u.full_name AS reporter_name,
       (SELECT f.flat_no FROM residents r JOIN flats f ON f.id = r.flat_id WHERE r.user_id = i.user_id AND r.society_id = i.society_id
          AND r.status = 'active' AND r.deleted_at IS NULL LIMIT 1) AS flat_no
  FROM lost_found_items i LEFT JOIN users u ON u.id = i.user_id WHERE i.deleted_at IS NULL;

CREATE VIEW v_listings AS
SELECT l.*, u.full_name AS seller_name,
       (SELECT f.flat_no FROM residents r JOIN flats f ON f.id = r.flat_id WHERE r.user_id = l.user_id AND r.society_id = l.society_id
          AND r.status = 'active' AND r.deleted_at IS NULL LIMIT 1) AS flat_no,
       (l.status = 'active' AND l.expires_at >= current_date) AS is_live
  FROM marketplace_listings l LEFT JOIN users u ON u.id = l.user_id WHERE l.deleted_at IS NULL;

CREATE VIEW v_listing_reports AS
SELECT r.*, l.title AS listing_title, l.status AS listing_status, u.full_name AS reporter_name
  FROM listing_reports r JOIN marketplace_listings l ON l.id = r.listing_id JOIN users u ON u.id = r.user_id;

CREATE VIEW v_events AS
SELECT e.*, COALESCE((SELECT sum(r.attendees) FROM event_registrations r WHERE r.event_id = e.id AND r.status <> 'cancelled'), 0) AS registered_count,
       (e.starts_at > now()) AS is_upcoming
  FROM events e WHERE e.deleted_at IS NULL;

CREATE VIEW v_registrations AS
SELECT r.*, e.title AS event_title, e.starts_at, u.full_name AS user_name, u.phone
  FROM event_registrations r JOIN events e ON e.id = r.event_id JOIN users u ON u.id = r.user_id;

CREATE VIEW v_utilities AS
SELECT i.*, b.name AS building_name, u.full_name AS reporter_name
  FROM utility_issues i LEFT JOIN buildings b ON b.id = i.building_id LEFT JOIN users u ON u.id = i.created_by
 WHERE i.deleted_at IS NULL;

CREATE VIEW v_vehicles AS
SELECT v.*, f.flat_no,
       (SELECT r.full_name FROM residents r WHERE r.flat_id = v.flat_id AND r.status = 'active' AND r.deleted_at IS NULL
         ORDER BY r.is_primary DESC, r.id LIMIT 1) AS owner_name,
       (SELECT s.slot_no FROM parking_slots s WHERE s.vehicle_id = v.id AND s.deleted_at IS NULL LIMIT 1) AS slot_no
  FROM vehicles v JOIN flats f ON f.id = v.flat_id WHERE v.deleted_at IS NULL;

CREATE VIEW v_parking AS
SELECT s.*, b.name AS building_name, f.flat_no, v.registration_no, x.name AS visitor_name, x.vehicle_no AS visitor_vehicle_no
  FROM parking_slots s LEFT JOIN buildings b ON b.id = s.building_id LEFT JOIN flats f ON f.id = s.flat_id
  LEFT JOIN vehicles v ON v.id = s.vehicle_id LEFT JOIN visitors x ON x.id = s.visitor_id
 WHERE s.deleted_at IS NULL;

CREATE VIEW v_violations AS
SELECT p.*, u.full_name AS reporter_name FROM parking_violations p LEFT JOIN users u ON u.id = p.reported_by WHERE p.deleted_at IS NULL;

CREATE VIEW v_pets AS
SELECT p.*, f.flat_no,
       (SELECT r.full_name FROM residents r WHERE r.flat_id = p.flat_id AND r.status = 'active' AND r.deleted_at IS NULL
         ORDER BY r.is_primary DESC, r.id LIMIT 1) AS owner_name
  FROM pets p JOIN flats f ON f.id = p.flat_id WHERE p.deleted_at IS NULL;

CREATE VIEW v_documents AS
SELECT d.*, u.full_name AS author_name, x.original_name, x.size_bytes
  FROM documents d JOIN files x ON x.id = d.file_id LEFT JOIN users u ON u.id = d.created_by WHERE d.deleted_at IS NULL;

CREATE VIEW v_emergency_categories AS SELECT * FROM emergency_categories WHERE deleted_at IS NULL;
CREATE VIEW v_emergency_contacts AS SELECT * FROM emergency_contacts WHERE deleted_at IS NULL;

CREATE VIEW v_alerts AS
SELECT a.*, c.name AS category_name, f.flat_no, u.full_name AS raised_by_name, u.phone AS raised_by_phone,
       k.full_name AS acknowledged_by_name, z.full_name AS resolved_by_name
  FROM emergency_alerts a LEFT JOIN emergency_categories c ON c.id = a.category_id LEFT JOIN flats f ON f.id = a.flat_id
  JOIN users u ON u.id = a.raised_by LEFT JOIN users k ON k.id = a.acknowledged_by LEFT JOIN users z ON z.id = a.resolved_by;

CREATE VIEW v_audit AS
SELECT l.*, u.full_name AS user_name, u.role_code
  FROM audit_logs l LEFT JOIN users u ON u.id = l.user_id;
