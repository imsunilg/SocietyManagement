-- Entity registry (drives the generic CRUD functions) and default role permissions.

CREATE OR REPLACE FUNCTION fn_reg(
    p_entity text, p_label text, p_table text, p_view text, p_search text, p_filter text,
    p_writable text, p_required text, p_date text, p_sort text, p_dir text,
    p_owner text, p_flat text, p_soft boolean)
RETURNS void LANGUAGE sql AS $$
    INSERT INTO entity_registry VALUES (p_entity, p_label, p_table, p_view,
        string_to_array(p_search, ','), string_to_array(p_filter, ','),
        string_to_array(p_writable, ','), string_to_array(p_required, ','),
        p_date, p_sort, p_dir, p_owner, p_flat, p_soft)
    ON CONFLICT (entity) DO UPDATE SET label = excluded.label, table_name = excluded.table_name,
        view_name = excluded.view_name, search_cols = excluded.search_cols, filter_cols = excluded.filter_cols,
        writable_cols = excluded.writable_cols, required_cols = excluded.required_cols, date_col = excluded.date_col,
        default_sort = excluded.default_sort, default_dir = excluded.default_dir, owner_col = excluded.owner_col,
        flat_col = excluded.flat_col, soft_delete = excluded.soft_delete;
$$;

-- p_rights is any combination of v c e d. Existing rows are kept so administrator changes survive restarts.
CREATE OR REPLACE FUNCTION fn_perm(
    p_entity text, p_role text, p_rights text, p_view text DEFAULT 'society', p_write text DEFAULT 'society',
    p_locked text DEFAULT '', p_hidden text DEFAULT '')
RETURNS void LANGUAGE sql AS $$
    INSERT INTO role_permissions VALUES (p_role, p_entity,
        position('v' IN p_rights) > 0, position('c' IN p_rights) > 0,
        position('e' IN p_rights) > 0, position('d' IN p_rights) > 0,
        p_view, p_write, string_to_array(p_locked, ','), string_to_array(p_hidden, ','))
    ON CONFLICT (role_code, entity) DO NOTHING;
$$;

SELECT fn_reg('societies','Societies','societies','v_societies','name,code,city','is_active,city',
 'name,code,registration_no,address,city,state,pincode,contact_email,contact_phone,late_fee_type,late_fee_value,grace_days,approval_threshold,is_active',
 'name,code',NULL,'name','asc',NULL,NULL,true);
SELECT fn_reg('buildings','Buildings','buildings','v_buildings','name,wing','wing','name,wing,floors,description','name',NULL,'name','asc',NULL,NULL,true);
SELECT fn_reg('flats','Flats','flats','v_flats','flat_no,owner_name,tenant_name,building_name','building_id,occupancy_status,flat_type',
 'building_id,flat_no,floor,flat_type,area_sqft,occupancy_status,maintenance_amount,notes','building_id,flat_no',NULL,'flat_no','asc',NULL,'id',true);
SELECT fn_reg('residents','Residents','residents','v_residents','full_name,email,phone,flat_no','flat_id,building_id,resident_type,status',
 'flat_id,full_name,email,phone,resident_type,is_primary,move_in_date,move_out_date,agreement_end_date,status','flat_id,full_name,resident_type','move_in_date','flat_no','asc',NULL,'flat_id',true);
SELECT fn_reg('tenant_renewals','Tenant renewals','residents','v_tenant_renewals','full_name,flat_no','building_id',
 'agreement_end_date','agreement_end_date','agreement_end_date','agreement_end_date','asc',NULL,'flat_id',true);
SELECT fn_reg('family_members','Family members','family_members','v_family_members','full_name,relation,flat_no','flat_id',
 'flat_id,full_name,relation,age,phone','flat_id,full_name,relation',NULL,'full_name','asc',NULL,'flat_id',true);
SELECT fn_reg('shifting','Move in and out','shifting_requests','v_shifting','contact_name,flat_no,vehicle_no','flat_id,move_type,status',
 'flat_id,move_type,move_date,contact_name,contact_phone,vehicle_no,notes,status','flat_id,move_type,move_date,contact_name','move_date','move_date','desc','created_by','flat_id',true);
