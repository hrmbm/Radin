-- ReHolz HRIS: Sinkronisasi Profil Karyawan Atomik & Status/Pembatalan Checkpoint Sales
-- Tanggal: 2026-12-07
-- 1. RPC rh_save_employee_profile: menyimpan seluruh field profil karyawan (termasuk nama & role) secara atomik.
-- 2. Checkpoint Sales: menambahkan kolom approval & pembatalan (status, status_atasan, status_hr, cancel_status, dll.),
--    wajib memilih Mode Transport (tanpa default Mobil), pembatalan langsung sebelum disetujui,
--    serta pengajuan pembatalan berjenjang (Atasan -> Superadmin) setelah disetujui.

-- =========================================================================
-- 1. SINKRONISASI PENUH SIMPAN PROFIL KARYAWAN (TERMASUK NAMA & ROLE)
-- =========================================================================
CREATE OR REPLACE FUNCTION public.rh_save_employee_profile(
  p_token text,
  p_nik text,
  p_nama text,
  p_role text DEFAULT NULL,
  p_department text DEFAULT NULL,
  p_branch text DEFAULT NULL,
  p_job_level text DEFAULT NULL,
  p_job_position text DEFAULT NULL,
  p_job_code text DEFAULT NULL,
  p_grade text DEFAULT NULL,
  p_class text DEFAULT NULL,
  p_employment_status text DEFAULT NULL,
  p_approval_line_id text DEFAULT NULL,
  p_join_date date DEFAULT NULL,
  p_transfer_date date DEFAULT NULL,
  p_contract_start_date date DEFAULT NULL,
  p_contract_end_date date DEFAULT NULL,
  p_address text DEFAULT NULL,
  p_ktp_number text DEFAULT NULL,
  p_place_of_birth text DEFAULT NULL,
  p_birth_date date DEFAULT NULL,
  p_phone text DEFAULT NULL,
  p_email text DEFAULT NULL,
  p_education text DEFAULT NULL,
  p_gender text DEFAULT NULL,
  p_religion text DEFAULT NULL,
  p_marital_status text DEFAULT NULL,
  p_npwp text DEFAULT NULL,
  p_bpjs_kesehatan text DEFAULT NULL,
  p_bpjs_ketenagakerjaan text DEFAULT NULL,
  p_bank_name text DEFAULT NULL,
  p_bank_account text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_nik text := NULLIF(BTRIM(coalesce(p_nik, '')), '');
  v_nama text := NULLIF(BTRIM(coalesce(p_nama, '')), '');
  v_role text := UPPER(BTRIM(coalesce(p_role, '')));
  v_mgr_id text := NULLIF(BTRIM(coalesce(p_approval_line_id, '')), '');
  v_mgr_name text := NULL;
  v_existing public.karyawan;
BEGIN
  v_emp := public.session_karyawan(p_token);
  PERFORM set_config('app.employee_id', COALESCE(v_emp.employee_id::text, ''), true);
  PERFORM set_config('app.hris_role', COALESCE(v_emp.role, ''), true);

  IF UPPER(COALESCE(v_emp.role, '')) <> 'SUPERADMIN' THEN
    RAISE EXCEPTION 'Hanya Superadmin yang dapat memperbarui profil lengkap karyawan.' USING ERRCODE = '42501';
  END IF;

  IF v_nik IS NULL OR v_nama IS NULL THEN
    RAISE EXCEPTION 'ID Karyawan dan Nama Lengkap wajib diisi.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_existing
  FROM public.karyawan AS k
  WHERE upper(btrim(k.employee_id)) = upper(v_nik)
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Data karyawan tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  IF v_role = '' THEN
    v_role := UPPER(COALESCE(v_existing.role, 'KARYAWAN'));
  END IF;
  IF v_role = 'APPROVER' THEN
    v_role := 'KARYAWAN';
  END IF;
  IF v_role NOT IN ('KARYAWAN', 'HR', 'ADMIN', 'SUPERADMIN') THEN
    RAISE EXCEPTION 'Peran sistem tidak valid.' USING ERRCODE = '22023';
  END IF;

  IF v_mgr_id IS NOT NULL THEN
    IF upper(v_mgr_id) = upper(v_existing.employee_id) THEN
      RAISE EXCEPTION 'Karyawan tidak dapat menjadi atasan langsung dirinya sendiri.' USING ERRCODE = '22023';
    END IF;
    SELECT k.employee_id, k.nama INTO v_mgr_id, v_mgr_name
    FROM public.karyawan AS k
    WHERE upper(btrim(k.employee_id)) = upper(v_mgr_id)
    LIMIT 1;
    IF v_mgr_id IS NULL THEN
      RAISE EXCEPTION 'Atasan langsung yang dipilih tidak ditemukan.' USING ERRCODE = '22023';
    END IF;
  END IF;

  UPDATE public.karyawan AS k
  SET
    nama = v_nama,
    role = v_role,
    organization = NULLIF(BTRIM(p_department), ''),
    branch = NULLIF(BTRIM(p_branch), ''),
    job_level = NULLIF(BTRIM(p_job_level), ''),
    job_position = NULLIF(BTRIM(p_job_position), ''),
    job_code = NULLIF(BTRIM(p_job_code), ''),
    grade = NULLIF(BTRIM(p_grade), ''),
    class = NULLIF(BTRIM(p_class), ''),
    employment_status = NULLIF(BTRIM(p_employment_status), ''),
    approval_line_id = v_mgr_id,
    approval_line_name = v_mgr_name,
    join_date = p_join_date,
    transfer_date = p_transfer_date,
    contract_start_date = p_contract_start_date,
    contract_end_date = p_contract_end_date,
    address = NULLIF(BTRIM(p_address), ''),
    ktp_number = NULLIF(BTRIM(p_ktp_number), ''),
    place_of_birth = NULLIF(BTRIM(p_place_of_birth), ''),
    birth_date = p_birth_date,
    phone = NULLIF(BTRIM(p_phone), ''),
    email = NULLIF(BTRIM(p_email), ''),
    education = NULLIF(BTRIM(p_education), ''),
    gender = NULLIF(BTRIM(p_gender), ''),
    religion = NULLIF(BTRIM(p_religion), ''),
    marital_status = NULLIF(BTRIM(p_marital_status), ''),
    npwp = NULLIF(BTRIM(p_npwp), ''),
    bpjs_kesehatan = NULLIF(BTRIM(p_bpjs_kesehatan), ''),
    bpjs_ketenagakerjaan = NULLIF(BTRIM(p_bpjs_ketenagakerjaan), ''),
    bank_name = NULLIF(BTRIM(p_bank_name), ''),
    bank_account = NULLIF(BTRIM(p_bank_account), ''),
    updated_at = now()
  WHERE k.employee_id = v_existing.employee_id;

  RETURN jsonb_build_object(
    'ok', true,
    'message', 'Profil lengkap karyawan berhasil diperbarui.',
    'employee_id', v_existing.employee_id
  );
END;
$$;

REVOKE ALL ON FUNCTION public.rh_save_employee_profile(
  text, text, text, text, text, text, text, text, text, text, text, text, text,
  date, date, date, date, text, text, text, date, text, text, text, text, text,
  text, text, text, text, text, text
) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_save_employee_profile(
  text, text, text, text, text, text, text, text, text, text, text, text, text,
  date, date, date, date, text, text, text, date, text, text, text, text, text,
  text, text, text, text, text, text
) TO anon, authenticated, service_role;

-- =========================================================================
-- 2. CHECKPOINT SALES: STATUS APPROVAL & ALUR PEMBATALAN
-- =========================================================================
DO $$
DECLARE
  v_first_install boolean := false;
BEGIN
  IF to_regclass('public.sales_checkpoints') IS NOT NULL THEN
    SELECT NOT EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'sales_checkpoints' AND column_name = 'cancel_status'
    ) INTO v_first_install;

    ALTER TABLE public.sales_checkpoints
      ADD COLUMN IF NOT EXISTS status text NOT NULL DEFAULT 'PENDING_ATASAN',
      ADD COLUMN IF NOT EXISTS status_atasan text NOT NULL DEFAULT 'PENDING',
      ADD COLUMN IF NOT EXISTS status_hr text NOT NULL DEFAULT 'PENDING',
      ADD COLUMN IF NOT EXISTS atasan_id text,
      ADD COLUMN IF NOT EXISTS atasan_by text,
      ADD COLUMN IF NOT EXISTS atasan_at timestamptz,
      ADD COLUMN IF NOT EXISTS atasan_note text,
      ADD COLUMN IF NOT EXISTS hr_by text,
      ADD COLUMN IF NOT EXISTS hr_at timestamptz,
      ADD COLUMN IF NOT EXISTS hr_note text,
      ADD COLUMN IF NOT EXISTS cancel_status text,
      ADD COLUMN IF NOT EXISTS cancel_reason text,
      ADD COLUMN IF NOT EXISTS cancel_requested_at timestamptz,
      ADD COLUMN IF NOT EXISTS cancel_atasan_by text,
      ADD COLUMN IF NOT EXISTS cancel_atasan_at timestamptz,
      ADD COLUMN IF NOT EXISTS cancel_atasan_note text,
      ADD COLUMN IF NOT EXISTS cancel_hr_by text,
      ADD COLUMN IF NOT EXISTS cancel_hr_at timestamptz,
      ADD COLUMN IF NOT EXISTS cancel_hr_note text,
      ADD COLUMN IF NOT EXISTS cancelled_at timestamptz;

    IF v_first_install THEN
      UPDATE public.sales_checkpoints sc
      SET
        atasan_id = COALESCE(sc.atasan_id, NULLIF(BTRIM(k.approval_line_id), '')),
        status = 'DISETUJUI',
        status_atasan = 'DISETUJUI',
        status_hr = 'DISETUJUI'
      FROM public.karyawan k
      WHERE upper(btrim(k.employee_id)) = upper(btrim(sc.employee_id));

      UPDATE public.sales_checkpoints sc
      SET
        status = 'DISETUJUI',
        status_atasan = 'DISETUJUI',
        status_hr = 'DISETUJUI'
      WHERE sc.status = 'PENDING_ATASAN'
        AND sc.atasan_at IS NULL
        AND sc.hr_at IS NULL;
    END IF;
  END IF;
