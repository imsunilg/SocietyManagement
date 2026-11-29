-- SocietyConnect base tables. Applied once, inside schema "SocietyConnectMaster".

-- ---------------------------------------------------------------- identity
CREATE TABLE roles (
    code         text PRIMARY KEY,
    name         text NOT NULL,
    description  text
);

CREATE TABLE users (
    id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    role_code       text NOT NULL REFERENCES roles(code),
    full_name       text NOT NULL,
    email           text NOT NULL,
    phone           text,
    password_hash   text NOT NULL,
    is_super        boolean NOT NULL DEFAULT false,
    status          text NOT NULL DEFAULT 'active' CHECK (status IN ('active','pending','disabled')),
    failed_attempts int NOT NULL DEFAULT 0,
    locked_until    timestamptz,
    last_login_at   timestamptz,
    created_at      timestamptz NOT NULL DEFAULT now(),
    updated_at      timestamptz NOT NULL DEFAULT now(),
    deleted_at      timestamptz
);
CREATE UNIQUE INDEX ux_users_email ON users (lower(email)) WHERE deleted_at IS NULL;

CREATE TABLE societies (
    id                  bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name                text NOT NULL,
    code                text NOT NULL,
    registration_no     text,
    address             text,
    city                text,
    state               text,
    pincode             text,
    contact_email       text,
    contact_phone       text,
    late_fee_type       text NOT NULL DEFAULT 'flat' CHECK (late_fee_type IN ('none','flat','percent')),
    late_fee_value      numeric(10,2) NOT NULL DEFAULT 100 CHECK (late_fee_value >= 0),
    grace_days          int NOT NULL DEFAULT 0 CHECK (grace_days >= 0),
    approval_threshold  numeric(12,2) NOT NULL DEFAULT 10000 CHECK (approval_threshold >= 0),
    is_active           boolean NOT NULL DEFAULT true,
    created_at          timestamptz NOT NULL DEFAULT now(),
    updated_at          timestamptz NOT NULL DEFAULT now(),
    deleted_at          timestamptz
);
CREATE UNIQUE INDEX ux_societies_code ON societies (upper(code)) WHERE deleted_at IS NULL;

CREATE TABLE user_societies (
    user_id     bigint NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    society_id  bigint NOT NULL REFERENCES societies(id) ON DELETE CASCADE,
    PRIMARY KEY (user_id, society_id)
);