SELECT fn_reg('billing_heads','Billing heads','billing_heads','v_billing_heads','name','charge_type,is_active','name,charge_type,amount,is_active','name,charge_type',NULL,'name','asc',NULL,NULL,true);
SELECT fn_reg('flat_charges','Flat charges','flat_charges','v_flat_charges','flat_no,head_name','flat_id,billing_head_id','flat_id,billing_head_id,amount','flat_id,billing_head_id,amount',NULL,'flat_no','asc',NULL,'flat_id',true);
SELECT fn_reg('bill_cycles','Bill cycles','bill_cycles','v_bill_cycles','period_label','','','','period_month','period_month','desc',NULL,NULL,false);
SELECT fn_reg('bills','Bills','maintenance_bills','v_bills','bill_no,flat_no,resident_name','flat_id,building_id,status,cycle_id','','','period_month','period_month','desc',NULL,'flat_id',true);
SELECT fn_reg('payments','Payments','payments','v_payments','flat_no,paid_by,reference_no,receipt_no','flat_id,status,method,has_proof','','','paid_at','paid_at','desc','user_id','flat_id',true);
SELECT fn_reg('receipts','Receipts','payments','v_receipts','flat_no,paid_by,receipt_no,reference_no','flat_id,method','','','paid_at','paid_at','desc','user_id','flat_id',true);
SELECT fn_reg('complaints','Complaints','complaints','v_complaints','ticket_no,title,flat_no,raised_by_name','flat_id,status,category,priority,assigned_staff_id,is_overdue',
 'flat_id,category,title,description,priority','category,title,description','created_at','created_at','desc','raised_by','flat_id',true);
SELECT fn_reg('staff','Staff','staff','v_staff','full_name,phone,staff_role','staff_role,status',
 'full_name,staff_role,phone,email,shift_start,shift_end,work_days,salary,join_date,status','full_name,staff_role,phone',NULL,'full_name','asc',NULL,NULL,true);
SELECT fn_reg('attendance','Staff attendance','staff_attendance','v_attendance','staff_name','staff_id,status,attendance_date',
 'staff_id,attendance_date,status,check_in,check_out,notes','staff_id,attendance_date,status','attendance_date','attendance_date','desc','marked_by',NULL,false);
SELECT fn_reg('tasks','Maintenance tasks','maintenance_tasks','v_tasks','title,staff_name,ticket_no','staff_id,status,priority',
 'staff_id,complaint_id,title,description,priority,scheduled_date,due_date,status','staff_id,title','due_date','created_at','desc',NULL,NULL,true);
SELECT fn_reg('vendors','Vendors','vendors','v_vendors','name,service_type,contact_person,phone','status',
 'name,service_type,contact_person,phone,email,gstin,contract_end_date,status','name,service_type',NULL,'name','asc',NULL,NULL,true);
SELECT fn_reg('expense_categories','Expense categories','expense_categories','v_expense_categories','name','','name','name',NULL,'name','asc',NULL,NULL,true);
SELECT fn_reg('expenses','Expenses','expenses','v_expenses','title,vendor_name,category_name','category_id,vendor_id,status,requires_committee',
 'category_id,vendor_id,title,description,amount,expense_date,receipt_file_id','category_id,title,amount,expense_date','expense_date','expense_date','desc','created_by',NULL,true);
SELECT fn_reg('incomes','Income','incomes','v_incomes','source,reference,description','category',
 'source,category,amount,income_date,reference,description','source,category,amount,income_date','income_date','income_date','desc','created_by',NULL,true);
SELECT fn_reg('visitors','Visitors','visitors','v_visitors','name,phone,vehicle_no,pass_code,flat_no,company','flat_id,status,visitor_type',
 'flat_id,name,phone,purpose,visitor_type,company,vehicle_no,photo_file_id,expected_at,valid_until','flat_id,name,purpose','created_at','created_at','desc','created_by','flat_id',true);
SELECT fn_reg('visitor_logs','Visitor logs','visitor_logs','v_visitor_logs','visitor_name,flat_no','flat_id,action,visitor_type','','','logged_at','logged_at','desc',NULL,'flat_id',false);
SELECT fn_reg('helpers','Domestic help','domestic_helpers','v_helpers','full_name,phone,flat_nos,pass_code','helper_type,status,is_inside',
 'full_name,helper_type,phone,address,id_proof_type,id_proof_enc,id_proof_last4,photo_file_id,status','full_name,helper_type,phone',NULL,'full_name','asc','created_by',NULL,true);
SELECT fn_reg('helper_flats','Helper access','helper_flats','v_helper_flats','helper_name,flat_no','flat_id,helper_id,status','','',NULL,'created_at','desc',NULL,'flat_id',false);
SELECT fn_reg('helper_logs','Helper entry history','helper_logs','v_helper_logs','helper_name','helper_id','','','entry_at','entry_at','desc',NULL,NULL,false);
SELECT fn_reg('announcements','Announcements','announcements','v_announcements','title,body','building_id,category,priority,state',
 'building_id,title,body,category,priority,publish_at,expires_at','title,body,category','publish_at','publish_at','desc','created_by',NULL,true);