END
$$;

-- Helper internal untuk cek apakah aktor berhak menyetujui tahap atasan / superadmin (termasuk delegasi)
CREATE OR REPLACE FUNCTION public.rh_cp_is_actor_delegate_or_mgr(p_actor text, p_target_mgr text)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_actor text := upper(btrim(coalesce(p_actor, '')));
  v_mgr text := upper(btrim(coalesce(p_target_mgr, '')));
  v_today date := (timezone('Asia/Jakarta', now()))::date;
  v_rules jsonb;
  v_dels jsonb;
  v_item jsonb;
  v_from text;
  v_to text;
  v_start text;
  v_end text;
BEGIN
  IF v_actor = '' OR v_mgr = '' THEN RETURN false; END IF;
  IF v_actor = v_mgr THEN RETURN true; END IF;

  IF to_regclass('public.app_settings') IS NOT NULL THEN
    BEGIN
      SELECT value INTO v_rules FROM public.app_settings WHERE key = 'work_rules' LIMIT 1;
    EXCEPTION WHEN OTHERS THEN
      v_rules := NULL;
    END;
  END IF;
  IF v_rules IS NULL AND to_regclass('public.hris_settings') IS NOT NULL THEN
    BEGIN
      SELECT value INTO v_rules FROM public.hris_settings WHERE key = 'work_rules' LIMIT 1;
    EXCEPTION WHEN OTHERS THEN
      v_rules := NULL;
    END;
  END IF;

  v_dels := coalesce(v_rules->'approvalDelegations', '[]'::jsonb);
  IF jsonb_typeof(v_dels) = 'array' THEN
    FOR v_item IN SELECT value FROM jsonb_array_elements(v_dels) LOOP
      IF coalesce((v_item->>'active')::boolean, true) = false THEN CONTINUE; END IF;
      v_from := upper(btrim(coalesce(v_item->>'fromNik', v_item->>'from_nik', '')));
      v_to := upper(btrim(coalesce(v_item->>'toNik', v_item->>'to_nik', '')));
      IF v_from = v_mgr AND v_to = v_actor THEN
        v_start := left(btrim(coalesce(v_item->>'startDate', v_item->>'start_date', '')), 10);
        v_end := left(btrim(coalesce(v_item->>'endDate', v_item->>'end_date', '')), 10);
        IF (v_start = '' OR v_today::text >= v_start) AND (v_end = '' OR v_today::text <= v_end) THEN
          RETURN true;
        END IF;
      END IF;
    END LOOP;
  END IF;
  RETURN false;
END;
$$;