CREATE TABLE refresh_tokens (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id     bigint NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    token_hash  text NOT NULL UNIQUE,
    expires_at  timestamptz NOT NULL,
    revoked_at  timestamptz,
    created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ix_refresh_user ON refresh_tokens(user_id);

CREATE TABLE role_permissions (
    role_code     text NOT NULL REFERENCES roles(code),
    entity        text NOT NULL,
    can_view      boolean NOT NULL DEFAULT false,
    can_create    boolean NOT NULL DEFAULT false,
    can_edit      boolean NOT NULL DEFAULT false,
    can_delete    boolean NOT NULL DEFAULT false,
    view_scope    text NOT NULL DEFAULT 'society' CHECK (view_scope IN ('society','flat','own','flat_or_own')),
    write_scope   text NOT NULL DEFAULT 'society' CHECK (write_scope IN ('society','flat','own','flat_or_own')),
    locked_cols   text[] NOT NULL DEFAULT '{}',
    hidden_cols   text[] NOT NULL DEFAULT '{}',
    PRIMARY KEY (role_code, entity)
);

CREATE TABLE entity_registry (
    entity         text PRIMARY KEY,
    label          text NOT NULL,
    table_name     text NOT NULL,
    view_name      text NOT NULL,
    search_cols    text[] NOT NULL DEFAULT '{}',
    filter_cols    text[] NOT NULL DEFAULT '{}',
    writable_cols  text[] NOT NULL DEFAULT '{}',
    required_cols  text[] NOT NULL DEFAULT '{}',
    date_col       text,
    default_sort   text NOT NULL DEFAULT 'id',
    default_dir    text NOT NULL DEFAULT 'desc',
    owner_col      text,
    flat_col       text,
    soft_delete    boolean NOT NULL DEFAULT true
);

CREATE TABLE audit_logs (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id  bigint REFERENCES societies(id),
    user_id     bigint REFERENCES users(id),
    action      text NOT NULL,
    entity      text NOT NULL,
    entity_id   bigint,
    details     jsonb,
    ip          text,
    created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ix_audit_society ON audit_logs(society_id, created_at DESC);

CREATE TABLE counters (
    society_id  bigint NOT NULL REFERENCES societies(id) ON DELETE CASCADE,
    key         text NOT NULL,
    value       bigint NOT NULL DEFAULT 0,
    PRIMARY KEY (society_id, key)
);

CREATE TABLE files (
    id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id     bigint NOT NULL REFERENCES societies(id),
    uploaded_by    bigint NOT NULL REFERENCES users(id),
    storage        text NOT NULL DEFAULT 'local' CHECK (storage IN ('local','cloudinary')),
    path           text NOT NULL,
    original_name  text NOT NULL,
    mime           text NOT NULL,
    size_bytes     bigint NOT NULL CHECK (size_bytes >= 0),
    created_at     timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------- property
CREATE TABLE buildings (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id   bigint NOT NULL REFERENCES societies(id),
    name         text NOT NULL,
    wing         text,
    floors       int NOT NULL DEFAULT 1 CHECK (floors BETWEEN 0 AND 200),
    description  text,
    created_at   timestamptz NOT NULL DEFAULT now(),
    updated_at   timestamptz NOT NULL DEFAULT now(),
    deleted_at   timestamptz
);
CREATE UNIQUE INDEX ux_buildings_name ON buildings (society_id, lower(name)) WHERE deleted_at IS NULL;

CREATE TABLE flats (
    id                  bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id          bigint NOT NULL REFERENCES societies(id),
    building_id         bigint NOT NULL REFERENCES buildings(id),
    flat_no             text NOT NULL,
    floor               int NOT NULL DEFAULT 0,
    flat_type           text NOT NULL DEFAULT '2BHK',
    area_sqft           numeric(8,2) CHECK (area_sqft >= 0),
    occupancy_status    text NOT NULL DEFAULT 'vacant' CHECK (occupancy_status IN ('owner_occupied','rented','vacant')),
    maintenance_amount  numeric(10,2) CHECK (maintenance_amount >= 0),
    notes               text,
    created_at          timestamptz NOT NULL DEFAULT now(),
    updated_at          timestamptz NOT NULL DEFAULT now(),
    deleted_at          timestamptz
);
CREATE UNIQUE INDEX ux_flats_no ON flats (society_id, upper(flat_no)) WHERE deleted_at IS NULL;
CREATE INDEX ix_flats_building ON flats(building_id);

CREATE TABLE residents (
    id                  bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id          bigint NOT NULL REFERENCES societies(id),
    flat_id             bigint NOT NULL REFERENCES flats(id),
    user_id             bigint REFERENCES users(id),
    full_name           text NOT NULL,
    email               text,
    phone               text,
    resident_type       text NOT NULL DEFAULT 'owner' CHECK (resident_type IN ('owner','tenant')),
    is_primary          boolean NOT NULL DEFAULT false,
    move_in_date        date,
    move_out_date       date,
    agreement_end_date  date,
    status              text NOT NULL DEFAULT 'active' CHECK (status IN ('active','pending','moved_out')),
    created_at          timestamptz NOT NULL DEFAULT now(),
    updated_at          timestamptz NOT NULL DEFAULT now(),
    deleted_at          timestamptz,
    CHECK (move_out_date IS NULL OR move_in_date IS NULL OR move_out_date >= move_in_date)
);
CREATE INDEX ix_residents_flat ON residents(flat_id);
CREATE INDEX ix_residents_user ON residents(user_id);

CREATE TABLE family_members (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id  bigint NOT NULL REFERENCES societies(id),
    flat_id     bigint NOT NULL REFERENCES flats(id),
    full_name   text NOT NULL,
    relation    text NOT NULL,
    age         int CHECK (age BETWEEN 0 AND 130),
    phone       text,
    created_at  timestamptz NOT NULL DEFAULT now(),
    updated_at  timestamptz NOT NULL DEFAULT now(),
    deleted_at  timestamptz
);
CREATE INDEX ix_family_flat ON family_members(flat_id);

CREATE TABLE shifting_requests (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id    bigint NOT NULL REFERENCES societies(id),
    flat_id       bigint NOT NULL REFERENCES flats(id),
    created_by    bigint REFERENCES users(id),
    move_type     text NOT NULL CHECK (move_type IN ('move_in','move_out')),
    move_date     date NOT NULL,
    contact_name  text NOT NULL,
    contact_phone text,
    vehicle_no    text,
    notes         text,
    status        text NOT NULL DEFAULT 'requested' CHECK (status IN ('requested','approved','completed','rejected')),
    created_at    timestamptz NOT NULL DEFAULT now(),
    updated_at    timestamptz NOT NULL DEFAULT now(),
    deleted_at    timestamptz
);

-- ---------------------------------------------------------------- billing
CREATE TABLE billing_heads (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id   bigint NOT NULL REFERENCES societies(id),
    name         text NOT NULL,
    charge_type  text NOT NULL DEFAULT 'fixed' CHECK (charge_type IN ('fixed','per_sqft','variable')),
    amount       numeric(10,2) NOT NULL DEFAULT 0 CHECK (amount >= 0),
    is_active    boolean NOT NULL DEFAULT true,
    created_at   timestamptz NOT NULL DEFAULT now(),
    updated_at   timestamptz NOT NULL DEFAULT now(),
    deleted_at   timestamptz
);
CREATE UNIQUE INDEX ux_billing_heads ON billing_heads (society_id, lower(name)) WHERE deleted_at IS NULL;

CREATE TABLE flat_charges (
    id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id       bigint NOT NULL REFERENCES societies(id),
    flat_id          bigint NOT NULL REFERENCES flats(id),
    billing_head_id  bigint NOT NULL REFERENCES billing_heads(id),
    amount           numeric(10,2) NOT NULL CHECK (amount >= 0),
    created_at       timestamptz NOT NULL DEFAULT now(),
    updated_at       timestamptz NOT NULL DEFAULT now(),
    deleted_at       timestamptz
);
CREATE UNIQUE INDEX ux_flat_charges ON flat_charges (flat_id, billing_head_id) WHERE deleted_at IS NULL;

CREATE TABLE bill_cycles (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id    bigint NOT NULL REFERENCES societies(id),
    period_month  date NOT NULL,
    due_date      date NOT NULL,
    bills_count   int NOT NULL DEFAULT 0,
    total_amount  numeric(14,2) NOT NULL DEFAULT 0,
    generated_by  bigint REFERENCES users(id),
    created_at    timestamptz NOT NULL DEFAULT now(),
    updated_at    timestamptz NOT NULL DEFAULT now(),
    UNIQUE (society_id, period_month)
);

CREATE TABLE maintenance_bills (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id    bigint NOT NULL REFERENCES societies(id),
    flat_id       bigint NOT NULL REFERENCES flats(id),
    cycle_id      bigint NOT NULL REFERENCES bill_cycles(id),
    bill_no       text NOT NULL,
    period_month  date NOT NULL,
    due_date      date NOT NULL,
    amount        numeric(12,2) NOT NULL CHECK (amount >= 0),
    late_fee      numeric(12,2) NOT NULL DEFAULT 0 CHECK (late_fee >= 0),
    paid_amount   numeric(12,2) NOT NULL DEFAULT 0 CHECK (paid_amount >= 0),
    status        text NOT NULL DEFAULT 'pending'
                  CHECK (status IN ('pending','paid','overdue','partially_paid','cancelled')),
    last_reminder_at timestamptz,
    created_at    timestamptz NOT NULL DEFAULT now(),
    updated_at    timestamptz NOT NULL DEFAULT now(),
    deleted_at    timestamptz,
    UNIQUE (society_id, bill_no),
    CHECK (paid_amount <= amount + late_fee)
);
CREATE UNIQUE INDEX ux_bills_flat_month ON maintenance_bills (flat_id, period_month) WHERE status <> 'cancelled';
CREATE INDEX ix_bills_society_status ON maintenance_bills(society_id, status);

CREATE TABLE bill_items (
    id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id       bigint NOT NULL REFERENCES societies(id),
    bill_id          bigint NOT NULL REFERENCES maintenance_bills(id) ON DELETE CASCADE,
    billing_head_id  bigint REFERENCES billing_heads(id),
    description      text NOT NULL,
    amount           numeric(12,2) NOT NULL
);
CREATE INDEX ix_bill_items_bill ON bill_items(bill_id);

CREATE TABLE payments (
    id                  bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id          bigint NOT NULL REFERENCES societies(id),
    flat_id             bigint NOT NULL REFERENCES flats(id),
    bill_id             bigint REFERENCES maintenance_bills(id),
    user_id             bigint REFERENCES users(id),
    amount              numeric(12,2) NOT NULL CHECK (amount > 0),
    method              text NOT NULL CHECK (method IN ('razorpay','upi','bank_transfer','cash','cheque')),
    status              text NOT NULL CHECK (status IN ('created','pending_approval','success','failed','rejected')),
    reference_no        text,
    proof_file_id       bigint REFERENCES files(id),
    gateway_order_id    text UNIQUE,
    gateway_payment_id  text UNIQUE,
    receipt_no          text,
    paid_at             timestamptz NOT NULL DEFAULT now(),
    approved_by         bigint REFERENCES users(id),
    approved_at         timestamptz,
    rejection_reason    text,
    notes               text,
    created_at          timestamptz NOT NULL DEFAULT now(),
    updated_at          timestamptz NOT NULL DEFAULT now(),
    deleted_at          timestamptz,
    UNIQUE (society_id, receipt_no)
);
CREATE INDEX ix_payments_flat ON payments(flat_id);
CREATE INDEX ix_payments_status ON payments(society_id, status);

CREATE TABLE payment_allocations (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id  bigint NOT NULL REFERENCES societies(id),
    payment_id  bigint NOT NULL REFERENCES payments(id),
    bill_id     bigint NOT NULL REFERENCES maintenance_bills(id),
    amount      numeric(12,2) NOT NULL CHECK (amount > 0),
    created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ix_alloc_payment ON payment_allocations(payment_id);
CREATE INDEX ix_alloc_bill ON payment_allocations(bill_id);

-- ---------------------------------------------------------------- staff
CREATE TABLE staff (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id   bigint NOT NULL REFERENCES societies(id),
    full_name    text NOT NULL,
    staff_role   text NOT NULL CHECK (staff_role IN ('electrician','plumber','cleaner','technician','security','gardener','manager','other')),
    phone        text NOT NULL,
    email        text,
    shift_start  time,
    shift_end    time,
    work_days    text DEFAULT 'Mon-Sat',
    salary       numeric(10,2) CHECK (salary >= 0),
    join_date    date,
    status       text NOT NULL DEFAULT 'active' CHECK (status IN ('active','inactive')),
    created_at   timestamptz NOT NULL DEFAULT now(),
    updated_at   timestamptz NOT NULL DEFAULT now(),
    deleted_at   timestamptz
);

CREATE TABLE staff_attendance (
    id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id       bigint NOT NULL REFERENCES societies(id),
    staff_id         bigint NOT NULL REFERENCES staff(id),
    attendance_date  date NOT NULL,
    status           text NOT NULL CHECK (status IN ('present','absent','half_day','leave')),
    check_in         time,
    check_out        time,
    notes            text,
    marked_by        bigint REFERENCES users(id),
    created_at       timestamptz NOT NULL DEFAULT now(),
    updated_at       timestamptz NOT NULL DEFAULT now(),
    UNIQUE (staff_id, attendance_date)
);

-- ---------------------------------------------------------------- complaints
CREATE TABLE complaints (
    id                 bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id         bigint NOT NULL REFERENCES societies(id),
    flat_id            bigint REFERENCES flats(id),
    raised_by          bigint REFERENCES users(id),
    ticket_no          text NOT NULL,
    category           text NOT NULL CHECK (category IN ('plumbing','electrical','housekeeping','lift','security','water_supply','parking','noise','pets','other')),
    title              text NOT NULL,
    description        text NOT NULL,
    priority           text NOT NULL DEFAULT 'medium' CHECK (priority IN ('low','medium','high','urgent')),
    status             text NOT NULL DEFAULT 'submitted'
                       CHECK (status IN ('submitted','under_review','assigned','in_progress','resolved','rejected','reopened')),
    assigned_staff_id  bigint REFERENCES staff(id),
    resolution_notes   text,
    rating             int CHECK (rating BETWEEN 1 AND 5),
    feedback           text,
    due_at             timestamptz,
    resolved_at        timestamptz,
    created_at         timestamptz NOT NULL DEFAULT now(),
    updated_at         timestamptz NOT NULL DEFAULT now(),
    deleted_at         timestamptz,
    UNIQUE (society_id, ticket_no)
);
CREATE INDEX ix_complaints_status ON complaints(society_id, status);
CREATE INDEX ix_complaints_flat ON complaints(flat_id);

CREATE TABLE complaint_attachments (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id    bigint NOT NULL REFERENCES societies(id),
    complaint_id  bigint NOT NULL REFERENCES complaints(id) ON DELETE CASCADE,
    file_id       bigint NOT NULL REFERENCES files(id),
    created_at    timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE complaint_updates (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id    bigint NOT NULL REFERENCES societies(id),
    complaint_id  bigint NOT NULL REFERENCES complaints(id) ON DELETE CASCADE,
    user_id       bigint REFERENCES users(id),
    status        text,
    comment       text,
    is_internal   boolean NOT NULL DEFAULT false,
    created_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ix_cupdates ON complaint_updates(complaint_id);

CREATE TABLE maintenance_tasks (
    id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id      bigint NOT NULL REFERENCES societies(id),
    staff_id        bigint NOT NULL REFERENCES staff(id),
    complaint_id    bigint REFERENCES complaints(id),
    title           text NOT NULL,
    description     text,
    priority        text NOT NULL DEFAULT 'medium' CHECK (priority IN ('low','medium','high','urgent')),
    scheduled_date  date,
    due_date        date,
    status          text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','in_progress','completed','cancelled')),
    completed_at    timestamptz,
    created_at      timestamptz NOT NULL DEFAULT now(),
    updated_at      timestamptz NOT NULL DEFAULT now(),
    deleted_at      timestamptz
);

-- ---------------------------------------------------------------- visitors
CREATE TABLE visitors (
    id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id     bigint NOT NULL REFERENCES societies(id),
    flat_id        bigint NOT NULL REFERENCES flats(id),
    created_by     bigint REFERENCES users(id),
    name           text NOT NULL,
    phone          text,
    purpose        text NOT NULL,
    visitor_type   text NOT NULL DEFAULT 'guest' CHECK (visitor_type IN ('guest','delivery','service','cab','domestic_help','other')),
    company        text,
    vehicle_no     text,
    photo_file_id  bigint REFERENCES files(id),
    status         text NOT NULL DEFAULT 'pending'
                   CHECK (status IN ('pending','approved','rejected','pre_approved','inside','exited','cancelled','expired')),
    pass_code      text NOT NULL UNIQUE,
    otp            text NOT NULL,
    otp_attempts   int NOT NULL DEFAULT 0,
    expected_at    timestamptz,
    valid_until    timestamptz NOT NULL,
    entry_at       timestamptz,
    exit_at        timestamptz,
    created_at     timestamptz NOT NULL DEFAULT now(),
    updated_at     timestamptz NOT NULL DEFAULT now(),
    deleted_at     timestamptz
);
CREATE INDEX ix_visitors_society ON visitors(society_id, created_at DESC);
CREATE INDEX ix_visitors_flat ON visitors(flat_id);
CREATE INDEX ix_visitors_status ON visitors(society_id, status);

CREATE TABLE visitor_approvals (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id  bigint NOT NULL REFERENCES societies(id),
    visitor_id  bigint NOT NULL REFERENCES visitors(id) ON DELETE CASCADE,
    decided_by  bigint REFERENCES users(id),
    decision    text NOT NULL CHECK (decision IN ('approved','rejected')),
    note        text,
    decided_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE visitor_logs (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id  bigint NOT NULL REFERENCES societies(id),
    visitor_id  bigint NOT NULL REFERENCES visitors(id) ON DELETE CASCADE,
    action      text NOT NULL,
    by_user     bigint REFERENCES users(id),
    gate        text DEFAULT 'Main gate',
    logged_at   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ix_vlogs_visitor ON visitor_logs(visitor_id);

-- ---------------------------------------------------------------- domestic help
CREATE TABLE domestic_helpers (
    id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id     bigint NOT NULL REFERENCES societies(id),
    created_by     bigint REFERENCES users(id),
    full_name      text NOT NULL,
    helper_type    text NOT NULL CHECK (helper_type IN ('maid','driver','cook','nanny','other')),
    phone          text NOT NULL,
    address        text,
    id_proof_type  text,
    id_proof_enc   text,
    id_proof_last4 text,
    photo_file_id  bigint REFERENCES files(id),
    pass_code      text NOT NULL UNIQUE,
    status         text NOT NULL DEFAULT 'active' CHECK (status IN ('active','blocked')),
    created_at     timestamptz NOT NULL DEFAULT now(),
    updated_at     timestamptz NOT NULL DEFAULT now(),
    deleted_at     timestamptz
);

CREATE TABLE helper_flats (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id   bigint NOT NULL REFERENCES societies(id),
    helper_id    bigint NOT NULL REFERENCES domestic_helpers(id),
    flat_id      bigint NOT NULL REFERENCES flats(id),
    status       text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','approved','revoked')),
    approved_by  bigint REFERENCES users(id),
    approved_at  timestamptz,
    revoked_at   timestamptz,
    created_at   timestamptz NOT NULL DEFAULT now(),
    updated_at   timestamptz NOT NULL DEFAULT now(),
    UNIQUE (helper_id, flat_id)
);

CREATE TABLE helper_logs (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id   bigint NOT NULL REFERENCES societies(id),
    helper_id    bigint NOT NULL REFERENCES domestic_helpers(id),
    entry_at     timestamptz NOT NULL DEFAULT now(),
    exit_at      timestamptz,
    recorded_by  bigint REFERENCES users(id)
);
CREATE INDEX ix_hlogs_helper ON helper_logs(helper_id, entry_at DESC);

-- ---------------------------------------------------------------- announcements & amenities
CREATE TABLE announcements (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id    bigint NOT NULL REFERENCES societies(id),
    building_id   bigint REFERENCES buildings(id),
    created_by    bigint REFERENCES users(id),
    title         text NOT NULL,
    body          text NOT NULL,
    category      text NOT NULL DEFAULT 'general' CHECK (category IN ('general','emergency','festival','water','electricity','maintenance')),
    priority      text NOT NULL DEFAULT 'normal' CHECK (priority IN ('normal','important','urgent')),
    publish_at    timestamptz NOT NULL DEFAULT now(),
    expires_at    timestamptz,
    notified_at   timestamptz,
    created_at    timestamptz NOT NULL DEFAULT now(),
    updated_at    timestamptz NOT NULL DEFAULT now(),
    deleted_at    timestamptz,
    CHECK (expires_at IS NULL OR expires_at > publish_at)
);
CREATE INDEX ix_announce ON announcements(society_id, publish_at DESC);

CREATE TABLE amenities (
    id                      bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id              bigint NOT NULL REFERENCES societies(id),
    name                    text NOT NULL,
    amenity_type            text NOT NULL DEFAULT 'community_space' CHECK (amenity_type IN ('clubhouse','gym','swimming_pool','party_hall','sports_court','community_space')),
    description             text,
    location                text,
    capacity                int NOT NULL DEFAULT 1 CHECK (capacity > 0),
    is_exclusive            boolean NOT NULL DEFAULT false,
    open_time               time NOT NULL DEFAULT '06:00',
    close_time              time NOT NULL DEFAULT '22:00',
    slot_minutes            int NOT NULL DEFAULT 60 CHECK (slot_minutes BETWEEN 15 AND 720),
    fee_per_slot            numeric(10,2) NOT NULL DEFAULT 0 CHECK (fee_per_slot >= 0),
    requires_approval       boolean NOT NULL DEFAULT false,
    max_advance_days        int NOT NULL DEFAULT 30 CHECK (max_advance_days > 0),
    cancel_before_hours     int NOT NULL DEFAULT 4 CHECK (cancel_before_hours >= 0),
    max_bookings_per_month  int NOT NULL DEFAULT 10 CHECK (max_bookings_per_month > 0),
    is_active               boolean NOT NULL DEFAULT true,
    created_at              timestamptz NOT NULL DEFAULT now(),
    updated_at              timestamptz NOT NULL DEFAULT now(),
    deleted_at              timestamptz,
    CHECK (close_time > open_time)
);
CREATE UNIQUE INDEX ux_amenity_name ON amenities (society_id, lower(name)) WHERE deleted_at IS NULL;

CREATE TABLE amenity_bookings (
    id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id     bigint NOT NULL REFERENCES societies(id),
    amenity_id     bigint NOT NULL REFERENCES amenities(id),
    flat_id        bigint NOT NULL REFERENCES flats(id),
    user_id        bigint NOT NULL REFERENCES users(id),
    booking_date   date NOT NULL,
    start_time     time NOT NULL,
    end_time       time NOT NULL,
    guests         int NOT NULL DEFAULT 1 CHECK (guests > 0),
    fee            numeric(10,2) NOT NULL DEFAULT 0,
    fee_paid       boolean NOT NULL DEFAULT false,
    status         text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','approved','rejected','cancelled','completed')),
    notes          text,
    decided_by     bigint REFERENCES users(id),
    cancel_reason  text,
    created_at     timestamptz NOT NULL DEFAULT now(),
    updated_at     timestamptz NOT NULL DEFAULT now(),
    deleted_at     timestamptz,
    CHECK (end_time > start_time)
);
CREATE INDEX ix_booking_slot ON amenity_bookings(amenity_id, booking_date);

-- ---------------------------------------------------------------- finance
CREATE TABLE vendors (
    id                 bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id         bigint NOT NULL REFERENCES societies(id),
    name               text NOT NULL,
    service_type       text NOT NULL,
    contact_person     text,
    phone              text,
    email              text,
    gstin              text,
    contract_end_date  date,
    status             text NOT NULL DEFAULT 'active' CHECK (status IN ('active','inactive')),
    created_at         timestamptz NOT NULL DEFAULT now(),
    updated_at         timestamptz NOT NULL DEFAULT now(),
    deleted_at         timestamptz
);

CREATE TABLE expense_categories (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id  bigint NOT NULL REFERENCES societies(id),
    name        text NOT NULL,
    created_at  timestamptz NOT NULL DEFAULT now(),
    updated_at  timestamptz NOT NULL DEFAULT now(),
    deleted_at  timestamptz
);
CREATE UNIQUE INDEX ux_expcat ON expense_categories (society_id, lower(name)) WHERE deleted_at IS NULL;

CREATE TABLE expenses (
    id                  bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id          bigint NOT NULL REFERENCES societies(id),
    category_id         bigint NOT NULL REFERENCES expense_categories(id),
    vendor_id           bigint REFERENCES vendors(id),
    created_by          bigint REFERENCES users(id),
    title               text NOT NULL,
    description         text,
    amount              numeric(12,2) NOT NULL CHECK (amount > 0),
    expense_date        date NOT NULL DEFAULT current_date,
    receipt_file_id     bigint REFERENCES files(id),
    status              text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','approved','rejected','paid')),
    requires_committee  boolean NOT NULL DEFAULT false,
    approved_by         bigint REFERENCES users(id),
    approved_at         timestamptz,
    rejection_reason    text,
    paid_at             date,
    payment_method      text,
    payment_ref         text,
    created_at          timestamptz NOT NULL DEFAULT now(),
    updated_at          timestamptz NOT NULL DEFAULT now(),
    deleted_at          timestamptz
);
CREATE INDEX ix_expenses ON expenses(society_id, expense_date);

CREATE TABLE incomes (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id   bigint NOT NULL REFERENCES societies(id),
    source       text NOT NULL,
    category     text NOT NULL DEFAULT 'other' CHECK (category IN ('rental','interest','amenity','penalty','donation','advertisement','other')),
    amount       numeric(12,2) NOT NULL CHECK (amount > 0),
    income_date  date NOT NULL DEFAULT current_date,
    reference    text,
    description  text,
    created_by   bigint REFERENCES users(id),
    created_at   timestamptz NOT NULL DEFAULT now(),
    updated_at   timestamptz NOT NULL DEFAULT now(),
    deleted_at   timestamptz
);
CREATE INDEX ix_incomes ON incomes(society_id, income_date);

-- ---------------------------------------------------------------- polls
CREATE TABLE polls (
    id                 bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id         bigint NOT NULL REFERENCES societies(id),
    created_by         bigint REFERENCES users(id),
    title              text NOT NULL,
    description        text,
    audience           text NOT NULL DEFAULT 'all' CHECK (audience IN ('all','owners','committee')),
    one_vote_per_flat  boolean NOT NULL DEFAULT false,
    closes_at          timestamptz NOT NULL,
    created_at         timestamptz NOT NULL DEFAULT now(),
    updated_at         timestamptz NOT NULL DEFAULT now(),
    deleted_at         timestamptz
);

CREATE TABLE poll_options (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id  bigint NOT NULL REFERENCES societies(id),
    poll_id     bigint NOT NULL REFERENCES polls(id) ON DELETE CASCADE,
    label       text NOT NULL,
    position    int NOT NULL DEFAULT 0,
    UNIQUE (poll_id, id)
);

CREATE TABLE votes (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id  bigint NOT NULL REFERENCES societies(id),
    poll_id     bigint NOT NULL REFERENCES polls(id),
    option_id   bigint NOT NULL,
    user_id     bigint NOT NULL REFERENCES users(id),
    flat_id     bigint REFERENCES flats(id),
    flat_key    bigint,
    created_at  timestamptz NOT NULL DEFAULT now(),
    UNIQUE (poll_id, user_id),
    FOREIGN KEY (poll_id, option_id) REFERENCES poll_options(poll_id, id)
);
CREATE UNIQUE INDEX ux_votes_flat ON votes(poll_id, flat_key) WHERE flat_key IS NOT NULL;

-- ---------------------------------------------------------------- community
CREATE TABLE lost_found_items (
    id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id     bigint NOT NULL REFERENCES societies(id),
    user_id        bigint REFERENCES users(id),
    item_type      text NOT NULL CHECK (item_type IN ('lost','found')),
    title          text NOT NULL,
    description    text NOT NULL,
    location       text,
    event_date     date NOT NULL DEFAULT current_date,
    photo_file_id  bigint REFERENCES files(id),
    status         text NOT NULL DEFAULT 'open' CHECK (status IN ('open','claimed','returned','closed')),
    created_at     timestamptz NOT NULL DEFAULT now(),
    updated_at     timestamptz NOT NULL DEFAULT now(),
    deleted_at     timestamptz
);

CREATE TABLE marketplace_listings (
    id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id     bigint NOT NULL REFERENCES societies(id),
    user_id        bigint REFERENCES users(id),
    title          text NOT NULL,
    description    text NOT NULL,
    listing_type   text NOT NULL DEFAULT 'sale' CHECK (listing_type IN ('sale','exchange','free')),
    price          numeric(12,2) NOT NULL DEFAULT 0 CHECK (price >= 0),
    category       text NOT NULL DEFAULT 'other',
    image_file_id  bigint REFERENCES files(id),
    status         text NOT NULL DEFAULT 'active' CHECK (status IN ('active','sold','expired','removed')),
    expires_at     date NOT NULL DEFAULT (current_date + 30),
    report_count   int NOT NULL DEFAULT 0,
    created_at     timestamptz NOT NULL DEFAULT now(),
    updated_at     timestamptz NOT NULL DEFAULT now(),
    deleted_at     timestamptz
);

CREATE TABLE listing_reports (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id  bigint NOT NULL REFERENCES societies(id),
    listing_id  bigint NOT NULL REFERENCES marketplace_listings(id),
    user_id     bigint NOT NULL REFERENCES users(id),
    reason      text NOT NULL,
    created_at  timestamptz NOT NULL DEFAULT now(),
    UNIQUE (listing_id, user_id)
);

CREATE TABLE messages (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id    bigint NOT NULL REFERENCES societies(id),
    context_type  text NOT NULL CHECK (context_type IN ('lost_found','marketplace')),
    context_id    bigint NOT NULL,
    from_user     bigint NOT NULL REFERENCES users(id),
    to_user       bigint NOT NULL REFERENCES users(id),
    body          text NOT NULL,
    read_at       timestamptz,
    created_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ix_messages_to ON messages(to_user, created_at DESC);

CREATE TABLE events (
    id                     bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id             bigint NOT NULL REFERENCES societies(id),
    created_by             bigint REFERENCES users(id),
    title                  text NOT NULL,
    description            text,
    location               text NOT NULL,
    starts_at              timestamptz NOT NULL,
    ends_at                timestamptz,
    capacity               int CHECK (capacity > 0),
    registration_deadline  timestamptz,
    image_file_id          bigint REFERENCES files(id),
    status                 text NOT NULL DEFAULT 'scheduled' CHECK (status IN ('scheduled','cancelled','completed')),
    reminder_sent_at       timestamptz,
    created_at             timestamptz NOT NULL DEFAULT now(),
    updated_at             timestamptz NOT NULL DEFAULT now(),
    deleted_at             timestamptz,
    CHECK (ends_at IS NULL OR ends_at >= starts_at)
);

CREATE TABLE event_registrations (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id  bigint NOT NULL REFERENCES societies(id),
    event_id    bigint NOT NULL REFERENCES events(id),
    user_id     bigint NOT NULL REFERENCES users(id),
    attendees   int NOT NULL DEFAULT 1 CHECK (attendees BETWEEN 1 AND 20),
    status      text NOT NULL DEFAULT 'registered' CHECK (status IN ('registered','cancelled','attended')),
    created_at  timestamptz NOT NULL DEFAULT now(),
    updated_at  timestamptz NOT NULL DEFAULT now(),
    UNIQUE (event_id, user_id)
);

CREATE TABLE utility_issues (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id   bigint NOT NULL REFERENCES societies(id),
    building_id  bigint REFERENCES buildings(id),
    created_by   bigint REFERENCES users(id),
    utility      text NOT NULL CHECK (utility IN ('water','electricity','gas','other')),
    issue_type   text NOT NULL CHECK (issue_type IN ('outage','schedule','shutdown')),
    title        text NOT NULL,
    description  text,
    starts_at    timestamptz NOT NULL DEFAULT now(),
    ends_at      timestamptz,
    status       text NOT NULL DEFAULT 'reported' CHECK (status IN ('reported','acknowledged','resolved')),
    created_at   timestamptz NOT NULL DEFAULT now(),
    updated_at   timestamptz NOT NULL DEFAULT now(),
    deleted_at   timestamptz,
    CHECK (ends_at IS NULL OR ends_at >= starts_at)
);

-- ---------------------------------------------------------------- vehicles, parking, pets, documents
CREATE TABLE vehicles (
    id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id       bigint NOT NULL REFERENCES societies(id),
    flat_id          bigint NOT NULL REFERENCES flats(id),
    user_id          bigint REFERENCES users(id),
    registration_no  text NOT NULL,
    vehicle_type     text NOT NULL CHECK (vehicle_type IN ('two_wheeler','four_wheeler','bicycle','other')),
    make_model       text,
    color            text,
    created_at       timestamptz NOT NULL DEFAULT now(),
    updated_at       timestamptz NOT NULL DEFAULT now(),
    deleted_at       timestamptz
);
CREATE UNIQUE INDEX ux_vehicle_reg ON vehicles (society_id, upper(replace(registration_no,' ',''))) WHERE deleted_at IS NULL;

CREATE TABLE parking_slots (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id    bigint NOT NULL REFERENCES societies(id),
    building_id   bigint REFERENCES buildings(id),
    slot_no       text NOT NULL,
    slot_type     text NOT NULL DEFAULT 'resident' CHECK (slot_type IN ('resident','visitor')),
    vehicle_type  text NOT NULL DEFAULT 'four_wheeler' CHECK (vehicle_type IN ('two_wheeler','four_wheeler','bicycle','other')),
    status        text NOT NULL DEFAULT 'available' CHECK (status IN ('available','occupied','reserved','maintenance')),
    flat_id       bigint REFERENCES flats(id),
    vehicle_id    bigint REFERENCES vehicles(id),
    visitor_id    bigint REFERENCES visitors(id),
    allocated_at  timestamptz,
    created_at    timestamptz NOT NULL DEFAULT now(),
    updated_at    timestamptz NOT NULL DEFAULT now(),
    deleted_at    timestamptz
);
CREATE UNIQUE INDEX ux_slot_no ON parking_slots (society_id, upper(slot_no)) WHERE deleted_at IS NULL;
CREATE UNIQUE INDEX ux_slot_vehicle ON parking_slots (vehicle_id) WHERE vehicle_id IS NOT NULL AND deleted_at IS NULL;

CREATE TABLE parking_violations (
    id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id     bigint NOT NULL REFERENCES societies(id),
    reported_by    bigint REFERENCES users(id),
    vehicle_no     text NOT NULL,
    location       text NOT NULL,
    description    text,
    photo_file_id  bigint REFERENCES files(id),
    status         text NOT NULL DEFAULT 'open' CHECK (status IN ('open','resolved','dismissed')),
    resolution     text,
    created_at     timestamptz NOT NULL DEFAULT now(),
    updated_at     timestamptz NOT NULL DEFAULT now(),
    deleted_at     timestamptz
);

CREATE TABLE pets (
    id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id       bigint NOT NULL REFERENCES societies(id),
    flat_id          bigint NOT NULL REFERENCES flats(id),
    user_id          bigint REFERENCES users(id),
    name             text NOT NULL,
    pet_type         text NOT NULL,
    breed            text,
    vaccinated       boolean NOT NULL DEFAULT false,
    vaccination_due  date,
    photo_file_id    bigint REFERENCES files(id),
    notes            text,
    created_at       timestamptz NOT NULL DEFAULT now(),
    updated_at       timestamptz NOT NULL DEFAULT now(),
    deleted_at       timestamptz
);

CREATE TABLE documents (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id   bigint NOT NULL REFERENCES societies(id),
    created_by   bigint REFERENCES users(id),
    title        text NOT NULL,
    category     text NOT NULL CHECK (category IN ('bylaws','minutes','noc','circular','pet_guidelines','rules','other')),
    description  text,
    file_id      bigint NOT NULL REFERENCES files(id),
    visibility   text NOT NULL DEFAULT 'all' CHECK (visibility IN ('all','committee','admin')),
    created_at   timestamptz NOT NULL DEFAULT now(),
    updated_at   timestamptz NOT NULL DEFAULT now(),
    deleted_at   timestamptz
);

-- ---------------------------------------------------------------- notifications & SOS
CREATE TABLE notifications (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id  bigint REFERENCES societies(id),
    user_id     bigint NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    title       text NOT NULL,
    body        text,
    type        text NOT NULL DEFAULT 'info',
    link        text,
    read_at     timestamptz,
    pushed_at   timestamptz,
    created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ix_notif_user ON notifications(user_id, created_at DESC);
CREATE INDEX ix_notif_push ON notifications(id) WHERE pushed_at IS NULL;

CREATE TABLE device_tokens (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id     bigint NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    token       text NOT NULL UNIQUE,
    platform    text NOT NULL DEFAULT 'web',
    created_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE emergency_categories (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id   bigint NOT NULL REFERENCES societies(id),
    name         text NOT NULL,
    description  text,
    is_active    boolean NOT NULL DEFAULT true,
    created_at   timestamptz NOT NULL DEFAULT now(),
    updated_at   timestamptz NOT NULL DEFAULT now(),
    deleted_at   timestamptz
);

CREATE TABLE emergency_contacts (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id    bigint NOT NULL REFERENCES societies(id),
    name          text NOT NULL,
    contact_role  text NOT NULL,
    phone         text NOT NULL,
    sort_order    int NOT NULL DEFAULT 0,
    created_at    timestamptz NOT NULL DEFAULT now(),
    updated_at    timestamptz NOT NULL DEFAULT now(),
    deleted_at    timestamptz
);

CREATE TABLE emergency_alerts (
    id                bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    society_id        bigint NOT NULL REFERENCES societies(id),
    category_id       bigint REFERENCES emergency_categories(id),
    flat_id           bigint REFERENCES flats(id),
    raised_by         bigint NOT NULL REFERENCES users(id),
    message           text,
    status            text NOT NULL DEFAULT 'active' CHECK (status IN ('active','acknowledged','resolved')),
    acknowledged_by   bigint REFERENCES users(id),
    acknowledged_at   timestamptz,
    resolved_by       bigint REFERENCES users(id),
    resolved_at       timestamptz,
    resolution_notes  text,
    created_at        timestamptz NOT NULL DEFAULT now(),
    updated_at        timestamptz NOT NULL DEFAULT now()
);

INSERT INTO roles (code, name, description) VALUES
 ('admin',     'Society Administrator', 'Full management of assigned societies'),
 ('committee', 'Committee Member',      'Monitoring, approvals and polls'),
 ('resident',  'Resident',              'Flat owner or tenant'),
 ('security',  'Security Guard',        'Gate and visitor operations');