SELECT fn_reg('amenities','Amenities','amenities','v_amenities','name,location','amenity_type,is_active',
 'name,amenity_type,description,location,capacity,is_exclusive,open_time,close_time,slot_minutes,fee_per_slot,requires_approval,max_advance_days,cancel_before_hours,max_bookings_per_month,is_active',
 'name,amenity_type',NULL,'name','asc',NULL,NULL,true);
SELECT fn_reg('bookings','Amenity bookings','amenity_bookings','v_bookings','amenity_name,flat_no,booked_by','amenity_id,flat_id,status','','','booking_date','booking_date','desc','user_id','flat_id',true);
SELECT fn_reg('polls','Polls','polls','v_polls','title,description','audience,is_open','','',NULL,'closes_at','desc','created_by',NULL,true);
SELECT fn_reg('lost_found','Lost and found','lost_found_items','v_lost_found','title,description,location','item_type,status',
 'item_type,title,description,location,event_date,photo_file_id,status','item_type,title,description','event_date','created_at','desc','user_id',NULL,true);
SELECT fn_reg('listings','Marketplace','marketplace_listings','v_listings','title,description,category,seller_name','listing_type,status,category,is_live,user_id',
 'title,description,listing_type,price,category,image_file_id,status,expires_at','title,description,listing_type',NULL,'created_at','desc','user_id',NULL,true);
SELECT fn_reg('listing_reports','Listing reports','listing_reports','v_listing_reports','listing_title,reason,reporter_name','listing_id','','',NULL,'created_at','desc',NULL,NULL,false);
SELECT fn_reg('events','Events','events','v_events','title,description,location','status,is_upcoming',
 'title,description,location,starts_at,ends_at,capacity,registration_deadline,image_file_id,status','title,location,starts_at','starts_at','starts_at','desc','created_by',NULL,true);
SELECT fn_reg('registrations','Event registrations','event_registrations','v_registrations','event_title,user_name','event_id,status','','',NULL,'created_at','desc','user_id',NULL,false);
SELECT fn_reg('utilities','Water and electricity','utility_issues','v_utilities','title,description,building_name','building_id,utility,issue_type,status',
 'building_id,utility,issue_type,title,description,starts_at,ends_at,status','utility,issue_type,title','starts_at','starts_at','desc','created_by',NULL,true);
SELECT fn_reg('vehicles','Vehicles','vehicles','v_vehicles','registration_no,make_model,flat_no,owner_name','flat_id,vehicle_type',
 'flat_id,registration_no,vehicle_type,make_model,color','flat_id,registration_no,vehicle_type',NULL,'registration_no','asc','user_id','flat_id',true);
SELECT fn_reg('parking','Parking slots','parking_slots','v_parking','slot_no,flat_no,registration_no','building_id,slot_type,vehicle_type,status,flat_id',
 'building_id,slot_no,slot_type,vehicle_type,status,flat_id,vehicle_id,visitor_id','slot_no,slot_type,vehicle_type',NULL,'slot_no','asc',NULL,'flat_id',true);
SELECT fn_reg('violations','Parking violations','parking_violations','v_violations','vehicle_no,location','status',
 'vehicle_no,location,description,photo_file_id,status,resolution','vehicle_no,location','created_at','created_at','desc','reported_by',NULL,true);
SELECT fn_reg('pets','Pets','pets','v_pets','name,pet_type,breed,flat_no','flat_id,pet_type,vaccinated',
 'flat_id,name,pet_type,breed,vaccinated,vaccination_due,photo_file_id,notes','flat_id,name,pet_type',NULL,'name','asc','user_id','flat_id',true);
SELECT fn_reg('documents','Documents','documents','v_documents','title,description,original_name','category,visibility',
 'title,category,description,file_id,visibility','title,category,file_id','created_at','created_at','desc','created_by',NULL,true);
SELECT fn_reg('emergency_categories','Emergency categories','emergency_categories','v_emergency_categories','name','is_active','name,description,is_active','name',NULL,'name','asc',NULL,NULL,true);
SELECT fn_reg('emergency_contacts','Emergency contacts','emergency_contacts','v_emergency_contacts','name,contact_role,phone','','name,contact_role,phone,sort_order','name,contact_role,phone',NULL,'sort_order','asc',NULL,NULL,true);
SELECT fn_reg('alerts','SOS alerts','emergency_alerts','v_alerts','flat_no,raised_by_name,message,category_name','status,category_id','','','created_at','created_at','desc','raised_by','flat_id',false);
SELECT fn_reg('audit','Audit history','audit_logs','v_audit','user_name,entity,action','entity,action','','','created_at','created_at','desc',NULL,NULL,false);