-- Submit Checkpoint: wajib memilih Mode Transport (tanpa default Mobil), status berjenjang
CREATE OR REPLACE FUNCTION public.rh_submit_checkpoint(
  p_token text,
  p_start_from text,
  p_lat double precision,
  p_lon double precision,
  p_accuracy double precision DEFAULT NULL,
  p_transport_mode text DEFAULT NULL,
  p_remarks text DEFAULT '',
  p_note text DEFAULT '',
  p_company_firm text DEFAULT '',
  p_pic_client text DEFAULT '',
  p_phone text DEFAULT ''
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_now timestamptz := now();
  v_today date := (v_now AT TIME ZONE 'Asia/Jakarta')::date;
  v_emp_key text;
  v_next_seq bigint;
  v_start text := btrim(coalesce(p_start_from, ''));
  v_mode text := btrim(coalesce(p_transport_mode, ''));
  v_remarks text := btrim(coalesce(p_remarks, ''));
  v_note text := btrim(coalesce(p_note, ''));
  v_firm text := btrim(coalesce(p_company_firm, ''));
  v_pic text := btrim(coalesce(p_pic_client, ''));
  v_phone text := btrim(coalesce(p_phone, ''));
  v_mgr text;
  v_status_atasan text;
  v_status text;
  v_coord text;
  v_row public.sales_checkpoints%ROWTYPE;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_emp_key := upper(btrim(v_emp.employee_id));

  IF v_start = '' THEN
    RAISE EXCEPTION 'Kolom Start dari wajib diisi.' USING ERRCODE = '22023';
  END IF;
  IF p_lat IS NULL OR p_lon IS NULL OR abs(p_lat) > 90 OR abs(p_lon) > 180 OR (p_lat = 0 AND p_lon = 0) THEN
    RAISE EXCEPTION 'Koordinat GPS Tiba di wajib valid.' USING ERRCODE = '22023';
  END IF;
  IF v_mode = '' OR lower(v_mode) IN ('pilih', 'pilih...') THEN
    RAISE EXCEPTION 'Pilih Mode Transport terlebih dahulu.' USING ERRCODE = '22023';
  END IF;
  IF v_mode NOT IN ('Mobil', 'Motor', 'Umum') THEN
    RAISE EXCEPTION 'Mode Transport harus Mobil, Motor, atau Umum.' USING ERRCODE = '22023';
  END IF;
  IF v_remarks = '' THEN
    RAISE EXCEPTION 'Kolom Remarks wajib diisi.' USING ERRCODE = '22023';
  END IF;

  v_mgr := NULLIF(BTRIM(coalesce(v_emp.approval_line_id, '')), '');
  IF v_mgr IS NULL THEN
    v_status_atasan := 'DISETUJUI';
    v_status := 'PENDING_HR';
  ELSE
    v_status_atasan := 'PENDING';
    v_status := 'PENDING_ATASAN';
  END IF;

  v_coord := trim(to_char(p_lat, 'FM990.000000')) || ', ' || trim(to_char(p_lon, 'FM990.000000'));

  PERFORM pg_advisory_xact_lock(hashtext('sales_checkpoint_daily:' || v_emp_key || ':' || v_today::text));

  SELECT COALESCE(MAX(sc.sequence_no), 0) + 1
  INTO v_next_seq
  FROM public.sales_checkpoints sc
  WHERE upper(btrim(sc.employee_id)) = v_emp_key
    AND sc.checkpoint_date = v_today
    AND upper(coalesce(sc.status, '')) <> 'DIBATALKAN'
    AND upper(coalesce(sc.cancel_status, '')) <> 'DISETUJUI';

  INSERT INTO public.sales_checkpoints (
    sequence_no,
    checkpoint_at,
    checkpoint_date,
    employee_id,
    employee_name,
    start_from,
    latitude,
    longitude,
    accuracy,
    arrived_coord,
    transport_mode,
    remarks,
    note,
    company_firm,
    pic_client,
    phone,
    status,
    status_atasan,
    status_hr,
    atasan_id
  )
  VALUES (
    v_next_seq,
    v_now,
    v_today,
    v_emp.employee_id,
    coalesce(nullif(btrim(v_emp.nama), ''), v_emp.employee_id),
    v_start,
    p_lat,
    p_lon,
    p_accuracy,
    v_coord,
    v_mode,
    v_remarks,
    v_note,
    v_firm,
    v_pic,
    v_phone,
    v_status,
    v_status_atasan,
    'PENDING',
    v_mgr
  )
  RETURNING * INTO v_row;

  RETURN jsonb_build_object(
    'ok', true,
    'id', v_row.id,
    'nomor', lpad(v_row.sequence_no::text, 4, '0'),
    'sequence_no', v_row.sequence_no,
    'message', 'Checkpoint berhasil dicatat.',
    'checkpoint', jsonb_build_object(
      'id', v_row.id,
      'nomor', lpad(v_row.sequence_no::text, 4, '0'),
      'sequence_no', v_row.sequence_no,
      'checkpoint_at', v_row.checkpoint_at,
      'checkpoint_date', v_row.checkpoint_date,
      'employee_id', v_row.employee_id,
      'employee_name', v_row.employee_name,
      'start_from', v_row.start_from,
      'latitude', v_row.latitude,
      'longitude', v_row.longitude,
      'accuracy', v_row.accuracy,
      'arrived_coord', v_row.arrived_coord,
      'transport_mode', v_row.transport_mode,
      'remarks', v_row.remarks,
      'note', v_row.note,
      'company_firm', v_row.company_firm,
      'pic_client', v_row.pic_client,
      'phone', v_row.phone,
      'status', v_row.status,
      'status_atasan', v_row.status_atasan,
      'status_hr', v_row.status_hr,
      'atasan_id', v_row.atasan_id,
      'approval_line_id', v_row.atasan_id,
      'cancel_status', v_row.cancel_status
    )
  );
END;
$$;

REVOKE ALL ON FUNCTION public.rh_submit_checkpoint(text, text, double precision, double precision, double precision, text, text, text, text, text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_submit_checkpoint(text, text, double precision, double precision, double precision, text, text, text, text, text, text) TO anon, authenticated, service_role;

-- Pembatalan langsung oleh pemilik checkpoint (sebelum final DISETUJUI & belum ditolak)
CREATE OR REPLACE FUNCTION public.rh_cancel_checkpoint_request(
  p_token text,
  p_id text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_row public.sales_checkpoints%ROWTYPE;
BEGIN
  v_emp := public.session_karyawan(p_token);
  PERFORM set_config('app.employee_id', COALESCE(v_emp.employee_id::text, ''), true);
  PERFORM set_config('app.hris_role', COALESCE(v_emp.role, ''), true);

  SELECT * INTO v_row
  FROM public.sales_checkpoints
  WHERE id::text = btrim(coalesce(p_id, ''))
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Data checkpoint tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  IF upper(btrim(v_row.employee_id)) <> upper(btrim(v_emp.employee_id)) THEN
    RAISE EXCEPTION 'Anda hanya dapat membatalkan checkpoint milik sendiri.' USING ERRCODE = '42501';
  END IF;

  IF upper(coalesce(v_row.status, '')) IN ('DIBATALKAN', 'CANCELLED')
     OR upper(coalesce(v_row.cancel_status, '')) = 'DISETUJUI' THEN
    RAISE EXCEPTION 'Checkpoint sudah dibatalkan.' USING ERRCODE = '22023';
  END IF;

  IF upper(coalesce(v_row.status, '')) = 'DISETUJUI'
     OR (upper(coalesce(v_row.status_atasan, '')) = 'DISETUJUI' AND upper(coalesce(v_row.status_hr, '')) = 'DISETUJUI') THEN
    RAISE EXCEPTION 'Checkpoint yang sudah disetujui hanya dapat diajukan pembatalannya ke atasan dan Superadmin.' USING ERRCODE = '22023';
  END IF;

  IF upper(coalesce(v_row.status, '')) LIKE 'DITOLAK%' THEN
    RAISE EXCEPTION 'Checkpoint yang sudah ditolak tidak dapat dibatalkan.' USING ERRCODE = '22023';
  END IF;

  UPDATE public.sales_checkpoints
  SET
    status = 'DIBATALKAN',
    status_atasan = 'DIBATALKAN',
    status_hr = 'DIBATALKAN',
    cancelled_at = now()
  WHERE id = v_row.id;

  RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'message', 'Checkpoint berhasil dibatalkan.');
END;
$$;

REVOKE ALL ON FUNCTION public.rh_cancel_checkpoint_request(text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_cancel_checkpoint_request(text, text) TO anon, authenticated, service_role;

-- Ajukan pembatalan untuk checkpoint yang sudah disetujui
CREATE OR REPLACE FUNCTION public.rh_request_checkpoint_cancellation(
  p_token text,
  p_id text,
  p_reason text DEFAULT ''
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_row public.sales_checkpoints%ROWTYPE;
  v_reason text := btrim(coalesce(p_reason, ''));
  v_mgr text;
  v_next_cancel text;
BEGIN
  v_emp := public.session_karyawan(p_token);
  PERFORM set_config('app.employee_id', COALESCE(v_emp.employee_id::text, ''), true);
  PERFORM set_config('app.hris_role', COALESCE(v_emp.role, ''), true);

  IF length(v_reason) < 3 THEN
    RAISE EXCEPTION 'Alasan pembatalan wajib diisi minimal 3 karakter.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_row
  FROM public.sales_checkpoints
  WHERE id::text = btrim(coalesce(p_id, ''))
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Data checkpoint tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  IF upper(btrim(v_row.employee_id)) <> upper(btrim(v_emp.employee_id)) THEN
    RAISE EXCEPTION 'Anda hanya dapat mengajukan pembatalan untuk checkpoint milik sendiri.' USING ERRCODE = '42501';
  END IF;

  IF upper(coalesce(v_row.status, '')) IN ('DIBATALKAN', 'CANCELLED')
     OR upper(coalesce(v_row.cancel_status, '')) IN ('PENDING_ATASAN', 'PENDING_HR', 'DISETUJUI') THEN
    RAISE EXCEPTION 'Pembatalan checkpoint sedang diproses atau sudah selesai.' USING ERRCODE = '22023';
  END IF;

  IF upper(coalesce(v_row.status, '')) <> 'DISETUJUI' THEN
    RAISE EXCEPTION 'Hanya checkpoint yang sudah disetujui yang perlu pengajuan pembatalan.' USING ERRCODE = '22023';
  END IF;

  SELECT COALESCE(NULLIF(BTRIM(v_row.atasan_id), ''), NULLIF(BTRIM(k.approval_line_id), ''))
  INTO v_mgr
  FROM public.karyawan k
  WHERE upper(btrim(k.employee_id)) = upper(btrim(v_row.employee_id))
  LIMIT 1;

  v_next_cancel := CASE WHEN v_mgr IS NULL THEN 'PENDING_HR' ELSE 'PENDING_ATASAN' END;

  UPDATE public.sales_checkpoints
  SET
    atasan_id = COALESCE(v_row.atasan_id, v_mgr),
    cancel_status = v_next_cancel,
    cancel_reason = v_reason,
    cancel_requested_at = now(),
    cancel_atasan_by = NULL,
    cancel_atasan_at = NULL,
    cancel_atasan_note = NULL,
    cancel_hr_by = NULL,
    cancel_hr_at = NULL,
    cancel_hr_note = NULL
  WHERE id = v_row.id;

  RETURN jsonb_build_object(
    'ok', true,
    'id', v_row.id,
    'cancel_status', v_next_cancel,
    'message', CASE WHEN v_next_cancel = 'PENDING_HR' THEN 'Pengajuan pembatalan diteruskan ke Superadmin.' ELSE 'Pengajuan pembatalan dikirim ke atasan langsung.' END
  );
END;
$$;

REVOKE ALL ON FUNCTION public.rh_request_checkpoint_cancellation(text, text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_request_checkpoint_cancellation(text, text, text) TO anon, authenticated, service_role;

-- Proses persetujuan checkpoint normal (Atasan -> Superadmin)
CREATE OR REPLACE FUNCTION public.rh_process_checkpoint_approval(
  p_token text,
  p_id text,
  p_action text,
  p_alasan text DEFAULT ''
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_row public.sales_checkpoints%ROWTYPE;
  v_act text := upper(btrim(coalesce(p_action, '')));
  v_note text := btrim(coalesce(p_alasan, ''));
  v_actor text;
  v_role text;
  v_mgr text;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(v_emp.employee_id));
  v_role := upper(btrim(coalesce(v_emp.role, '')));
  PERFORM set_config('app.employee_id', COALESCE(v_emp.employee_id::text, ''), true);
  PERFORM set_config('app.hris_role', COALESCE(v_emp.role, ''), true);

  IF v_act NOT IN ('APPROVE', 'REJECT') THEN
    RAISE EXCEPTION 'Aksi persetujuan harus APPROVE atau REJECT.' USING ERRCODE = '22023';
  END IF;
  IF v_act = 'REJECT' AND v_note = '' THEN
    RAISE EXCEPTION 'Alasan penolakan wajib diisi.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_row
  FROM public.sales_checkpoints
  WHERE id::text = btrim(coalesce(p_id, ''))
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Checkpoint tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  IF upper(btrim(v_row.employee_id)) = v_actor THEN
    RAISE EXCEPTION 'Tidak dapat memproses pengajuan checkpoint milik sendiri.' USING ERRCODE = '42501';
  END IF;

  SELECT COALESCE(NULLIF(BTRIM(v_row.atasan_id), ''), NULLIF(BTRIM(k.approval_line_id), ''))
  INTO v_mgr
  FROM public.karyawan k
  WHERE upper(btrim(k.employee_id)) = upper(btrim(v_row.employee_id))
  LIMIT 1;

  IF upper(coalesce(v_row.status, '')) = 'PENDING_ATASAN' THEN
    IF NOT public.rh_cp_is_actor_delegate_or_mgr(v_actor, v_mgr) THEN
      RAISE EXCEPTION 'Anda bukan atasan langsung yang ditugaskan untuk checkpoint ini.' USING ERRCODE = '42501';
    END IF;
    IF v_act = 'APPROVE' THEN
      UPDATE public.sales_checkpoints
      SET status = 'PENDING_HR', status_atasan = 'DISETUJUI', atasan_by = v_emp.employee_id, atasan_at = now(), atasan_note = NULLIF(v_note, '')
      WHERE id = v_row.id;
      RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'message', 'Checkpoint disetujui atasan dan diteruskan ke Superadmin.');
    ELSE
      UPDATE public.sales_checkpoints
      SET status = 'DITOLAK_ATASAN', status_atasan = 'DITOLAK', atasan_by = v_emp.employee_id, atasan_at = now(), atasan_note = v_note
      WHERE id = v_row.id;
      RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'message', 'Checkpoint ditolak oleh atasan.');
    END IF;
  ELSIF upper(coalesce(v_row.status, '')) = 'PENDING_HR' THEN
    IF v_role <> 'SUPERADMIN' THEN
      RAISE EXCEPTION 'Tahap akhir checkpoint hanya dapat diproses oleh Superadmin.' USING ERRCODE = '42501';
    END IF;
    IF v_act = 'APPROVE' THEN
      UPDATE public.sales_checkpoints
      SET status = 'DISETUJUI', status_hr = 'DISETUJUI', hr_by = v_emp.employee_id, hr_at = now(), hr_note = NULLIF(v_note, '')
      WHERE id = v_row.id;
      RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'message', 'Checkpoint berhasil disetujui.');
    ELSE
      UPDATE public.sales_checkpoints
      SET status = 'DITOLAK_HR', status_hr = 'DITOLAK', hr_by = v_emp.employee_id, hr_at = now(), hr_note = v_note
      WHERE id = v_row.id;
      RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'message', 'Checkpoint ditolak oleh Superadmin.');
    END IF;
  ELSE
    RAISE EXCEPTION 'Status checkpoint saat ini tidak menunggu persetujuan.' USING ERRCODE = '22023';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.rh_process_checkpoint_approval(text, text, text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_process_checkpoint_approval(text, text, text, text) TO anon, authenticated, service_role;

-- Proses persetujuan pembatalan checkpoint (Atasan -> Superadmin)
CREATE OR REPLACE FUNCTION public.rh_process_checkpoint_cancellation(
  p_token text,
  p_id text,
  p_action text,
  p_alasan text DEFAULT ''
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_row public.sales_checkpoints%ROWTYPE;
  v_act text := upper(btrim(coalesce(p_action, '')));
  v_note text := btrim(coalesce(p_alasan, ''));
  v_actor text;
  v_role text;
  v_mgr text;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(v_emp.employee_id));
  v_role := upper(btrim(coalesce(v_emp.role, '')));
  PERFORM set_config('app.employee_id', COALESCE(v_emp.employee_id::text, ''), true);
  PERFORM set_config('app.hris_role', COALESCE(v_emp.role, ''), true);

  IF v_act NOT IN ('APPROVE', 'REJECT') THEN
    RAISE EXCEPTION 'Aksi persetujuan harus APPROVE atau REJECT.' USING ERRCODE = '22023';
  END IF;
  IF v_act = 'REJECT' AND v_note = '' THEN
    RAISE EXCEPTION 'Alasan penolakan pembatalan wajib diisi.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_row
  FROM public.sales_checkpoints
  WHERE id::text = btrim(coalesce(p_id, ''))
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Checkpoint tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  IF upper(btrim(v_row.employee_id)) = v_actor THEN
    RAISE EXCEPTION 'Tidak dapat memproses pembatalan checkpoint milik sendiri.' USING ERRCODE = '42501';
  END IF;

  SELECT COALESCE(NULLIF(BTRIM(v_row.atasan_id), ''), NULLIF(BTRIM(k.approval_line_id), ''))
  INTO v_mgr
  FROM public.karyawan k
  WHERE upper(btrim(k.employee_id)) = upper(btrim(v_row.employee_id))
  LIMIT 1;

  IF upper(coalesce(v_row.cancel_status, '')) = 'PENDING_ATASAN' THEN
    IF NOT public.rh_cp_is_actor_delegate_or_mgr(v_actor, v_mgr) THEN
      RAISE EXCEPTION 'Anda bukan atasan langsung yang ditugaskan untuk pembatalan checkpoint ini.' USING ERRCODE = '42501';
    END IF;
    IF v_act = 'APPROVE' THEN
      UPDATE public.sales_checkpoints
      SET cancel_status = 'PENDING_HR', cancel_atasan_by = v_emp.employee_id, cancel_atasan_at = now(), cancel_atasan_note = NULLIF(v_note, '')
      WHERE id = v_row.id;
      RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'message', 'Pembatalan checkpoint disetujui atasan dan diteruskan ke Superadmin.');
    ELSE
      UPDATE public.sales_checkpoints
      SET cancel_status = 'DITOLAK', cancel_atasan_by = v_emp.employee_id, cancel_atasan_at = now(), cancel_atasan_note = v_note
      WHERE id = v_row.id;
      RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'message', 'Permintaan pembatalan checkpoint ditolak atasan.');
    END IF;
  ELSIF upper(coalesce(v_row.cancel_status, '')) = 'PENDING_HR' THEN
    IF v_role <> 'SUPERADMIN' THEN
      RAISE EXCEPTION 'Persetujuan akhir pembatalan checkpoint hanya dapat dilakukan Superadmin.' USING ERRCODE = '42501';
    END IF;
    IF v_act = 'APPROVE' THEN
      UPDATE public.sales_checkpoints
      SET
        cancel_status = 'DISETUJUI',
        cancel_hr_by = v_emp.employee_id,
        cancel_hr_at = now(),
        cancel_hr_note = NULLIF(v_note, ''),
        status = 'DIBATALKAN',
        status_atasan = 'DIBATALKAN',
        status_hr = 'DIBATALKAN',
        cancelled_at = now()
      WHERE id = v_row.id;
      RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'message', 'Pembatalan checkpoint disetujui.');
    ELSE
      UPDATE public.sales_checkpoints
      SET cancel_status = 'DITOLAK', cancel_hr_by = v_emp.employee_id, cancel_hr_at = now(), cancel_hr_note = v_note
      WHERE id = v_row.id;
      RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'message', 'Permintaan pembatalan checkpoint ditolak Superadmin.');
    END IF;
  ELSE
    RAISE EXCEPTION 'Checkpoint tidak sedang dalam pengajuan pembatalan.' USING ERRCODE = '22023';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.rh_process_checkpoint_cancellation(text, text, text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_process_checkpoint_cancellation(text, text, text, text) TO anon, authenticated, service_role;

-- Antrean checkpoint pending approval + pending cancellation
CREATE OR REPLACE FUNCTION public.rh_get_pending_checkpoint_approvals(p_token text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_actor text;
  v_role text;
  v_is_super boolean;
  v_rows jsonb := '[]'::jsonb;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(v_emp.employee_id));
  v_role := upper(btrim(coalesce(v_emp.role, '')));
  v_is_super := (v_role = 'SUPERADMIN');

  SELECT coalesce(jsonb_agg(item ORDER BY checkpoint_at DESC), '[]'::jsonb)
  INTO v_rows
  FROM (
    SELECT
      sc.checkpoint_at,
      jsonb_build_object(
        'id', sc.id,
        'nomor', lpad(coalesce(sc.sequence_no, 1)::text, 4, '0'),
        'sequence_no', sc.sequence_no,
        'checkpoint_at', sc.checkpoint_at,
        'checkpoint_date', sc.checkpoint_date,
        'employee_id', sc.employee_id,
        'employee_name', coalesce(nullif(btrim(k.nama), ''), sc.employee_name, sc.employee_id),
        'approval_line_id', COALESCE(NULLIF(BTRIM(sc.atasan_id), ''), NULLIF(BTRIM(k.approval_line_id), '')),
        'atasan_id', COALESCE(NULLIF(BTRIM(sc.atasan_id), ''), NULLIF(BTRIM(k.approval_line_id), '')),
        'start_from', sc.start_from,
        'latitude', sc.latitude,
        'longitude', sc.longitude,
        'accuracy', sc.accuracy,
        'arrived_coord', sc.arrived_coord,
        'transport_mode', sc.transport_mode,
        'remarks', sc.remarks,
        'note', sc.note,
        'company_firm', sc.company_firm,
        'pic_client', sc.pic_client,
        'phone', sc.phone,
        'status', sc.status,
        'status_atasan', sc.status_atasan,
        'status_hr', sc.status_hr,
        'cancel_status', sc.cancel_status,
        'cancel_reason', sc.cancel_reason,
        'cancel_requested_at', sc.cancel_requested_at
      ) AS item
    FROM public.sales_checkpoints sc
    LEFT JOIN public.karyawan k ON upper(btrim(k.employee_id)) = upper(btrim(sc.employee_id))
    WHERE upper(btrim(sc.employee_id)) <> v_actor
      AND (
        (upper(coalesce(sc.cancel_status, '')) = 'PENDING_ATASAN'
          AND public.rh_cp_is_actor_delegate_or_mgr(v_actor, COALESCE(NULLIF(BTRIM(sc.atasan_id), ''), NULLIF(BTRIM(k.approval_line_id), ''))))
        OR (upper(coalesce(sc.cancel_status, '')) = 'PENDING_HR' AND v_is_super)
        OR (coalesce(sc.cancel_status, '') = '' AND upper(coalesce(sc.status, '')) = 'PENDING_ATASAN'
          AND public.rh_cp_is_actor_delegate_or_mgr(v_actor, COALESCE(NULLIF(BTRIM(sc.atasan_id), ''), NULLIF(BTRIM(k.approval_line_id), ''))))
        OR (coalesce(sc.cancel_status, '') = '' AND upper(coalesce(sc.status, '')) = 'PENDING_HR' AND v_is_super)
      )
  ) q;

  RETURN jsonb_build_object('ok', true, 'records', v_rows);
END;
$$;

REVOKE ALL ON FUNCTION public.rh_get_pending_checkpoint_approvals(text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_get_pending_checkpoint_approvals(text) TO anon, authenticated, service_role;

-- Perbarui rh_get_my_checkpoints agar menyertakan status approval & pembatalan
CREATE OR REPLACE FUNCTION public.rh_get_my_checkpoints(
  p_token text,
  p_start_date date DEFAULT NULL,
  p_end_date date DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_today date := (now() AT TIME ZONE 'Asia/Jakarta')::date;
  v_from date := coalesce(p_start_date, v_today);
  v_to date := coalesce(p_end_date, coalesce(p_start_date, v_today));
  v_rows jsonb := '[]'::jsonb;
BEGIN
  v_emp := public.session_karyawan(p_token);

  SELECT coalesce(jsonb_agg(item ORDER BY item_date DESC, item_at DESC, item_seq DESC), '[]'::jsonb)
  INTO v_rows
  FROM (
    SELECT
      sc.checkpoint_date AS item_date,
      sc.daily_seq AS item_seq,
      sc.checkpoint_at AS item_at,
      jsonb_build_object(
        'id', sc.id,
        'nomor', CASE WHEN sc.is_cancelled THEN '—' ELSE lpad(sc.daily_seq::text, 4, '0') END,
        'sequence_no', sc.daily_seq,
        'checkpoint_at', sc.checkpoint_at,
        'checkpoint_date', sc.checkpoint_date,
        'employee_id', sc.employee_id,
        'employee_name', sc.employee_name,
        'start_from', sc.start_from,
        'latitude', sc.latitude,
        'longitude', sc.longitude,
        'accuracy', sc.accuracy,
        'arrived_coord', sc.arrived_coord,
        'transport_mode', sc.transport_mode,
        'remarks', sc.remarks,
        'note', sc.note,
        'company_firm', sc.company_firm,
        'pic_client', sc.pic_client,
        'phone', sc.phone,
        'status', sc.status,
        'status_atasan', sc.status_atasan,
        'status_hr', sc.status_hr,
        'atasan_id', sc.atasan_id,
        'approval_line_id', sc.atasan_id,
        'atasan_note', sc.atasan_note,
        'hr_note', sc.hr_note,
        'cancel_status', sc.cancel_status,
        'cancel_reason', sc.cancel_reason,
        'cancel_requested_at', sc.cancel_requested_at,
        'cancel_atasan_note', sc.cancel_atasan_note,
        'cancel_hr_note', sc.cancel_hr_note,
        'cancelled_at', sc.cancelled_at
      ) AS item
    FROM (
      SELECT
        s.*,
        (upper(coalesce(s.status, '')) IN ('DIBATALKAN', 'CANCELLED') OR upper(coalesce(s.cancel_status, '')) = 'DISETUJUI') AS is_cancelled,
        CASE
          WHEN upper(coalesce(s.status, '')) IN ('DIBATALKAN', 'CANCELLED') OR upper(coalesce(s.cancel_status, '')) = 'DISETUJUI' THEN 0
          ELSE ROW_NUMBER() OVER (
            PARTITION BY upper(btrim(s.employee_id)), s.checkpoint_date,
              (upper(coalesce(s.status, '')) IN ('DIBATALKAN', 'CANCELLED') OR upper(coalesce(s.cancel_status, '')) = 'DISETUJUI')
            ORDER BY s.checkpoint_at ASC, s.sequence_no ASC, s.id ASC
          )
        END AS daily_seq
      FROM public.sales_checkpoints s
      WHERE upper(btrim(s.employee_id)) = upper(btrim(v_emp.employee_id))
        AND s.checkpoint_date BETWEEN v_from AND v_to
    ) sc
  ) q;

  RETURN jsonb_build_object(
    'ok', true,
    'from', v_from,
    'to', v_to,
    'records', v_rows
  );
END;
$$;

REVOKE ALL ON FUNCTION public.rh_get_my_checkpoints(text, date, date) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_get_my_checkpoints(text, date, date) TO anon, authenticated, service_role;

-- Perbarui rh_get_sales_checkpoints agar menyertakan status approval & pembatalan
CREATE OR REPLACE FUNCTION public.rh_get_sales_checkpoints(
  p_token text,
  p_start_date date DEFAULT NULL,
  p_end_date date DEFAULT NULL,
  p_employee_id text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_role text;
  v_today date := (now() AT TIME ZONE 'Asia/Jakarta')::date;
  v_from date := coalesce(p_start_date, v_today);
  v_to date := coalesce(p_end_date, coalesce(p_start_date, v_today));
  v_filter_emp text := nullif(upper(btrim(coalesce(p_employee_id, ''))), '');
  v_can_view boolean := false;
  v_rows jsonb := '[]'::jsonb;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_role := upper(btrim(coalesce(v_emp.role, '')));

  v_can_view := v_role IN ('SUPERADMIN', 'ADMIN', 'HR');
  IF NOT v_can_view THEN
    SELECT EXISTS (
      SELECT 1 FROM public.karyawan k
      WHERE upper(btrim(coalesce(k.approval_line_id, ''))) = upper(btrim(v_emp.employee_id))
        AND upper(coalesce(k.status_akun, 'AKTIF')) = 'AKTIF'
    ) INTO v_can_view;
  END IF;

  IF NOT v_can_view THEN
    v_filter_emp := upper(btrim(v_emp.employee_id));
  END IF;

  SELECT coalesce(jsonb_agg(item ORDER BY item_at ASC, item_seq ASC), '[]'::jsonb)
  INTO v_rows
  FROM (
    SELECT
      sc.daily_seq AS item_seq,
      sc.checkpoint_at AS item_at,
      jsonb_build_object(
        'id', sc.id,
        'nomor', CASE WHEN sc.is_cancelled THEN '—' ELSE lpad(sc.daily_seq::text, 4, '0') END,
        'sequence_no', sc.daily_seq,
        'checkpoint_at', sc.checkpoint_at,
        'checkpoint_date', sc.checkpoint_date,
        'employee_id', sc.employee_id,
        'employee_name', coalesce(nullif(btrim(k.nama), ''), sc.employee_name, sc.employee_id),
        'branch', k.branch,
        'job_position', k.job_position,
        'approval_line_id', COALESCE(NULLIF(BTRIM(sc.atasan_id), ''), NULLIF(BTRIM(k.approval_line_id), '')),
        'atasan_id', COALESCE(NULLIF(BTRIM(sc.atasan_id), ''), NULLIF(BTRIM(k.approval_line_id), '')),
        'start_from', sc.start_from,
        'latitude', sc.latitude,
        'longitude', sc.longitude,
        'accuracy', sc.accuracy,
        'arrived_coord', sc.arrived_coord,
        'transport_mode', sc.transport_mode,
        'remarks', sc.remarks,
        'note', sc.note,
        'company_firm', sc.company_firm,
        'pic_client', sc.pic_client,
        'phone', sc.phone,
        'status', sc.status,
        'status_atasan', sc.status_atasan,
        'status_hr', sc.status_hr,
        'atasan_note', sc.atasan_note,
        'hr_note', sc.hr_note,
        'cancel_status', sc.cancel_status,
        'cancel_reason', sc.cancel_reason,
        'cancel_requested_at', sc.cancel_requested_at,
        'cancel_atasan_note', sc.cancel_atasan_note,
        'cancel_hr_note', sc.cancel_hr_note,
        'cancelled_at', sc.cancelled_at
      ) AS item
    FROM (
      SELECT
        s.*,
        (upper(coalesce(s.status, '')) IN ('DIBATALKAN', 'CANCELLED') OR upper(coalesce(s.cancel_status, '')) = 'DISETUJUI') AS is_cancelled,
        CASE
          WHEN upper(coalesce(s.status, '')) IN ('DIBATALKAN', 'CANCELLED') OR upper(coalesce(s.cancel_status, '')) = 'DISETUJUI' THEN 0
          ELSE ROW_NUMBER() OVER (
            PARTITION BY upper(btrim(s.employee_id)), s.checkpoint_date,
              (upper(coalesce(s.status, '')) IN ('DIBATALKAN', 'CANCELLED') OR upper(coalesce(s.cancel_status, '')) = 'DISETUJUI')
            ORDER BY s.checkpoint_at ASC, s.sequence_no ASC, s.id ASC
          )
        END AS daily_seq
      FROM public.sales_checkpoints s
      WHERE s.checkpoint_date BETWEEN v_from AND v_to
        AND (v_filter_emp IS NULL OR upper(btrim(s.employee_id)) = v_filter_emp)
    ) sc
    LEFT JOIN public.karyawan k
      ON upper(btrim(k.employee_id)) = upper(btrim(sc.employee_id))
  ) q;

  RETURN jsonb_build_object(
    'ok', true,
    'from', v_from,
    'to', v_to,
    'records', v_rows
  );
END;
$$;

REVOKE ALL ON FUNCTION public.rh_get_sales_checkpoints(text, date, date, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_get_sales_checkpoints(text, date, date, text) TO anon, authenticated, service_role;

-- Perbarui hr_get_dashboard_panels agar checkpoint yang DIBATALKAN tidak masuk hitungan hari ini
CREATE OR REPLACE FUNCTION public.hr_get_dashboard_panels(p_token text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_today date := (now() AT TIME ZONE 'Asia/Jakarta')::date;
  v_start date;
  v_end date;
  v_calc jsonb;
  v_row jsonb;
  v_employee_id text;
  v_area1 numeric := 0;
  v_area2 numeric := 0;
  v_area3 numeric := 0;
  v_area4 numeric := 0;
  v_arealain numeric := 0;
  v_transport numeric := 0;
  v_entertain numeric := 0;
  v_absent jsonb;
  v_cp_total bigint := 0;
  v_cp_sales_count bigint := 0;
  v_cp_recent jsonb := '[]'::jsonb;
  v_admin boolean;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_admin := UPPER(COALESCE(v_emp.role,'')) IN ('HR','ADMIN','SUPERADMIN');
  IF NOT v_admin AND NOT public.rh_is_active_approver(v_emp.employee_id) THEN
    RAISE EXCEPTION 'Access denied.' USING ERRCODE='42501';
  END IF;
  SELECT b.period_start, b.period_end INTO v_start, v_end FROM public.hr_reimbursement_period_bounds(v_today) b;

  IF v_admin THEN
    v_calc := public.hris_incentive_calculate(v_start, v_end, NULL);
    FOR v_row IN SELECT value FROM jsonb_array_elements(COALESCE(v_calc->'records','[]'::jsonb)) LOOP
      v_area1 := v_area1 + COALESCE(NULLIF(v_row->>'area_1_amount','')::numeric,0);
      v_area2 := v_area2 + COALESCE(NULLIF(v_row->>'area_2_amount','')::numeric,0);
      v_area3 := v_area3 + COALESCE(NULLIF(v_row->>'area_3_amount','')::numeric,0);
      v_area4 := v_area4 + COALESCE(NULLIF(v_row->>'area_4_amount','')::numeric,0);
      v_arealain := v_arealain + COALESCE(NULLIF(v_row->>'area_lain_amount','')::numeric,0);
    END LOOP;
  ELSE
    FOR v_employee_id IN SELECT k.employee_id FROM public.karyawan k WHERE k.status_akun='AKTIF' AND k.approval_line_id=v_emp.employee_id LOOP
      v_calc := public.hris_incentive_calculate(v_start, v_end, v_employee_id);
      FOR v_row IN SELECT value FROM jsonb_array_elements(COALESCE(v_calc->'records','[]'::jsonb)) LOOP
        v_area1 := v_area1 + COALESCE(NULLIF(v_row->>'area_1_amount','')::numeric,0);
        v_area2 := v_area2 + COALESCE(NULLIF(v_row->>'area_2_amount','')::numeric,0);
        v_area3 := v_area3 + COALESCE(NULLIF(v_row->>'area_3_amount','')::numeric,0);
        v_area4 := v_area4 + COALESCE(NULLIF(v_row->>'area_4_amount','')::numeric,0);
        v_arealain := v_arealain + COALESCE(NULLIF(v_row->>'area_lain_amount','')::numeric,0);
      END LOOP;
    END LOOP;
  END IF;

  SELECT COALESCE(SUM(r.amount) FILTER (WHERE r.category='TRANSPORT'),0),
         COALESCE(SUM(r.amount) FILTER (WHERE r.category='ENTERTAIN'),0)
    INTO v_transport, v_entertain
  FROM public.hr_reimbursement_requests r
  JOIN public.karyawan k ON k.employee_id=r.employee_id
  WHERE r.status='DISETUJUI' AND r.period_start=v_start AND r.period_end=v_end
    AND UPPER(COALESCE(k.job_code,''))='HYBRID'
    AND (v_admin OR k.approval_line_id=v_emp.employee_id);

  SELECT COALESCE(jsonb_agg(jsonb_build_object('employee_id',q.employee_id,'nama',q.nama,'time_off_code',q.time_off_code)
      ORDER BY q.nama),'[]'::jsonb)
  INTO v_absent
  FROM (
    SELECT k.employee_id, k.nama,
      (SELECT c.kode_cuti FROM public.pengajuan_cuti c
       WHERE c.employee_id=k.employee_id AND c.status_atasan='DISETUJUI' AND c.status_hr='DISETUJUI'
         AND c.tanggal_mulai<=v_today AND c.tanggal_selesai>=v_today
       ORDER BY c.tanggal_mulai DESC, c."timestamp" DESC LIMIT 1) AS time_off_code
    FROM public.karyawan k
    WHERE k.status_akun='AKTIF' AND (k.join_date IS NULL OR k.join_date<=v_today)
      AND (v_admin OR k.approval_line_id=v_emp.employee_id)
      AND NOT EXISTS (SELECT 1 FROM public.absensi a WHERE a.employee_id=k.employee_id AND a.tanggal=v_today
        AND a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI'))
  ) q;

  IF to_regclass('public.sales_checkpoints') IS NOT NULL THEN
    SELECT
      COUNT(*)::bigint,
      COUNT(DISTINCT upper(btrim(sc.employee_id)))::bigint
    INTO v_cp_total, v_cp_sales_count
    FROM public.sales_checkpoints sc
    LEFT JOIN public.karyawan k ON upper(btrim(k.employee_id)) = upper(btrim(sc.employee_id))
    WHERE sc.checkpoint_date = v_today
      AND upper(coalesce(sc.status, '')) <> 'DIBATALKAN'
      AND upper(coalesce(sc.cancel_status, '')) <> 'DISETUJUI'
      AND (v_admin OR upper(btrim(coalesce(k.approval_line_id,''))) = upper(btrim(v_emp.employee_id)));

    SELECT COALESCE(jsonb_agg(item ORDER BY cp_at DESC, seq DESC), '[]'::jsonb)
    INTO v_cp_recent
    FROM (
      SELECT
        sc.checkpoint_at AS cp_at,
        sc.daily_seq AS seq,
        jsonb_build_object(
          'id', sc.id,
          'nomor', lpad(sc.daily_seq::text, 4, '0'),
          'sequence_no', sc.daily_seq,
          'checkpoint_at', sc.checkpoint_at,
          'checkpoint_date', sc.checkpoint_date,
          'employee_id', sc.employee_id,
          'employee_name', coalesce(nullif(btrim(k.nama), ''), sc.employee_name, sc.employee_id),
          'start_from', sc.start_from,
          'arrived_coord', sc.arrived_coord,
          'latitude', sc.latitude,
          'longitude', sc.longitude,
          'transport_mode', sc.transport_mode,
          'remarks', sc.remarks,
          'note', sc.note,
          'company_firm', sc.company_firm,
          'pic_client', sc.pic_client,
          'phone', sc.phone,
          'status', sc.status,
          'cancel_status', sc.cancel_status
        ) AS item
      FROM (
        SELECT
          s.*,
          ROW_NUMBER() OVER (
            PARTITION BY upper(btrim(s.employee_id)), s.checkpoint_date
            ORDER BY s.checkpoint_at ASC, s.sequence_no ASC, s.id ASC
          ) AS daily_seq
        FROM public.sales_checkpoints s
        WHERE s.checkpoint_date = v_today
          AND upper(coalesce(s.status, '')) <> 'DIBATALKAN'
          AND upper(coalesce(s.cancel_status, '')) <> 'DISETUJUI'
      ) sc
      LEFT JOIN public.karyawan k ON upper(btrim(k.employee_id)) = upper(btrim(sc.employee_id))
      WHERE (v_admin OR upper(btrim(coalesce(k.approval_line_id,''))) = upper(btrim(v_emp.employee_id)))
      ORDER BY sc.checkpoint_at DESC, sc.daily_seq DESC
      LIMIT 6
    ) latest_cp;
  END IF;

  RETURN jsonb_build_object(
    'ok', true,
    'period', jsonb_build_object('start_date', v_start, 'end_date', v_end),
    'hybrid_expense', jsonb_build_object('transport', v_transport, 'entertain', v_entertain),
    'outside_incentive', jsonb_build_object('area_1', v_area1, 'area_2', v_area2, 'area_3', v_area3, 'area_4', v_area4, 'area_lain', v_arealain),
    'absent_today', v_absent,
    'sales_checkpoints_today', jsonb_build_object(
      'date', v_today,
      'total', coalesce(v_cp_total, 0),
      'sales_count', coalesce(v_cp_sales_count, 0),
      'recent', coalesce(v_cp_recent, '[]'::jsonb)
    )
  );
END;
$$;

REVOKE ALL ON FUNCTION public.hr_get_dashboard_panels(text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.hr_get_dashboard_panels(text) TO anon, authenticated, service_role;

-- Catat ke ledger hris_feature_migrations
DO $$
BEGIN
  IF to_regclass('public.hris_feature_migrations') IS NOT NULL THEN
    INSERT INTO public.hris_feature_migrations (migration_key, applied_at, notes)
    VALUES (
      '20261207_employee_sync_and_checkpoint_cancellations',
      now(),
      'Sinkronisasi edit profil karyawan lengkap (rh_save_employee_profile) serta status & pembatalan Checkpoint Sales'
    )
    ON CONFLICT (migration_key) DO UPDATE
      SET applied_at = EXCLUDED.applied_at,
          notes = EXCLUDED.notes;
  END IF;
END
$$;

NOTIFY pgrst, 'reload schema';