-- ------------------------------------------------------------ permissions
-- administrators: full control, except records that only change through workflow functions
SELECT fn_perm(e.entity, 'admin', CASE
         WHEN e.entity IN ('bill_cycles','bills','payments','receipts','visitor_logs','helper_flats','helper_logs','bookings','alerts','audit','listing_reports','registrations') THEN 'v'
         WHEN e.entity = 'polls' THEN 'vd'
         WHEN e.entity = 'tenant_renewals' THEN 've'
         ELSE 'vced' END)
  FROM entity_registry e;

SELECT fn_perm(x, 'committee', 'v') FROM unnest(ARRAY['societies','buildings','flats','residents','tenant_renewals','billing_heads','flat_charges',
  'bill_cycles','bills','payments','receipts','staff','attendance','tasks','vendors','expense_categories','expenses','incomes','visitor_logs',
  'helper_flats','helper_logs','announcements','amenities','bookings','listing_reports','registrations','parking','emergency_categories','emergency_contacts','alerts']) x;
SELECT fn_perm('family_members','committee','vced','society','flat');
SELECT fn_perm('shifting','committee','vcd','society','flat','status');
SELECT fn_perm('complaints','committee','vced','society','flat');
SELECT fn_perm('visitors','committee','vced','society','flat','','otp');
SELECT fn_perm('helpers','committee','vced','society','own','status');
SELECT fn_perm('polls','committee','vd','society','own');
SELECT fn_perm('lost_found','committee','vced','society','own');
SELECT fn_perm('listings','committee','vced','society','own');
SELECT fn_perm('events','committee','vce');
SELECT fn_perm('utilities','committee','vc','society','own','status');
SELECT fn_perm('vehicles','committee','vced','society','flat');
SELECT fn_perm('pets','committee','vced','society','flat');
SELECT fn_perm('violations','committee','vcd','society','own','status,resolution');
SELECT fn_perm('documents','committee','vc','society','own');

SELECT fn_perm(x, 'resident', 'v') FROM unnest(ARRAY['societies','buildings','announcements','amenities','polls','events','documents',
  'emergency_categories','emergency_contacts','helper_logs']) x;
SELECT fn_perm(x, 'resident', 'v', 'flat') FROM unnest(ARRAY['flats','residents','bills','payments','receipts','visitor_logs','helper_flats','bookings','parking']) x;
SELECT fn_perm('family_members','resident','vced','flat','flat');
SELECT fn_perm('shifting','resident','vcd','flat','flat','status');
SELECT fn_perm('complaints','resident','vced','flat','flat');
SELECT fn_perm('visitors','resident','vced','flat','flat');
SELECT fn_perm('helpers','resident','vced','society','own','status');
SELECT fn_perm('lost_found','resident','vced','society','own');
SELECT fn_perm('listings','resident','vced','society','own');
SELECT fn_perm('registrations','resident','v','own');
SELECT fn_perm('alerts','resident','v','own');
SELECT fn_perm('utilities','resident','vc','society','own','status');
SELECT fn_perm('vehicles','resident','vced','flat','flat');
SELECT fn_perm('pets','resident','vced','flat','flat');
SELECT fn_perm('violations','resident','vcd','own','own','status,resolution');

SELECT fn_perm(x, 'security', 'v') FROM unnest(ARRAY['societies','buildings','vehicles','visitor_logs','helper_flats','helper_logs','announcements',
  'documents','emergency_categories','emergency_contacts','alerts','amenities','events']) x;
SELECT fn_perm('flats','security','v','society','society','','outstanding,maintenance_amount,notes,owner_phone,area_sqft');
SELECT fn_perm('residents','security','v','society','society','','email,phone,agreement_end_date');
SELECT fn_perm('family_members','security','v','society','society','','phone');
SELECT fn_perm('staff','security','v','society','society','','salary,email');
SELECT fn_perm('attendance','security','vce');
SELECT fn_perm('shifting','security','vce','society','society');
SELECT fn_perm('visitors','security','vce','society','society','','otp');
SELECT fn_perm('helpers','security','vce','society','society','status','id_proof_last4,address');
SELECT fn_perm('parking','security','ve','society','society','building_id,slot_no,slot_type,vehicle_type,flat_id,vehicle_id');
SELECT fn_perm('violations','security','vce');
SELECT fn_perm('lost_found','security','vce','society','own');
SELECT fn_perm('utilities','security','vc','society','own','status');
