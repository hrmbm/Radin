-- Migration: 20261210_checkpoint_mo_ci_audit_sync_and_area_rules.sql
-- Tujuan:
--   1. Memecah Checkpoint menjadi Checkpoint MO ('MO') dan Checkpoint CI ('CI'),
--      tanpa alur persetujuan (otomatis DISETUJUI, batal langsung oleh pemilik/admin,
--      hilang dari antrean approval & digest 10:00 WIB).
--   2. Mendukung Remarks dropdown MO dan Remarks teks bebas CI (tanpa transport_mode wajib pada CI).
--   3. Memperbarui hris_incentive_calculate:
--      - Aturan izin Clock In & Clock Out beda area per karyawan (rh_app_rules.employeeDiffClockOutArea)
--        dan penggantian hak Kantor (Uang Makan & Transport) menjadi hak Dinas Luar Area X.
--      - Ekstra Transport PM (homebase non-Pasuruan) saat mampir di Kantor Pasuruan
--        baik via Clock In / Clock Out maupun via Checkpoint (MO/CI).

-- ============================================================================
-- 1. Skema public.sales_checkpoints: tambah checkpoint_type & longgarkan transport_mode
-- ============================================================================
DO $$
DECLARE
  v_con record;
BEGIN
  IF to_regclass('public.sales_checkpoints') IS NOT NULL THEN
    ALTER TABLE public.sales_checkpoints
      ADD COLUMN IF NOT EXISTS checkpoint_type text NOT NULL DEFAULT 'MO';

    FOR v_con IN
      SELECT conname
      FROM pg_constraint
      WHERE conrelid = 'public.sales_checkpoints'::regclass
        AND contype = 'c'
        AND pg_get_constraintdef(oid) ~* 'transport_mode|checkpoint_type'
    LOOP
      EXECUTE format('ALTER TABLE public.sales_checkpoints DROP CONSTRAINT IF EXISTS %I', v_con.conname);
    END LOOP;

    ALTER TABLE public.sales_checkpoints
      ALTER COLUMN transport_mode SET DEFAULT '-';

    UPDATE public.sales_checkpoints
    SET transport_mode = '-'
    WHERE NULLIF(BTRIM(COALESCE(transport_mode, '')), '') IS NULL;

    UPDATE public.sales_checkpoints
    SET checkpoint_type = 'MO'
    WHERE UPPER(BTRIM(COALESCE(checkpoint_type, ''))) NOT IN ('MO', 'CI');

    -- Hapus status pending approval pada data checkpoint lama karena checkpoint tidak memerlukan approval
    UPDATE public.sales_checkpoints
    SET
      status = 'DISETUJUI',
      status_atasan = 'DISETUJUI',
      status_hr = 'DISETUJUI',
      atasan_note = COALESCE(NULLIF(BTRIM(atasan_note), ''), NULL)
    WHERE UPPER(COALESCE(status, '')) IN ('PENDING_ATASAN', 'PENDING_HR')
      AND UPPER(COALESCE(cancel_status, '')) NOT IN ('PENDING_ATASAN', 'PENDING_HR', 'DISETUJUI');

    ALTER TABLE public.sales_checkpoints
      ADD CONSTRAINT sales_checkpoints_checkpoint_type_check
      CHECK (checkpoint_type IN ('MO', 'CI'));

    ALTER TABLE public.sales_checkpoints
      ADD CONSTRAINT sales_checkpoints_transport_mode_check
      CHECK (transport_mode IN ('Mobil', 'Motor', 'Umum', '-', ''));

    CREATE INDEX IF NOT EXISTS idx_sales_checkpoints_type_date_emp
      ON public.sales_checkpoints (checkpoint_type, checkpoint_date DESC, employee_id);
  END IF;
END
$$;

-- ============================================================================
-- 2. RPC Checkpoint MO & CI (Otomatis DISETUJUI, Tanpa Approval)
-- ============================================================================
DROP FUNCTION IF EXISTS public.rh_submit_checkpoint(
  text, text, double precision, double precision, double precision, text, text, text, text, text, text
);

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
  p_phone text DEFAULT '',
  p_checkpoint_type text DEFAULT 'MO'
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
  v_prev_coord text;
  v_type text := upper(btrim(coalesce(p_checkpoint_type, 'MO')));
  v_start text := btrim(coalesce(p_start_from, ''));
  v_mode text := btrim(coalesce(p_transport_mode, ''));
  v_remarks text := btrim(coalesce(p_remarks, ''));
  v_note text := btrim(coalesce(p_note, ''));
  v_firm text := btrim(coalesce(p_company_firm, ''));
  v_pic text := btrim(coalesce(p_pic_client, ''));
  v_phone text := btrim(coalesce(p_phone, ''));
  v_mgr text;
  v_coord text;
  v_row public.sales_checkpoints%ROWTYPE;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_emp_key := upper(btrim(v_emp.employee_id));

  IF v_type NOT IN ('MO', 'CI') THEN
    v_type := 'MO';
  END IF;

  IF p_lat IS NULL OR p_lon IS NULL OR abs(p_lat) > 90 OR abs(p_lon) > 180 OR (p_lat = 0 AND p_lon = 0) THEN
    RAISE EXCEPTION 'Koordinat GPS Tiba di wajib valid.' USING ERRCODE = '22023';
  END IF;

  IF v_type = 'CI' THEN
    v_mode := '-';
    IF v_remarks = '' THEN
      RAISE EXCEPTION 'Kolom Remarks wajib diisi.' USING ERRCODE = '22023';
    END IF;
    v_note := '';
    v_firm := '';
    v_pic := '';
    v_phone := '';
  ELSE
    IF v_mode = '' OR lower(v_mode) IN ('pilih', 'pilih...') THEN
      RAISE EXCEPTION 'Pilih Mode Transport terlebih dahulu.' USING ERRCODE = '22023';
    END IF;
    IF v_mode NOT IN ('Mobil', 'Motor', 'Umum') THEN
      RAISE EXCEPTION 'Mode Transport harus Mobil, Motor, atau Umum.' USING ERRCODE = '22023';
    END IF;
    IF v_remarks = '' OR lower(v_remarks) IN ('pilih', 'pilih...') THEN
      RAISE EXCEPTION 'Pilih Remarks Checkpoint MO terlebih dahulu.' USING ERRCODE = '22023';
    END IF;
  END IF;

  v_mgr := NULLIF(BTRIM(coalesce(v_emp.approval_line_id, '')), '');
  v_coord := trim(to_char(p_lat, 'FM990.000000')) || ', ' || trim(to_char(p_lon, 'FM990.000000'));

  PERFORM pg_advisory_xact_lock(hashtext('sales_checkpoint_daily:' || v_type || ':' || v_emp_key || ':' || v_today::text));

  SELECT COALESCE(
           NULLIF(btrim(sc.arrived_coord), ''),
           CASE
             WHEN sc.latitude IS NOT NULL AND sc.longitude IS NOT NULL AND NOT (sc.latitude = 0 AND sc.longitude = 0)
             THEN trim(to_char(sc.latitude, 'FM990.000000')) || ', ' || trim(to_char(sc.longitude, 'FM990.000000'))
             ELSE NULL
           END
         )
  INTO v_prev_coord
  FROM public.sales_checkpoints sc
  WHERE upper(btrim(sc.employee_id)) = v_emp_key
    AND sc.checkpoint_date = v_today
    AND upper(coalesce(sc.checkpoint_type, 'MO')) = v_type
    AND upper(coalesce(sc.status, '')) <> 'DIBATALKAN'
    AND upper(coalesce(sc.cancel_status, '')) <> 'DISETUJUI'
  ORDER BY sc.checkpoint_at DESC NULLS LAST, sc.sequence_no DESC NULLS LAST, sc.created_at DESC NULLS LAST
  LIMIT 1;

  IF NULLIF(btrim(coalesce(v_prev_coord, '')), '') IS NOT NULL THEN
    v_start := btrim(v_prev_coord);
  END IF;

  IF v_start = '' THEN
    RAISE EXCEPTION 'Kolom Start dari wajib diisi.' USING ERRCODE = '22023';
  END IF;

  SELECT COALESCE(MAX(sc.sequence_no), 0) + 1
  INTO v_next_seq
  FROM public.sales_checkpoints sc
  WHERE upper(btrim(sc.employee_id)) = v_emp_key
    AND sc.checkpoint_date = v_today
    AND upper(coalesce(sc.checkpoint_type, 'MO')) = v_type
    AND upper(coalesce(sc.status, '')) <> 'DIBATALKAN'
    AND upper(coalesce(sc.cancel_status, '')) <> 'DISETUJUI';

  INSERT INTO public.sales_checkpoints (
    checkpoint_type,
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
    v_type,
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
    'DISETUJUI',
    'DISETUJUI',
    'DISETUJUI',
    v_mgr
  )
  RETURNING * INTO v_row;

  RETURN jsonb_build_object(
    'ok', true,
    'id', v_row.id,
    'checkpoint_type', v_row.checkpoint_type,
    'nomor', lpad(v_row.sequence_no::text, 4, '0'),
    'sequence_no', v_row.sequence_no,
    'message', CASE WHEN v_type = 'CI' THEN 'Checkpoint CI berhasil dicatat.' ELSE 'Checkpoint MO berhasil dicatat.' END,
    'checkpoint', jsonb_build_object(
      'id', v_row.id,
      'checkpoint_type', v_row.checkpoint_type,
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

REVOKE ALL ON FUNCTION public.rh_submit_checkpoint(text, text, double precision, double precision, double precision, text, text, text, text, text, text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_submit_checkpoint(text, text, double precision, double precision, double precision, text, text, text, text, text, text, text) TO anon, authenticated, service_role;

-- Pembatalan langsung (tanpa approval) oleh pemilik atau HR/Admin/Superadmin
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
  v_role text;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_role := upper(btrim(coalesce(v_emp.role, '')));
  PERFORM set_config('app.employee_id', COALESCE(v_emp.employee_id::text, ''), true);
  PERFORM set_config('app.hris_role', COALESCE(v_emp.role, ''), true);

  SELECT * INTO v_row
  FROM public.sales_checkpoints
  WHERE id::text = btrim(coalesce(p_id, ''))
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Data checkpoint tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  IF upper(btrim(v_row.employee_id)) <> upper(btrim(v_emp.employee_id))
     AND v_role NOT IN ('SUPERADMIN', 'ADMIN', 'HR') THEN
    RAISE EXCEPTION 'Anda hanya dapat membatalkan checkpoint milik sendiri.' USING ERRCODE = '42501';
  END IF;

  IF upper(coalesce(v_row.status, '')) IN ('DIBATALKAN', 'CANCELLED')
     OR upper(coalesce(v_row.cancel_status, '')) = 'DISETUJUI' THEN
    RAISE EXCEPTION 'Checkpoint sudah dibatalkan.' USING ERRCODE = '22023';
  END IF;

  UPDATE public.sales_checkpoints
  SET
    status = 'DIBATALKAN',
    status_atasan = 'DIBATALKAN',
    status_hr = 'DIBATALKAN',
    cancel_status = 'DISETUJUI',
    cancelled_at = now()
  WHERE id = v_row.id;

  RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'message', 'Checkpoint berhasil dibatalkan.');
END;
$$;

REVOKE ALL ON FUNCTION public.rh_cancel_checkpoint_request(text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_cancel_checkpoint_request(text, text) TO anon, authenticated, service_role;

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
BEGIN
  RETURN public.rh_cancel_checkpoint_request(p_token, p_id);
END;
$$;

REVOKE ALL ON FUNCTION public.rh_request_checkpoint_cancellation(text, text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_request_checkpoint_cancellation(text, text, text) TO anon, authenticated, service_role;

-- Antrean checkpoint approval dikosongkan sepenuhnya (Req #5)
CREATE OR REPLACE FUNCTION public.rh_get_pending_checkpoint_approvals(p_token text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
BEGIN
  PERFORM public.session_karyawan(p_token);
  RETURN jsonb_build_object('ok', true, 'records', '[]'::jsonb);
END;
$$;

REVOKE ALL ON FUNCTION public.rh_get_pending_checkpoint_approvals(text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_get_pending_checkpoint_approvals(text) TO anon, authenticated, service_role;

DROP FUNCTION IF EXISTS public.rh_get_my_checkpoints(text, date, date);

CREATE OR REPLACE FUNCTION public.rh_get_my_checkpoints(
  p_token text,
  p_start_date date DEFAULT NULL,
  p_end_date date DEFAULT NULL,
  p_checkpoint_type text DEFAULT NULL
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
  v_type text := NULLIF(upper(btrim(coalesce(p_checkpoint_type, ''))), '');
  v_rows jsonb := '[]'::jsonb;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF v_type IS NOT NULL AND v_type NOT IN ('MO', 'CI') THEN
    v_type := NULL;
  END IF;

  SELECT coalesce(jsonb_agg(item ORDER BY item_date DESC, item_at DESC, item_seq DESC), '[]'::jsonb)
  INTO v_rows
  FROM (
    SELECT
      sc.checkpoint_date AS item_date,
      sc.daily_seq AS item_seq,
      sc.checkpoint_at AS item_at,
      jsonb_build_object(
        'id', sc.id,
        'checkpoint_type', coalesce(sc.checkpoint_type, 'MO'),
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
        'cancel_status', sc.cancel_status,
        'cancel_reason', sc.cancel_reason,
        'cancelled_at', sc.cancelled_at
      ) AS item
    FROM (
      SELECT
        s.*,
        (upper(coalesce(s.status, '')) IN ('DIBATALKAN', 'CANCELLED') OR upper(coalesce(s.cancel_status, '')) = 'DISETUJUI') AS is_cancelled,
        CASE
          WHEN upper(coalesce(s.status, '')) IN ('DIBATALKAN', 'CANCELLED') OR upper(coalesce(s.cancel_status, '')) = 'DISETUJUI' THEN 0
          ELSE ROW_NUMBER() OVER (
            PARTITION BY upper(btrim(s.employee_id)), s.checkpoint_date, coalesce(s.checkpoint_type, 'MO'),
              (upper(coalesce(s.status, '')) IN ('DIBATALKAN', 'CANCELLED') OR upper(coalesce(s.cancel_status, '')) = 'DISETUJUI')
            ORDER BY s.checkpoint_at ASC, s.sequence_no ASC, s.id ASC
          )
        END AS daily_seq
      FROM public.sales_checkpoints s
      WHERE upper(btrim(s.employee_id)) = upper(btrim(v_emp.employee_id))
        AND s.checkpoint_date BETWEEN v_from AND v_to
        AND (v_type IS NULL OR upper(coalesce(s.checkpoint_type, 'MO')) = v_type)
    ) sc
  ) q;

  RETURN jsonb_build_object(
    'ok', true,
    'from', v_from,
    'to', v_to,
    'checkpoint_type', v_type,
    'records', v_rows
  );
END;
$$;

REVOKE ALL ON FUNCTION public.rh_get_my_checkpoints(text, date, date, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_get_my_checkpoints(text, date, date, text) TO anon, authenticated, service_role;

DROP FUNCTION IF EXISTS public.rh_get_sales_checkpoints(text, date, date, text);

CREATE OR REPLACE FUNCTION public.rh_get_sales_checkpoints(
  p_token text,
  p_start_date date DEFAULT NULL,
  p_end_date date DEFAULT NULL,
  p_employee_id text DEFAULT NULL,
  p_checkpoint_type text DEFAULT NULL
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
  v_type text := nullif(upper(btrim(coalesce(p_checkpoint_type, ''))), '');
  v_can_view boolean := false;
  v_rows jsonb := '[]'::jsonb;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_role := upper(btrim(coalesce(v_emp.role, '')));
  IF v_type IS NOT NULL AND v_type NOT IN ('MO', 'CI') THEN
    v_type := NULL;
  END IF;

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
        'checkpoint_type', coalesce(sc.checkpoint_type, 'MO'),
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
        'cancel_status', sc.cancel_status,
        'cancel_reason', sc.cancel_reason,
        'cancelled_at', sc.cancelled_at
      ) AS item
    FROM (
      SELECT
        s.*,
        (upper(coalesce(s.status, '')) IN ('DIBATALKAN', 'CANCELLED') OR upper(coalesce(s.cancel_status, '')) = 'DISETUJUI') AS is_cancelled,
        CASE
          WHEN upper(coalesce(s.status, '')) IN ('DIBATALKAN', 'CANCELLED') OR upper(coalesce(s.cancel_status, '')) = 'DISETUJUI' THEN 0
          ELSE ROW_NUMBER() OVER (
            PARTITION BY upper(btrim(s.employee_id)), s.checkpoint_date, coalesce(s.checkpoint_type, 'MO'),
              (upper(coalesce(s.status, '')) IN ('DIBATALKAN', 'CANCELLED') OR upper(coalesce(s.cancel_status, '')) = 'DISETUJUI')
            ORDER BY s.checkpoint_at ASC, s.sequence_no ASC, s.id ASC
          )
        END AS daily_seq
      FROM public.sales_checkpoints s
      WHERE s.checkpoint_date BETWEEN v_from AND v_to
        AND (v_filter_emp IS NULL OR upper(btrim(s.employee_id)) = v_filter_emp)
        AND (v_type IS NULL OR upper(coalesce(s.checkpoint_type, 'MO')) = v_type)
    ) sc
    LEFT JOIN public.karyawan k
      ON upper(btrim(k.employee_id)) = upper(btrim(sc.employee_id))
  ) q;

  RETURN jsonb_build_object(
    'ok', true,
    'from', v_from,
    'to', v_to,
    'checkpoint_type', v_type,
    'records', v_rows
  );
END;
$$;

REVOKE ALL ON FUNCTION public.rh_get_sales_checkpoints(text, date, date, text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_get_sales_checkpoints(text, date, date, text, text) TO anon, authenticated, service_role;

-- ============================================================================
-- 3. Digest 10:00 WIB: Checkpoint tidak masuk notifikasi antrean approval
-- ============================================================================
CREATE OR REPLACE FUNCTION public.rh_collect_daily_approver_digests(
  p_digest_date date DEFAULT ((timezone('Asia/Jakarta', now()))::date),
  p_force boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_date date := COALESCE(p_digest_date, (timezone('Asia/Jakarta', now()))::date);
  v_digests jsonb := '[]'::jsonb;
  v_emp RECORD;
  v_actor text;
  v_role text;
  v_delegators text[];
  v_is_super_eff boolean;
  v_abs integer;
  v_cuti integer;
  v_reim integer;
  v_cp integer := 0;
  v_total integer;
  v_parts text[];
  v_title text;
  v_body text;
  v_subs jsonb;
  v_inserted_id uuid;
BEGIN
  FOR v_emp IN
    SELECT k.employee_id, k.nama, upper(btrim(coalesce(k.role, ''))) AS role
    FROM public.karyawan k
    WHERE upper(btrim(coalesce(k.status_akun, ''))) = 'AKTIF'
  LOOP
    v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
    v_role := v_emp.role;
    IF v_actor = '' OR v_role NOT IN ('KARYAWAN', 'SUPERADMIN') THEN
      CONTINUE;
    END IF;

    v_delegators := public.rh_delegators_for_actor(v_actor, v_date);
    v_is_super_eff := (v_role = 'SUPERADMIN') OR public.rh_actor_has_superadmin_delegation(v_actor, v_date);

    IF NOT v_is_super_eff
       AND coalesce(array_length(v_delegators, 1), 0) = 0
       AND NOT EXISTS (
         SELECT 1
         FROM public.karyawan sub
         WHERE upper(btrim(coalesce(sub.status_akun, ''))) = 'AKTIF'
           AND upper(btrim(coalesce(sub.approval_line_id, ''))) = v_actor
           AND upper(btrim(coalesce(sub.employee_id, ''))) <> v_actor
       ) THEN
      CONTINUE;
    END IF;

    SELECT count(*)::integer INTO v_abs
    FROM public.absensi a
    LEFT JOIN public.karyawan ak ON ak.employee_id = a.employee_id
    WHERE a.status_approval IN ('PENDING_ATASAN', 'PENDING_HR')
      AND upper(btrim(coalesce(a.employee_id, ''))) <> v_actor
      AND (
        (a.status_approval = 'PENDING_ATASAN'
          AND (
            upper(btrim(coalesce(a.atasan_id, ak.approval_line_id, ''))) = v_actor
            OR upper(btrim(coalesce(a.atasan_id, ak.approval_line_id, ''))) = ANY(v_delegators)
          ))
        OR (a.status_approval = 'PENDING_HR' AND v_is_super_eff)
      );

    SELECT count(*)::integer INTO v_cuti
    FROM public.pengajuan_cuti c
    JOIN public.karyawan ck ON ck.employee_id = c.employee_id
    WHERE upper(btrim(coalesce(c.employee_id, ''))) <> v_actor
      AND c.cancelled_at IS NULL
      AND (
        (upper(coalesce(c.cancel_status, '')) = 'PENDING_ATASAN'
          AND (
            upper(btrim(coalesce(ck.approval_line_id, ''))) = v_actor
            OR upper(btrim(coalesce(ck.approval_line_id, ''))) = ANY(v_delegators)
          ))
        OR (upper(coalesce(c.cancel_status, '')) = 'PENDING_HR' AND v_is_super_eff)
        OR (
          coalesce(btrim(c.cancel_status), '') = ''
          AND (
            (c.status_atasan = 'PENDING'
              AND (
                upper(btrim(coalesce(ck.approval_line_id, ''))) = v_actor
                OR upper(btrim(coalesce(ck.approval_line_id, ''))) = ANY(v_delegators)
              ))
            OR (c.status_atasan = 'DISETUJUI' AND c.status_hr = 'PENDING' AND v_is_super_eff)
          )
        )
      );

    SELECT count(*)::integer INTO v_reim
    FROM public.hr_reimbursement_requests r
    JOIN public.karyawan rk ON rk.employee_id = r.employee_id
    WHERE upper(btrim(coalesce(r.employee_id, ''))) <> v_actor
      AND r.cancelled_at IS NULL
      AND upper(coalesce(r.status, '')) NOT IN ('DISETUJUI', 'APPROVED', 'DITOLAK_ATASAN', 'DITOLAK_HR', 'DIBATALKAN', 'CANCELLED')
      AND (upper(coalesce(rk.job_code, '')) = 'HYBRID' OR upper(coalesce(rk.role, '')) = 'SUPERADMIN')
      AND (
        (
          (upper(coalesce(r.cancel_status, '')) = 'PENDING_ATASAN' OR upper(coalesce(r.status, '')) = 'PENDING_CANCEL_ATASAN')
          AND (
            upper(btrim(coalesce(rk.approval_line_id, ''))) = v_actor
            OR upper(btrim(coalesce(rk.approval_line_id, ''))) = ANY(v_delegators)
          )
        )
        OR (
          (upper(coalesce(r.cancel_status, '')) = 'PENDING_HR' OR upper(coalesce(r.status, '')) = 'PENDING_CANCEL_HR')
          AND v_is_super_eff
        )
        OR (
          coalesce(btrim(r.cancel_status), '') = ''
          AND (
            (r.status = 'PENDING_ATASAN'
              AND (
                upper(btrim(coalesce(rk.approval_line_id, ''))) = v_actor
                OR upper(btrim(coalesce(rk.approval_line_id, ''))) = ANY(v_delegators)
              ))
            OR (r.status = 'PENDING_HR' AND v_is_super_eff)
          )
        )
      );

    v_cp := 0;
    v_total := coalesce(v_abs, 0) + coalesce(v_cuti, 0) + coalesce(v_reim, 0);
    IF v_total <= 0 THEN
      CONTINUE;
    END IF;

    v_parts := '{}'::text[];
    IF v_abs > 0 THEN v_parts := array_append(v_parts, v_abs || ' Presensi'); END IF;
    IF v_cuti > 0 THEN v_parts := array_append(v_parts, v_cuti || ' Time Off'); END IF;
    IF v_reim > 0 THEN v_parts := array_append(v_parts, v_reim || ' Reimbursement'); END IF;

    v_title := 'Ada ' || v_total || ' Pengajuan yang menunggu Approval Anda';
    v_body := array_to_string(v_parts, ' · ') || ' — Ketuk untuk meninjau & memproses persetujuan.';

    v_inserted_id := NULL;
    IF p_force THEN
      INSERT INTO public.hris_approval_digest_logs (
        digest_date, employee_id, pending_total,
        absensi_count, cuti_count, reimbursement_count, checkpoint_count,
        title, body
      ) VALUES (
        v_date, v_emp.employee_id, v_total,
        v_abs, v_cuti, v_reim, 0,
        v_title, v_body
      )
      ON CONFLICT (digest_date, employee_id)
      DO UPDATE SET
        pending_total = EXCLUDED.pending_total,
        absensi_count = EXCLUDED.absensi_count,
        cuti_count = EXCLUDED.cuti_count,
        reimbursement_count = EXCLUDED.reimbursement_count,
        checkpoint_count = 0,
        title = EXCLUDED.title,
        body = EXCLUDED.body,
        created_at = now()
      RETURNING id INTO v_inserted_id;
    ELSE
      INSERT INTO public.hris_approval_digest_logs (
        digest_date, employee_id, pending_total,
        absensi_count, cuti_count, reimbursement_count, checkpoint_count,
        title, body
      ) VALUES (
        v_date, v_emp.employee_id, v_total,
        v_abs, v_cuti, v_reim, 0,
        v_title, v_body
      )
      ON CONFLICT (digest_date, employee_id) DO NOTHING
      RETURNING id INTO v_inserted_id;
    END IF;

    IF v_inserted_id IS NULL THEN
      CONTINUE;
    END IF;

    SELECT coalesce(jsonb_agg(jsonb_build_object(
      'id', s.id,
      'endpoint', s.endpoint,
      'p256dh', s.p256dh,
      'auth', s.auth
    )), '[]'::jsonb)
    INTO v_subs
    FROM public.hris_push_subscriptions s
    WHERE upper(btrim(coalesce(s.employee_id, ''))) = v_actor
      AND s.is_active = true;

    v_digests := v_digests || jsonb_build_object(
      'log_id', v_inserted_id,
      'digest_date', v_date,
      'employee_id', v_emp.employee_id,
      'nama', v_emp.nama,
      'pending_total', v_total,
      'title', v_title,
      'body', v_body,
      'subscriptions', v_subs
    );
  END LOOP;

  RETURN jsonb_build_object(
    'ok', true,
    'digest_date', v_date,
    'count', jsonb_array_length(v_digests),
    'digests', v_digests
  );
END;
$function$;

-- ============================================================================
-- 4. Perhitungan Insentif: Sinkronisasi Beda Area Clock-In/Out & PM Pasuruan (Absensi + Checkpoint)
-- ============================================================================
ALTER TABLE IF EXISTS public.incentive_employee_exclusions
  ADD COLUMN IF NOT EXISTS excluded_components jsonb NOT NULL DEFAULT '["ALL"]'::jsonb;

UPDATE public.incentive_employee_exclusions
SET excluded_components = '["ALL"]'::jsonb
WHERE is_excluded = true
  AND (
    excluded_components IS NULL
    OR jsonb_typeof(excluded_components) <> 'array'
    OR jsonb_array_length(excluded_components) = 0
  );

ALTER TABLE IF EXISTS public.sales_checkpoints
  ADD COLUMN IF NOT EXISTS checkpoint_type text NOT NULL DEFAULT 'MO',
  ADD COLUMN IF NOT EXISTS status text NOT NULL DEFAULT 'DISETUJUI',
  ADD COLUMN IF NOT EXISTS cancel_status text,
  ADD COLUMN IF NOT EXISTS checkpoint_date date,
  ADD COLUMN IF NOT EXISTS checkpoint_at timestamptz,
  ADD COLUMN IF NOT EXISTS created_at timestamptz DEFAULT now(),
  ADD COLUMN IF NOT EXISTS note text DEFAULT '';

UPDATE public.sales_checkpoints
SET checkpoint_date = COALESCE(
  checkpoint_date,
  (timezone('Asia/Jakarta', COALESCE(checkpoint_at, created_at, now())))::date
)
WHERE checkpoint_date IS NULL;

CREATE OR REPLACE FUNCTION public.hris_incentive_calculate(
  p_start_date date,
  p_end_date date,
  p_employee_id text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
SET statement_timeout TO '60s'
AS $$
DECLARE
  v_formula public.incentive_formula_versions%ROWTYPE;
  v_records jsonb;
  v_cfg jsonb;
  v_app_rules jsonb := '{}'::jsonb;
  v_diff_area_map jsonb := '{}'::jsonb;
  v_global_diff_allowed boolean := false;
  v_reimbursement_entertain_limit numeric(14,2) := 0;
  v_reimbursement_transport_limit numeric(14,2) := 0;
  v_pm_pasuruan_rate numeric := 0;
  v_family_trip_rate numeric := 360000;
  v_today_wib date := (timezone('Asia/Jakarta', now()))::date;
  v_is_period_ended boolean := false;
BEGIN
  IF p_start_date IS NULL OR p_end_date IS NULL OR p_start_date > p_end_date
     OR (p_end_date - p_start_date) > 62 THEN
    RAISE EXCEPTION 'Rentang periode insentif tidak valid (maksimal 63 hari inklusif).' USING ERRCODE = '22023';
  END IF;
  v_is_period_ended := (v_today_wib >= p_end_date);

  SELECT * INTO v_formula
  FROM public.incentive_formula_versions
  WHERE effective_from <= p_end_date
  ORDER BY effective_from DESC, version_no DESC
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Belum ada formula yang efektif untuk periode ini. Simpan formula backend terlebih dahulu.' USING ERRCODE = 'P0002';
  END IF;
  v_cfg := v_formula.config;

  IF to_regclass('public.rh_app_rules') IS NOT NULL THEN
    SELECT COALESCE(rules, '{}'::jsonb)
    INTO v_app_rules
    FROM public.rh_app_rules
    WHERE id = 'default'
    LIMIT 1;
  END IF;
  v_diff_area_map := COALESCE(v_app_rules->'employeeDiffClockOutArea', '{}'::jsonb);
  IF jsonb_typeof(v_diff_area_map) <> 'object' THEN
    v_diff_area_map := '{}'::jsonb;
  END IF;
  v_global_diff_allowed := NOT COALESCE((v_app_rules->'attendancePolicy'->>'lockClockOutAreaToClockIn')::boolean, false);

  IF nullif(btrim(coalesce(v_cfg->>'extra_transport_pm_pasuruan', '')), '') IS NOT NULL THEN
    v_pm_pasuruan_rate := greatest(0, (v_cfg->>'extra_transport_pm_pasuruan')::numeric);
  ELSIF nullif(btrim(coalesce(v_cfg->'extras'->>'extra_transport', '')), '') IS NOT NULL THEN
    v_pm_pasuruan_rate := greatest(0, (v_cfg->'extras'->>'extra_transport')::numeric);
  END IF;

  IF nullif(btrim(coalesce(v_cfg->>'family_trip_amount', '')), '') IS NOT NULL THEN
    v_family_trip_rate := greatest(0, (v_cfg->>'family_trip_amount')::numeric);
  ELSIF nullif(btrim(coalesce(v_cfg->'extras'->>'family_trip', '')), '') IS NOT NULL THEN
    v_family_trip_rate := greatest(0, (v_cfg->'extras'->>'family_trip')::numeric);
  END IF;

  SELECT COALESCE(entertain_limit, 0), COALESCE(transport_limit, 0)
  INTO v_reimbursement_entertain_limit, v_reimbursement_transport_limit
  FROM public.incentive_reimbursement_limits WHERE id=1;

  WITH emp_exclusions AS (
    SELECT
      x.employee_id,
      x.is_excluded,
      CASE
        WHEN x.is_excluded IS NOT TRUE THEN '[]'::jsonb
        WHEN x.excluded_components IS NULL
          OR jsonb_typeof(x.excluded_components) <> 'array'
          OR jsonb_array_length(x.excluded_components) = 0 THEN '["ALL"]'::jsonb
        ELSE x.excluded_components
      END AS comps
    FROM public.incentive_employee_exclusions x
    WHERE x.is_excluded = true
  ), diff_area_emps AS (
    SELECT upper(btrim(key)) AS emp_key,
           (lower(btrim(value)) IN ('true','1','yes')) AS allowed
    FROM jsonb_each_text(v_diff_area_map)
  ), employees AS (
    SELECT
      k.employee_id, k.nama, k.branch, k.organization, k.job_position, k.job_code,
      k.bank_name, k.bank_account, k.join_date, k.contract_end_date,
      COALESCE(ex.comps, '[]'::jsonb) AS excluded_components,
      COALESCE(da.allowed, v_global_diff_allowed) AS allow_diff_clock_area
    FROM public.karyawan k
    LEFT JOIN emp_exclusions ex ON ex.employee_id = k.employee_id
    LEFT JOIN diff_area_emps da ON da.emp_key = upper(btrim(k.employee_id))
    WHERE k.status_akun = 'AKTIF'
      AND (p_employee_id IS NULL OR k.employee_id = p_employee_id)
      AND NOT COALESCE(ex.comps ? 'ALL', false)
  ), pasuruan_offices AS (
    SELECT lk.latitude, lk.longitude, GREATEST(COALESCE(lk.radius_m, 150), 150) AS radius_m
    FROM public.lokasi_kantor lk
    WHERE lk.status = 'AKTIF'
      AND regexp_replace(upper(btrim(coalesce(lk.branch,''))), '\s+', ' ', 'g') = 'PASURUAN'
      AND lk.latitude IS NOT NULL
      AND lk.longitude IS NOT NULL
  ), raw_events AS (
    SELECT a.*,
      substring(COALESCE(a.catatan,'') FROM '\[\[RHATT=(H|P[1-5]?|PL|SDL[1-5]|SDLL|DL[1-5]|DLL)\]\]') AS raw_rhatt_tag,
      public.rh_normalize_absensi_area(a.area, a.catatan, NULL, a.outside_location) AS norm_area
    FROM public.absensi a
    JOIN employees e ON e.employee_id = a.employee_id
    WHERE a.tanggal BETWEEN p_start_date AND p_end_date
  ), approved_period_leave AS (
    SELECT
      c.employee_id,
      c.kode_cuti,
      c.dinas_luar_sakit,
      c.area_sakit,
      c.tanggal_mulai,
      c.tanggal_selesai,
      c."timestamp",
      CASE
        WHEN c.kode_cuti = 'SDR' AND c.dinas_luar_sakit IS TRUE AND c.area_sakit IS NOT NULL
        THEN public.rh_normalize_absensi_area(c.area_sakit, NULL, NULL, TRUE)
        ELSE NULL::text
      END AS normalized_sick_area
    FROM public.pengajuan_cuti c
    JOIN employees e ON e.employee_id = c.employee_id
    WHERE c.status_atasan = 'DISETUJUI'
      AND c.status_hr = 'DISETUJUI'
      AND c.tanggal_mulai <= p_end_date
      AND c.tanggal_selesai >= p_start_date
  ), daily0 AS (
    SELECT
      a.employee_id::text AS employee_id,
      a.tanggal::date AS tanggal,
      bool_or(e.allow_diff_clock_area) AS allow_diff_clock_area,
      min(a.jam) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS clock_in,
      max(a.jam) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI')) AS clock_out,
      max(a.status_approval) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS clock_in_status,
      max(a.status_approval) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI')) AS clock_out_status,
      bool_or(a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS valid_clock_in,
      bool_or(a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI')) AS valid_clock_out,
      bool_or(a.status_approval IN ('VALID','DISETUJUI')) AS any_final,
      bool_or(a.status_approval IN ('PENDING_ATASAN','PENDING_HR')) AS has_pending,
      bool_or(a.status_approval IN ('DITOLAK_ATASAN','DITOLAK_HR','DITOLAK')) AS has_rejected,
      bool_or(a.outside_location) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS clock_in_outside,
      bool_or(a.outside_location) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI')) AS clock_out_outside,
      public.rh_normalize_absensi_area(
        max(a.area) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE AND a.area IS NOT NULL),
        max(a.catatan) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE),
        NULL,
        bool_or(a.outside_location) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI'))
      ) AS clock_in_area,
      public.rh_normalize_absensi_area(
        max(a.area) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE AND a.area IS NOT NULL),
        max(a.catatan) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE),
        NULL,
        bool_or(a.outside_location) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI'))
      ) AS clock_out_area,
      -- Aturan Req #13: apabila Clock In (misal Kantor/Area X) dan Clock Out di Area Y berbeda, Area Clock Out menggantikan Area sebelumnya bila berbeda.
      public.rh_normalize_absensi_area(
        COALESCE(
          max(a.area) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE AND a.area IS NOT NULL),
          max(a.area) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE AND a.area IS NOT NULL)
        ),
        COALESCE(
          max(a.catatan) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE),
          max(a.catatan) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI'))
        ),
        NULL,
        bool_or(a.outside_location) FILTER (WHERE a.status_approval IN ('VALID','DISETUJUI'))
      ) AS area,
      count(DISTINCT a.norm_area)
        FILTER (
          WHERE a.tipe IN ('MASUK','PULANG')
            AND a.status_approval IN ('VALID','DISETUJUI')
            AND a.outside_location IS TRUE
            AND a.norm_area IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')
        ) AS raw_area_count,
      CASE
        upper(coalesce(
          max(a.raw_rhatt_tag) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')),
          max(a.raw_rhatt_tag) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI')),
          ''
        ))
        WHEN 'P5' THEN 'PL'
        WHEN 'SDL5' THEN 'SDLL'
        WHEN 'DL5' THEN 'DLL'
        ELSE nullif(upper(coalesce(
          max(a.raw_rhatt_tag) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')),
          max(a.raw_rhatt_tag) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI')),
          ''
        )), '')
      END AS attendance_marker,
      max(a.punctuality_status) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS punctuality_status,
      max(a.scheduled_check_in_snapshot) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS scheduled_check_in,
      max(a.late_tolerance_minutes_snapshot) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS late_tolerance_minutes,
      COALESCE(
        max(a.branch_target) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')),
        max(a.branch_target) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI'))
      ) AS branch_target,
      count(*) AS event_count,
      string_agg(DISTINCT a.status_approval, ', ' ORDER BY a.status_approval) AS statuses
    FROM raw_events a
    JOIN employees e ON e.employee_id = a.employee_id
    GROUP BY a.employee_id, a.tanggal
  ), daily1 AS (
    SELECT d.*,
      CASE
        WHEN d.raw_area_count > 1 AND d.allow_diff_clock_area THEN 1::bigint
        ELSE d.raw_area_count
      END AS area_count
    FROM daily0 d
  ), period_calendar_base AS (
    SELECT e.employee_id, g.dt::date AS tanggal,
      COALESCE((
        SELECT bh.branch
        FROM public.attendance_employee_branch_history bh
        WHERE bh.employee_id=e.employee_id
          AND bh.effective_from<=g.dt::date
          AND (bh.effective_to IS NULL OR bh.effective_to>=g.dt::date)
        ORDER BY bh.effective_from DESC LIMIT 1
      ), NULLIF(BTRIM(e.branch),''), 'Pusat') AS day_branch
    FROM employees e
    CROSS JOIN LATERAL generate_series(p_start_date,p_end_date,interval '1 day') g(dt)
    WHERE (e.join_date IS NULL OR g.dt::date>=e.join_date)
      AND (e.contract_end_date IS NULL OR g.dt::date<=e.contract_end_date)
  ), resolved_day_types AS (
    SELECT
      u.tanggal,
      u.branch_key,
      public.attendance_resolved_day_type(u.tanggal, u.branch_sample) AS day_type
    FROM (
      SELECT
        b.tanggal,
        LOWER(BTRIM(b.day_branch)) AS branch_key,
        MIN(b.day_branch) AS branch_sample
      FROM period_calendar_base b
      GROUP BY b.tanggal, LOWER(BTRIM(b.day_branch))
    ) u
  ), sick_outside_days AS (
    SELECT c.employee_id::text AS employee_id, g.dt::date AS tanggal,
      FALSE AS allow_diff_clock_area,
      NULL::time AS clock_in, NULL::time AS clock_out,
      NULL::text AS clock_in_status, NULL::text AS clock_out_status,
      FALSE AS valid_clock_in, FALSE AS valid_clock_out, FALSE AS any_final,
      FALSE AS has_pending, FALSE AS has_rejected,
      FALSE AS clock_in_outside, FALSE AS clock_out_outside,
      NULL::text AS clock_in_area, NULL::text AS clock_out_area,
      c.normalized_sick_area::text AS area,
      1::bigint AS raw_area_count,
      1::bigint AS area_count,
      NULL::text AS attendance_marker, NULL::text AS punctuality_status,
      NULL::time AS scheduled_check_in, NULL::integer AS late_tolerance_minutes,
      NULL::text AS branch_target,
      0::bigint AS event_count, 'APPROVED_SDR_DL'::text AS statuses,
      TRUE AS sick_outside
    FROM approved_period_leave c
    CROSS JOIN LATERAL generate_series(GREATEST(c.tanggal_mulai, p_start_date), LEAST(c.tanggal_selesai, p_end_date), interval '1 day') g(dt)
    JOIN employees e ON e.employee_id=c.employee_id
    CROSS JOIN LATERAL (
      SELECT COALESCE((
        SELECT bh.branch
        FROM public.attendance_employee_branch_history bh
        WHERE bh.employee_id=c.employee_id
          AND bh.effective_from<=g.dt::date
          AND (bh.effective_to IS NULL OR bh.effective_to>=g.dt::date)
        ORDER BY bh.effective_from DESC LIMIT 1
      ), NULLIF(BTRIM(e.branch),''), 'Pusat') AS day_branch
    ) branch_at_day
    CROSS JOIN LATERAL (
      SELECT public.attendance_resolved_day_type(g.dt::date, branch_at_day.day_branch) AS day_type
    ) dt_resolved
    JOIN LATERAL (
      SELECT sr.is_workday
      FROM public.attendance_schedule_rules sr
      WHERE LOWER(BTRIM(sr.branch))=LOWER(BTRIM(branch_at_day.day_branch))
        AND sr.effective_from<=g.dt::date
        AND (sr.effective_to IS NULL OR sr.effective_to>=g.dt::date)
        AND (
          dt_resolved.day_type NOT IN ('SUNDAY','NATIONAL_HOLIDAY','DAY_OFF')
          OR (EXTRACT(ISODOW FROM g.dt::date)::integer=7 AND dt_resolved.day_type='WORKING_DAY')
        )
        AND (
          sr.day_of_week=EXTRACT(ISODOW FROM g.dt::date)::integer
          OR (EXTRACT(ISODOW FROM g.dt::date)::integer=7 AND dt_resolved.day_type='WORKING_DAY' AND sr.day_of_week BETWEEN 1 AND 6 AND sr.is_workday=TRUE)
        )
        AND NOT (
          EXTRACT(ISODOW FROM g.dt::date)::integer=7 AND dt_resolved.day_type='WORKING_DAY' AND sr.day_of_week=7 AND sr.is_workday=FALSE
        )
      ORDER BY CASE WHEN sr.day_of_week=EXTRACT(ISODOW FROM g.dt::date)::integer THEN 0 ELSE 1 END,
               sr.effective_from DESC,sr.day_of_week
      LIMIT 1
    ) schedule_for_day ON schedule_for_day.is_workday=TRUE
    WHERE c.kode_cuti='SDR' AND c.dinas_luar_sakit IS TRUE
      AND c.normalized_sick_area IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')
      AND NOT EXISTS (SELECT 1 FROM daily1 d WHERE d.employee_id=c.employee_id AND d.tanggal=g.dt::date)
  ), daily_seed AS (
    SELECT
      d.employee_id::text AS employee_id,
      d.tanggal::date AS tanggal,
      d.allow_diff_clock_area::boolean AS allow_diff_clock_area,
      d.clock_in::time AS clock_in,
      d.clock_out::time AS clock_out,
      d.clock_in_status::text AS clock_in_status,
      d.clock_out_status::text AS clock_out_status,
      d.valid_clock_in::boolean AS valid_clock_in,
      d.valid_clock_out::boolean AS valid_clock_out,
      d.any_final::boolean AS any_final,
      d.has_pending::boolean AS has_pending,
      d.has_rejected::boolean AS has_rejected,
      d.clock_in_outside::boolean AS clock_in_outside,
      d.clock_out_outside::boolean AS clock_out_outside,
      d.clock_in_area::text AS clock_in_area,
      d.clock_out_area::text AS clock_out_area,
      d.area::text AS area,
      d.raw_area_count::bigint AS raw_area_count,
      d.area_count::bigint AS area_count,
      d.attendance_marker::text AS attendance_marker,
      d.punctuality_status::text AS punctuality_status,
      d.scheduled_check_in::time AS scheduled_check_in,
      d.late_tolerance_minutes::integer AS late_tolerance_minutes,
      d.branch_target::text AS branch_target,
      d.event_count::bigint AS event_count,
      d.statuses::text AS statuses,
      EXISTS (
        SELECT 1 FROM approved_period_leave c
        WHERE c.employee_id=d.employee_id
          AND c.kode_cuti='SDR' AND c.dinas_luar_sakit IS TRUE AND c.area_sakit IS NOT NULL
          AND c.tanggal_mulai<=d.tanggal AND c.tanggal_selesai>=d.tanggal
      ) AS sick_outside,
      COALESCE(
        (SELECT c.normalized_sick_area
         FROM approved_period_leave c
         WHERE c.employee_id=d.employee_id
           AND c.kode_cuti='SDR' AND c.dinas_luar_sakit IS TRUE AND c.area_sakit IS NOT NULL
           AND c.tanggal_mulai<=d.tanggal AND c.tanggal_selesai>=d.tanggal
         ORDER BY c.tanggal_mulai DESC, c."timestamp" DESC LIMIT 1),
        d.area
      )::text AS effective_area
    FROM daily1 d
    UNION ALL
    SELECT
      sd.employee_id::text AS employee_id,
      sd.tanggal::date AS tanggal,
      sd.allow_diff_clock_area::boolean AS allow_diff_clock_area,
      sd.clock_in::time AS clock_in,
      sd.clock_out::time AS clock_out,
      sd.clock_in_status::text AS clock_in_status,
      sd.clock_out_status::text AS clock_out_status,
      sd.valid_clock_in::boolean AS valid_clock_in,
      sd.valid_clock_out::boolean AS valid_clock_out,
      sd.any_final::boolean AS any_final,
      sd.has_pending::boolean AS has_pending,
      sd.has_rejected::boolean AS has_rejected,
      sd.clock_in_outside::boolean AS clock_in_outside,
      sd.clock_out_outside::boolean AS clock_out_outside,
      sd.clock_in_area::text AS clock_in_area,
      sd.clock_out_area::text AS clock_out_area,
      sd.area::text AS area,
      sd.raw_area_count::bigint AS raw_area_count,
      sd.area_count::bigint AS area_count,
      sd.attendance_marker::text AS attendance_marker,
      sd.punctuality_status::text AS punctuality_status,
      sd.scheduled_check_in::time AS scheduled_check_in,
      sd.late_tolerance_minutes::integer AS late_tolerance_minutes,
      sd.branch_target::text AS branch_target,
      sd.event_count::bigint AS event_count,
      sd.statuses::text AS statuses,
      sd.sick_outside::boolean AS sick_outside,
      sd.area::text AS effective_area
    FROM sick_outside_days sd
  ), day0 AS (
    SELECT d.*,
      CASE WHEN d.sick_outside THEN TRUE
           WHEN d.effective_area = 'Area Sekitar' THEN FALSE
           ELSE (coalesce(d.clock_in_outside,false) OR coalesce(d.clock_out_outside,false)) END AS outside_flag,
      EXISTS (
        SELECT 1 FROM approved_period_leave c
        WHERE c.employee_id=d.employee_id
          AND c.tanggal_mulai <= d.tanggal AND c.tanggal_selesai >= d.tanggal
          AND NOT (d.sick_outside AND c.kode_cuti='SDR' AND c.dinas_luar_sakit IS TRUE)
      ) AS timeoff_conflict
    FROM daily_seed d
  ), pm_pasuruan_daily AS (
    -- Req #14: PM berhomebase non-Pasuruan mampir ke Kantor Pasuruan via Clock In/Out ATAU Checkpoint
    SELECT emp_id AS employee_id, visit_date AS tanggal,
      string_agg(DISTINCT src, ' + ' ORDER BY src) AS pasuruan_source
    FROM (
      SELECT a.employee_id::text AS emp_id, a.tanggal::date AS visit_date, 'ABSENSI'::text AS src
      FROM raw_events a
      JOIN employees e ON e.employee_id=a.employee_id
      WHERE UPPER(COALESCE(e.job_code,''))='PM'
        AND regexp_replace(upper(btrim(coalesce(e.branch,''))), '\s+', ' ', 'g') <> 'PASURUAN'
        AND a.status_approval IN ('VALID','DISETUJUI')
        AND a.tipe IN ('MASUK','PULANG')
        AND (
          regexp_replace(upper(btrim(coalesce(a.branch_target,''))), '\s+', ' ', 'g') = 'PASURUAN'
          OR (
            COALESCE(a.outside_location, FALSE) = FALSE
            AND regexp_replace(upper(btrim(coalesce(a.catatan,''))), '\s+', ' ', 'g') ~* '\ypasuruan\y'
          )
          OR (
            a.latitude IS NOT NULL AND a.longitude IS NOT NULL
            AND EXISTS (
              SELECT 1 FROM pasuruan_offices po
              WHERE public.haversine_m(a.latitude, a.longitude, po.latitude, po.longitude) <= po.radius_m
            )
          )
        )
      UNION ALL
      SELECT e.employee_id::text AS emp_id, sc.checkpoint_date::date AS visit_date, 'CHECKPOINT'::text AS src
      FROM public.sales_checkpoints sc
      JOIN employees e ON upper(btrim(e.employee_id)) = upper(btrim(sc.employee_id))
      WHERE UPPER(COALESCE(e.job_code,''))='PM'
        AND regexp_replace(upper(btrim(coalesce(e.branch,''))), '\s+', ' ', 'g') <> 'PASURUAN'
        AND sc.checkpoint_date BETWEEN p_start_date AND p_end_date
        AND upper(coalesce(sc.status,'')) <> 'DIBATALKAN'
        AND upper(coalesce(sc.cancel_status,'')) <> 'DISETUJUI'
        AND (
          (
            sc.latitude IS NOT NULL AND sc.longitude IS NOT NULL
            AND EXISTS (
              SELECT 1 FROM pasuruan_offices po
              WHERE public.haversine_m(sc.latitude, sc.longitude, po.latitude, po.longitude) <= po.radius_m
            )
          )
          OR (
            coalesce(sc.start_from,'') || ' ' || coalesce(sc.remarks,'') || ' ' || coalesce(sc.note,'') || ' ' || coalesce(sc.company_firm,'')
            ~* '(kantor\s*pasuruan|\ypasuruan\y)'
          )
        )
    ) visits
    GROUP BY emp_id, visit_date
  ), classified AS (
    SELECT d.*,
      CASE
        WHEN d.sick_outside AND d.effective_area='Area 1' THEN 'SDR-DL1'
        WHEN d.sick_outside AND d.effective_area='Area 2' THEN 'SDR-DL2'
        WHEN d.sick_outside AND d.effective_area='Area 3' THEN 'SDR-DL3'
        WHEN d.sick_outside AND d.effective_area='Area 4' THEN 'SDR-DL4'
        WHEN d.sick_outside AND d.effective_area='Area Lain' THEN 'SDR-DLL'
        WHEN d.attendance_marker IS NOT NULL AND d.attendance_marker <> 'H' THEN d.attendance_marker
        WHEN d.effective_area = 'Area Sekitar' AND d.any_final THEN 'H'
        WHEN d.outside_flag AND d.effective_area='Area 1' THEN 'DL1'
        WHEN d.outside_flag AND d.effective_area='Area 2' THEN 'DL2'
        WHEN d.outside_flag AND d.effective_area='Area 3' THEN 'DL3'
        WHEN d.outside_flag AND d.effective_area='Area 4' THEN 'DL4'
        WHEN d.outside_flag AND d.effective_area='Area Lain' THEN 'DLL'
        WHEN d.any_final THEN 'H'
        ELSE '—'
      END AS attendance_code,
      CASE d.effective_area
        WHEN 'Area 1' THEN 'AREA 1' WHEN 'Area 2' THEN 'AREA 2'
        WHEN 'Area 3' THEN 'AREA 3' WHEN 'Area 4' THEN 'AREA 4'
        WHEN 'Area Lain' THEN 'AREA LAIN' ELSE NULL END AS area_rate_key,
      CASE
        WHEN d.punctuality_status IN ('EARLY','ON_TIME') THEN TRUE
        WHEN d.punctuality_status='LATE' THEN FALSE
        WHEN d.clock_in IS NOT NULL AND d.scheduled_check_in IS NOT NULL
          AND d.late_tolerance_minutes IS NOT NULL
          THEN d.clock_in <= (d.scheduled_check_in + make_interval(mins => d.late_tolerance_minutes))::time
        ELSE FALSE
      END AS on_time_by_snapshot
    FROM day0 d
  ), rated AS (
    SELECT c.*,
      UPPER(COALESCE(e.job_code,'')) AS emp_job_code,
      e.excluded_components,
      (UPPER(COALESCE(e.job_code,'')) IN ('HYBRID','WFA')) AS is_flexible_no_allowance,
      CASE WHEN NOT (e.excluded_components ? 'OUTSIDE') AND (
             c.sick_outside
             OR (c.attendance_code IN ('SDL1','SDL2','SDL3','SDL4','SDLL')
                 AND coalesce((v_cfg->'eligibility'->>'standby_as_outside')::boolean,true))
             OR (c.outside_flag AND c.attendance_code IN ('DL1','DL2','DL3','DL4','DLL'))
           )
        THEN NULLIF(v_cfg->'outside_rates'->c.area_rate_key->>upper(coalesce(e.job_code,'')),'')::numeric
        ELSE NULL END AS outside_rate,
      (NOT c.sick_outside AND (c.attendance_marker = 'P' OR c.attendance_marker IN ('P1','P2','P3','P4','PL'))) AS is_picket,
      (NOT c.sick_outside AND c.attendance_marker IN ('SDL1','SDL2','SDL3','SDL4','SDLL')) AS is_standby,
      (c.any_final AND NOT c.timeoff_conflict AND NOT c.sick_outside) AS attendance_eligible,
      -- Jika outside_flag=true (termasuk Clock In di Kantor lalu Clock Out di Area X), hak Transport & Uang Makan Kantor HILANG.
      (NOT (e.excluded_components ? 'TRANSPORT')
        AND c.any_final AND NOT c.timeoff_conflict AND NOT c.sick_outside AND NOT c.outside_flag
        AND UPPER(COALESCE(e.job_code,'')) NOT IN ('HYBRID','WFA')
        AND coalesce(c.attendance_marker,'') NOT IN ('P1','P2','P3','P4','PL','SDL1','SDL2','SDL3','SDL4','SDLL')) AS transport_eligible,
      (NOT (e.excluded_components ? 'PHONE')
        AND c.any_final AND NOT c.timeoff_conflict AND NOT c.sick_outside) AS phone_eligible,
      (NOT (e.excluded_components ? 'MEAL')
        AND c.valid_clock_in AND NOT c.timeoff_conflict AND NOT c.sick_outside AND NOT c.outside_flag
        AND UPPER(COALESCE(e.job_code,'')) NOT IN ('HYBRID','WFA')
        AND (
          NOT coalesce((v_cfg->'eligibility'->>'meal_saturday_only_field_leads')::boolean, true)
          OR EXTRACT(ISODOW FROM c.tanggal)::integer <> 6
          OR UPPER(COALESCE(e.job_code,'')) IN ('SS','SM','PM')
        )
        AND (
          NOT coalesce((v_cfg->'eligibility'->>'meal_requires_on_time')::boolean, true)
          OR c.on_time_by_snapshot
        )) AS meal_eligible,
      (NOT (e.excluded_components ? 'OUTSIDE')
        AND (c.sick_outside OR c.any_final) AND NOT c.timeoff_conflict AND (c.sick_outside OR c.area_count <= 1)
        AND (c.sick_outside OR c.outside_flag) AND c.area_rate_key IS NOT NULL
        AND (c.sick_outside OR c.attendance_code IN ('DL1','DL2','DL3','DL4','DLL')
          OR (c.attendance_code IN ('SDL1','SDL2','SDL3','SDL4','SDLL')
            AND coalesce((v_cfg->'eligibility'->>'standby_as_outside')::boolean,true)))) AS outside_eligible,
      CASE
        WHEN NOT (e.excluded_components ? 'PIKET')
         AND NOT c.sick_outside AND c.clock_in IS NOT NULL AND c.clock_out IS NOT NULL AND c.clock_out > c.clock_in
         AND c.clock_in_status IN ('VALID','DISETUJUI') AND c.clock_out_status IN ('VALID','DISETUJUI')
         AND NOT c.timeoff_conflict AND c.area_count <= 1
         AND ((c.attendance_marker='P' AND (NOT coalesce(c.clock_in_outside,false) OR c.effective_area='Area Sekitar'))
           OR (c.attendance_marker IN ('P1','P2','P3','P4','PL') AND coalesce(c.clock_in_outside,false)))
        THEN CASE
          WHEN floor(extract(epoch FROM (c.clock_out-c.clock_in))/3600)::integer >= coalesce((v_cfg->>'piket_min_hours')::integer,4)
          THEN least(coalesce((v_cfg->>'piket_max_hours')::integer,8),
               floor(extract(epoch FROM (c.clock_out-c.clock_in))/3600)::integer)
          ELSE 0
        END
        ELSE 0
      END AS picket_paid_hours
    FROM classified c
    JOIN employees e ON e.employee_id=c.employee_id
  ), daily_calc AS (
    SELECT r.*, e.nama, e.branch, e.organization, e.job_position, e.job_code,
      CASE WHEN r.meal_eligible THEN
        CASE WHEN upper(coalesce(e.job_code,''))='OB' THEN coalesce((v_cfg->>'meal_ob')::numeric,0)
             ELSE coalesce((v_cfg->>'meal_other')::numeric,0) END
      ELSE 0 END AS meal_amount_day,
      CASE WHEN r.outside_eligible AND r.outside_rate IS NOT NULL THEN r.outside_rate ELSE 0 END AS outside_amount_day,
      CASE WHEN NOT (r.excluded_components ? 'PIKET') AND r.is_picket AND r.picket_paid_hours >= coalesce((v_cfg->>'piket_min_hours')::integer,4)
        THEN r.picket_paid_hours * coalesce((v_cfg->>'piket_hourly_rate')::numeric,15000) ELSE 0 END AS picket_amount_day,
      (NOT (r.excluded_components ? 'PIKET') AND r.is_picket AND r.picket_paid_hours >= coalesce((v_cfg->>'piket_min_hours')::integer,4)) AS picket_eligible,
      (ppd.tanggal IS NOT NULL) AS pasuruan_visit_flag,
      ppd.pasuruan_source AS pasuruan_visit_source,
      array_remove(ARRAY[
        CASE WHEN r.timeoff_conflict THEN 'Konflik: ada absensi pada tanggal Time Off final; hari dikecualikan.' END,
        CASE WHEN r.area_count > 1 AND NOT r.sick_outside THEN 'Konflik area: lebih dari satu Area pada tanggal yang sama; tarif area dan Piket dikecualikan.' END,
        CASE WHEN (NOT coalesce(r.clock_in_outside, false)) AND coalesce(r.clock_out_outside, false) AND r.outside_flag AND NOT r.sick_outside
          THEN 'Beda area Clock In (Kantor) & Clock Out (' || COALESCE(r.effective_area, 'Dinas Luar') || '): hak Kantor (Uang Makan & Transport) digantikan ' || COALESCE(r.effective_area, 'Dinas Luar') || '.' END,
        CASE WHEN r.has_pending THEN 'Ada event absensi yang masih menunggu approval; event pending tidak dihitung.' END,
        CASE WHEN r.has_rejected THEN 'Ada event absensi yang ditolak; event tersebut tidak dihitung.' END,
        CASE WHEN r.is_flexible_no_allowance AND NOT r.outside_flag AND NOT r.sick_outside AND r.any_final
          THEN 'Job Code ' || UPPER(COALESCE(e.job_code,'')) || ': tidak menerima uang makan & transport (jam kerja fleksibel).' END,
        CASE WHEN r.valid_clock_in AND NOT r.timeoff_conflict AND NOT r.sick_outside AND NOT r.outside_flag AND NOT r.is_flexible_no_allowance
          AND coalesce((v_cfg->'eligibility'->>'meal_saturday_only_field_leads')::boolean, true)
          AND EXTRACT(ISODOW FROM r.tanggal)::integer = 6
          AND UPPER(COALESCE(e.job_code,'')) NOT IN ('SS','SM','PM')
          THEN 'Hari Sabtu (setengah hari): uang makan khusus jabatan SS, SM, PM.' END,
        CASE WHEN r.outside_flag AND NOT r.sick_outside AND r.area IS NULL THEN 'Dinas luar tanpa Area tervalidasi pada Clock In/Clock Out; tarif DL tidak dihitung.' END,
        CASE WHEN r.sick_outside AND NOT (r.excluded_components ? 'OUTSIDE') AND (r.outside_rate IS NULL OR r.outside_rate <= 0) THEN 'Tarif SDR-DL belum aktif: periksa kombinasi Area dan Kode Jabatan pada Formula Insentif.' END,
        CASE WHEN r.outside_eligible AND (r.outside_rate IS NULL OR r.outside_rate <= 0) THEN 'Tarif DL untuk kombinasi Area/Job Code kosong atau nol; nominal tidak dibayarkan.' END,
        CASE WHEN r.valid_clock_in AND NOT r.is_flexible_no_allowance AND r.clock_in IS NOT NULL AND r.punctuality_status IS NULL AND r.scheduled_check_in IS NULL THEN 'Uang makan tidak dihitung: snapshot jadwal masuk tidak tersedia.' END,
        CASE WHEN r.is_picket AND (r.clock_in IS NULL OR r.clock_out IS NULL) THEN 'Piket belum memiliki pasangan Clock In dan Clock Out; jam Piket belum dapat dihitung.' END,
        CASE WHEN r.is_picket AND r.clock_in IS NOT NULL AND r.clock_out IS NOT NULL AND r.clock_out <= r.clock_in THEN 'Durasi Piket tidak valid: Clock Out tidak setelah Clock In.' END,
        CASE WHEN r.is_picket AND r.clock_in IS NOT NULL AND r.clock_out IS NOT NULL AND r.clock_out > r.clock_in
          AND r.picket_paid_hours < coalesce((v_cfg->>'piket_min_hours')::integer,4) THEN 'Durasi Piket di bawah 4 jam; nominal Piket Rp0.' END,
        CASE WHEN r.is_picket AND r.clock_in_status NOT IN ('VALID','DISETUJUI') THEN 'Piket belum mendapat persetujuan final; nominal Piket tidak dihitung.' END,
        CASE WHEN nullif(btrim(e.job_code),'') IS NULL AND r.outside_flag THEN 'Job Code kosong; tarif dinas luar tidak dihitung.' END
      ], NULL) AS day_warnings
    FROM rated r
    JOIN employees e ON e.employee_id=r.employee_id
    LEFT JOIN pm_pasuruan_daily ppd ON ppd.employee_id=r.employee_id AND ppd.tanggal=r.tanggal
  ), period_calendar AS (
    SELECT b.employee_id, b.tanggal, b.day_branch,
      rdt.day_type,
      COALESCE(schedule_for_day.is_workday,FALSE)
        AND rdt.day_type NOT IN ('SUNDAY','NATIONAL_HOLIDAY','DAY_OFF') AS is_workday,
      (schedule_for_day.is_workday IS NOT NULL) AS schedule_known
    FROM period_calendar_base b
    JOIN resolved_day_types rdt
      ON rdt.tanggal = b.tanggal AND rdt.branch_key = LOWER(BTRIM(b.day_branch))
    LEFT JOIN LATERAL (
      SELECT sr.is_workday
      FROM public.attendance_schedule_rules sr
      WHERE LOWER(BTRIM(sr.branch))=LOWER(BTRIM(b.day_branch))
        AND sr.effective_from<=b.tanggal
        AND (sr.effective_to IS NULL OR sr.effective_to>=b.tanggal)
        AND (
          rdt.day_type NOT IN ('SUNDAY','NATIONAL_HOLIDAY','DAY_OFF')
          OR (EXTRACT(ISODOW FROM b.tanggal)::integer=7 AND rdt.day_type='WORKING_DAY')
        )
        AND (
          sr.day_of_week=EXTRACT(ISODOW FROM b.tanggal)::integer
          OR (EXTRACT(ISODOW FROM b.tanggal)::integer=7 AND rdt.day_type='WORKING_DAY' AND sr.day_of_week BETWEEN 1 AND 6 AND sr.is_workday=TRUE)
        )
        AND NOT (
          EXTRACT(ISODOW FROM b.tanggal)::integer=7 AND rdt.day_type='WORKING_DAY' AND sr.day_of_week=7 AND sr.is_workday=FALSE
        )
      ORDER BY CASE WHEN sr.day_of_week=EXTRACT(ISODOW FROM b.tanggal)::integer THEN 0 ELSE 1 END,
               sr.effective_from DESC,sr.day_of_week
      LIMIT 1
    ) schedule_for_day ON TRUE
  ), period_day_flags AS (
    SELECT pc.employee_id, pc.tanggal, pc.day_branch, pc.day_type, pc.is_workday, pc.schedule_known,
      COALESCE(att.outside_attendance,FALSE) OR COALESCE(sick.sick_outside,FALSE) AS outside_day,
      COALESCE(att.home_branch_attendance,FALSE) AS home_return_day,
      COALESCE(att.special_dayoff_marker,FALSE) AS special_dayoff_marker,
      COALESCE(sick.sick_outside,FALSE) AS sick_outside_day
    FROM period_calendar pc
    LEFT JOIN LATERAL (
      SELECT
        BOOL_OR(a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE
          AND a.norm_area IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')) AS outside_attendance,
        BOOL_OR(a.status_approval IN ('VALID','DISETUJUI')
          AND (
            COALESCE(a.outside_location,FALSE)=FALSE
            OR a.norm_area = 'Area Sekitar'
          )) AS home_branch_attendance,
        BOOL_OR(a.status_approval IN ('VALID','DISETUJUI')
          AND upper(coalesce(a.raw_rhatt_tag,'')) ~ '^(P[1-4]|PL|P5|SDL[1-5]|SDLL)$') AS special_dayoff_marker
      FROM raw_events a
      WHERE a.employee_id=pc.employee_id AND a.tanggal=pc.tanggal
    ) att ON TRUE
    LEFT JOIN LATERAL (
      SELECT EXISTS (
        SELECT 1 FROM approved_period_leave c
        WHERE c.employee_id=pc.employee_id AND c.kode_cuti='SDR'
          AND c.dinas_luar_sakit IS TRUE
          AND c.normalized_sick_area IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')
          AND c.tanggal_mulai<=pc.tanggal AND c.tanggal_selesai>=pc.tanggal
      ) AS sick_outside
    ) sick ON TRUE
  ), employee_period_flags AS (
    SELECT e.employee_id,
      COUNT(*) FILTER (WHERE f.is_workday) AS scheduled_work_days,
      COUNT(*) FILTER (WHERE f.is_workday AND f.outside_day) AS outside_work_days,
      BOOL_OR(f.home_return_day) AS returned_home,
      COALESCE(jsonb_agg(jsonb_build_object(
        'date',f.tanggal,'workday',f.is_workday,
        'sick_outside',f.sick_outside_day,
        'outside_day',f.outside_day,
        'home_return',f.home_return_day,
        'standby_or_picket',f.special_dayoff_marker
      ) ORDER BY f.tanggal) FILTER (
        WHERE f.is_workday OR (NOT f.is_workday AND (f.special_dayoff_marker OR f.sick_outside_day))
      ),'[]'::jsonb) AS family_trip_dates,
      COUNT(*) FILTER (WHERE NOT f.is_workday AND (f.special_dayoff_marker OR f.sick_outside_day)) AS special_off_days,
      COUNT(*) FILTER (WHERE f.day_type NOT IN ('SUNDAY','NATIONAL_HOLIDAY','DAY_OFF') AND NOT f.schedule_known) AS schedule_unknown_days
    FROM employees e
    LEFT JOIN period_day_flags f ON f.employee_id=e.employee_id
    GROUP BY e.employee_id
  ), pm_pasuruan_period AS (
    SELECT e.employee_id,
      COUNT(p.tanggal)::integer AS pasuruan_days,
      COALESCE(jsonb_agg(p.tanggal ORDER BY p.tanggal) FILTER (WHERE p.tanggal IS NOT NULL),'[]'::jsonb) AS pasuruan_dates
    FROM employees e
    LEFT JOIN pm_pasuruan_daily p ON p.employee_id=e.employee_id
    GROUP BY e.employee_id
  ), reimb_by_emp AS (
    SELECT
      r.employee_id,
      COALESCE(SUM(r.amount) FILTER (WHERE r.category='ENTERTAIN'), 0) AS entertain_amount,
      COALESCE(SUM(r.amount) FILTER (WHERE r.category='TRANSPORT'), 0) AS transport_amount
    FROM public.hr_reimbursement_requests r
    JOIN employees e ON e.employee_id = r.employee_id
    WHERE upper(coalesce(e.job_code,''))='HYBRID'
      AND NOT (e.excluded_components ? 'REIMBURSEMENT')
      AND r.period_start=p_start_date AND r.period_end=p_end_date
      AND r.status='DISETUJUI'
    GROUP BY r.employee_id
  ), underpay_by_emp AS (
    SELECT u.employee_id, u.amount
    FROM public.incentive_underpayments u
    WHERE u.period_start=p_start_date AND u.period_end=p_end_date
  ), per_employee AS (
    SELECT e.employee_id, e.nama, e.branch, e.organization, e.job_position, e.job_code, e.bank_name, e.bank_account,
      e.excluded_components,
      count(*) FILTER (WHERE d.attendance_eligible) AS attendance_days,
      count(*) FILTER (WHERE d.meal_eligible) AS punctual_days,
      coalesce(sum(d.meal_amount_day),0)::numeric(18,0) AS meal_amount,
      count(*) FILTER (WHERE d.transport_eligible) AS transport_days,
      CASE WHEN e.excluded_components ? 'TRANSPORT' THEN 0
           WHEN count(*) FILTER (WHERE d.transport_eligible) >= coalesce((v_cfg->>'transport_threshold')::integer,25)
        THEN coalesce((v_cfg->>'transport_cap')::numeric,0)
        ELSE (count(*) FILTER (WHERE d.transport_eligible) * coalesce((v_cfg->>'transport_daily')::numeric,0)) END::numeric(18,0) AS transport_amount,
      count(*) FILTER (WHERE d.phone_eligible) AS phone_days,
      CASE WHEN e.excluded_components ? 'PHONE' THEN 0
           WHEN count(*) FILTER (WHERE d.phone_eligible) >= coalesce((v_cfg->>'phone_threshold')::integer,25)
        THEN coalesce((v_cfg->>'phone_cap')::numeric,0)
        ELSE (count(*) FILTER (WHERE d.phone_eligible) * coalesce((v_cfg->>'phone_daily')::numeric,0)) END::numeric(18,0) AS phone_amount,
      count(*) FILTER (WHERE d.outside_eligible) AS outside_days,
      coalesce(sum(d.outside_amount_day),0)::numeric(18,0) AS outside_amount,
      coalesce(sum(d.outside_amount_day) FILTER (WHERE d.area_rate_key='AREA 1'),0)::numeric(18,0) AS area_1_amount,
      coalesce(sum(d.outside_amount_day) FILTER (WHERE d.area_rate_key='AREA 2'),0)::numeric(18,0) AS area_2_amount,
      coalesce(sum(d.outside_amount_day) FILTER (WHERE d.area_rate_key='AREA 3'),0)::numeric(18,0) AS area_3_amount,
      coalesce(sum(d.outside_amount_day) FILTER (WHERE d.area_rate_key='AREA 4'),0)::numeric(18,0) AS area_4_amount,
      coalesce(sum(d.outside_amount_day) FILTER (WHERE d.area_rate_key='AREA LAIN'),0)::numeric(18,0) AS area_lain_amount,
      count(*) FILTER (WHERE d.picket_eligible) AS picket_days,
      coalesce(sum(d.picket_paid_hours),0) AS picket_hours,
      coalesce(sum(d.picket_amount_day),0)::numeric(18,0) AS picket_amount,
      CASE WHEN NOT (e.excluded_components ? 'FAMILY_TRIP')
        AND v_is_period_ended
        AND v_family_trip_rate > 0
        AND COALESCE(epf.scheduled_work_days,0)>0
        AND epf.outside_work_days=epf.scheduled_work_days
        AND COALESCE(epf.schedule_unknown_days,0)=0
        AND COALESCE(epf.returned_home,FALSE)=FALSE
        THEN round(v_family_trip_rate) ELSE 0 END::numeric(18,0) AS family_trip_amount,
      CASE WHEN NOT (e.excluded_components ? 'EXTRA_TRANSPORT')
        AND UPPER(COALESCE(e.job_code,''))='PM'
        AND regexp_replace(upper(btrim(coalesce(e.branch,''))), '\s+', ' ', 'g') <> 'PASURUAN'
        AND COALESCE(pp.pasuruan_days,0)>0
        AND v_pm_pasuruan_rate > 0
        THEN round(pp.pasuruan_days * v_pm_pasuruan_rate) ELSE 0 END::numeric(18,0) AS extra_transport_amount,
      COALESCE(epf.scheduled_work_days,0) AS family_trip_scheduled_work_days,
      COALESCE(epf.outside_work_days,0) AS family_trip_outside_work_days,
      COALESCE(epf.returned_home,FALSE) AS returned_home,
      COALESCE(epf.family_trip_dates,'[]'::jsonb) AS family_trip_dates,
      COALESCE(epf.special_off_days,0) AS family_trip_special_off_days,
      COALESCE(epf.schedule_unknown_days,0) AS family_trip_schedule_unknown_days,
      CASE WHEN e.excluded_components ? 'EXTRA_TRANSPORT' THEN 0 ELSE COALESCE(pp.pasuruan_days,0) END AS extra_transport_days,
      CASE WHEN e.excluded_components ? 'EXTRA_TRANSPORT' THEN '[]'::jsonb ELSE COALESCE(pp.pasuruan_dates,'[]'::jsonb) END AS extra_transport_dates,
      COALESCE(rb.entertain_amount, 0) AS reimbursement_entertain_amount,
      COALESCE(rb.transport_amount, 0) AS reimbursement_transport_amount,
      COALESCE(up.amount, 0) AS underpayment_amount,
      coalesce(jsonb_agg(jsonb_build_object(
        'date', d.tanggal,
        'attendance_code', d.attendance_code,
        'clock_in', d.clock_in,
        'clock_out', d.clock_out,
        'clock_in_status', d.clock_in_status,
        'clock_out_status', d.clock_out_status,
        'clock_in_area', d.clock_in_area,
        'clock_out_area', d.clock_out_area,
        'area', d.effective_area,
        'office_branch', d.branch_target,
        'pasuruan_visit', d.pasuruan_visit_flag,
        'pasuruan_source', d.pasuruan_visit_source,
        'extra_transport_eligible', (d.pasuruan_visit_flag AND NOT (e.excluded_components ? 'EXTRA_TRANSPORT')),
        'outside_location', d.outside_flag,
        'punctuality_status', d.punctuality_status,
        'scheduled_check_in', d.scheduled_check_in,
        'late_tolerance_minutes', d.late_tolerance_minutes,
        'meal_eligible', d.meal_eligible,
        'meal_amount', d.meal_amount_day,
        'transport_eligible', d.transport_eligible,
        'phone_eligible', d.phone_eligible,
        'outside_eligible', d.outside_eligible,
        'outside_rate_key', d.area_rate_key,
        'outside_job_code', e.job_code,
        'outside_rate', d.outside_rate,
        'outside_rate_configured', (d.outside_rate IS NOT NULL AND d.outside_rate > 0),
        'outside_amount', d.outside_amount_day,
        'picket_hours_paid', d.picket_paid_hours,
        'picket_amount', d.picket_amount_day,
        'warnings', to_jsonb(d.day_warnings)
      ) ORDER BY d.tanggal) FILTER (WHERE d.event_count > 0 OR d.sick_outside), '[]'::jsonb) AS details,
      coalesce(jsonb_agg(jsonb_build_object('date',d.tanggal,'warnings',to_jsonb(d.day_warnings)) ORDER BY d.tanggal)
        FILTER (WHERE cardinality(d.day_warnings)>0), '[]'::jsonb) AS warnings
    FROM employees e
    LEFT JOIN daily_calc d ON d.employee_id=e.employee_id
    LEFT JOIN employee_period_flags epf ON epf.employee_id=e.employee_id
    LEFT JOIN pm_pasuruan_period pp ON pp.employee_id=e.employee_id
    LEFT JOIN reimb_by_emp rb ON rb.employee_id=e.employee_id
    LEFT JOIN underpay_by_emp up ON up.employee_id=e.employee_id
    GROUP BY e.employee_id, e.nama, e.branch, e.organization, e.job_position, e.job_code,
      e.bank_name, e.bank_account, e.excluded_components, epf.scheduled_work_days, epf.outside_work_days,
      epf.returned_home, epf.family_trip_dates, epf.special_off_days, epf.schedule_unknown_days,
      pp.pasuruan_days, pp.pasuruan_dates, rb.entertain_amount, rb.transport_amount, up.amount
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'employee_id', x.employee_id,
    'nama', x.nama,
    'branch', x.branch,
    'home_branch', x.branch,
    'organization', x.organization,
    'job_position', x.job_position,
    'job_code', x.job_code,
    'bank_name', x.bank_name,
    'bank_account', x.bank_account,
    'excluded_components', x.excluded_components,
    'attendance_days', x.attendance_days,
    'punctual_days', x.punctual_days,
    'meal_days', x.punctual_days,
    'meal_amount', x.meal_amount,
    'transport_days', x.transport_days,
    'transport_amount', x.transport_amount,
    'phone_days', x.phone_days,
    'phone_amount', x.phone_amount,
    'outside_days', x.outside_days,
    'outside_amount', x.outside_amount,
    'area_1_amount', x.area_1_amount,
    'area_2_amount', x.area_2_amount,
    'area_3_amount', x.area_3_amount,
    'area_4_amount', x.area_4_amount,
    'area_lain_amount', x.area_lain_amount,
    'family_trip_amount', x.family_trip_amount,
    'family_trip_eligible', (x.family_trip_amount > 0),
    'extra_transport_amount', x.extra_transport_amount,
    'underpayment_last_month_amount', x.underpayment_amount,
    'reimbursement_entertain_amount', x.reimbursement_entertain_amount,
    'reimbursement_transport_amount', x.reimbursement_transport_amount,
    'reimbursement_over_budget_amount',
      GREATEST(0, x.reimbursement_entertain_amount - v_reimbursement_entertain_limit)
      + GREATEST(0, x.reimbursement_transport_amount - v_reimbursement_transport_limit),
    'picket_days', x.picket_days,
    'picket_hours', x.picket_hours,
    'picket_amount', x.picket_amount,
    'family_trip_scheduled_work_days', x.family_trip_scheduled_work_days,
    'family_trip_outside_work_days', x.family_trip_outside_work_days,
    'family_trip_returned_home', x.returned_home,
    'family_trip_dates', x.family_trip_dates,
    'family_trip_special_off_days', x.family_trip_special_off_days,
    'family_trip_schedule_unknown_days', x.family_trip_schedule_unknown_days,
    'extra_transport_days', x.extra_transport_days,
    'extra_transport_dates', x.extra_transport_dates,
    'extra_amount', 0,
    'total_amount',
      COALESCE(x.meal_amount,0)+COALESCE(x.transport_amount,0)+COALESCE(x.phone_amount,0)
      +COALESCE(x.outside_amount,0)+COALESCE(x.picket_amount,0)+COALESCE(x.family_trip_amount,0)
      +COALESCE(x.extra_transport_amount,0)
      +x.reimbursement_entertain_amount+x.reimbursement_transport_amount
      +x.underpayment_amount,
    'details', x.details,
    'warnings', x.warnings
  ) ORDER BY x.nama), '[]'::jsonb) INTO v_records
  FROM per_employee x;

  RETURN jsonb_build_object(
    'ok', true,
    'period', jsonb_build_object('start_date',p_start_date,'end_date',p_end_date,'timezone','Asia/Jakarta'),
    'formula', jsonb_build_object('version',v_formula.version_no,'effective_from',v_formula.effective_from,'config',v_formula.config),
    'records', v_records
  );
END;
$$;

-- ============================================================================
-- 5. Update hr_get_dashboard_panels menyertakan checkpoint_type
-- ============================================================================
CREATE OR REPLACE FUNCTION public.hr_get_dashboard_panels(p_token text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
SET statement_timeout TO '60s'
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
    WHERE k.status_akun='AKTIF'
      AND (k.join_date IS NULL OR k.join_date<=v_today)
      AND (k.contract_end_date IS NULL OR k.contract_end_date>=v_today)
      AND public.rh_is_employee_scheduled_workday(k.employee_id, k.branch, v_today)
      AND (v_admin OR k.approval_line_id=v_emp.employee_id)
      AND NOT EXISTS (SELECT 1 FROM public.absensi a WHERE a.employee_id=k.employee_id AND a.tanggal=v_today
        AND a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI','PENDING_ATASAN','PENDING_HR'))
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
          'checkpoint_type', coalesce(sc.checkpoint_type, 'MO'),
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
            PARTITION BY upper(btrim(s.employee_id)), s.checkpoint_date, coalesce(s.checkpoint_type, 'MO')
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

-- ============================================================================
-- 6. Ledger Migrasi
-- ============================================================================
DO $$
DECLARE
  v_note_col text;
BEGIN
  IF to_regclass('public.hris_feature_migrations') IS NOT NULL THEN
    SELECT c.column_name INTO v_note_col
    FROM information_schema.columns c
    WHERE c.table_schema = 'public'
      AND c.table_name = 'hris_feature_migrations'
      AND c.column_name IN ('notes', 'note')
    ORDER BY CASE WHEN c.column_name = 'notes' THEN 0 ELSE 1 END
    LIMIT 1;

    IF v_note_col IS NOT NULL THEN
      EXECUTE format(
        'INSERT INTO public.hris_feature_migrations (migration_key, applied_at, %I) VALUES ($1, now(), $2) ' ||
        'ON CONFLICT (migration_key) DO UPDATE SET applied_at = EXCLUDED.applied_at, %I = EXCLUDED.%I',
        v_note_col, v_note_col, v_note_col
      )
      USING
        '20261210_checkpoint_mo_ci_audit_sync_and_area_rules',
        'Checkpoint MO & CI tanpa approval, aturan beda area Clock In/Out, serta Ekstra Transport PM Pasuruan via Absensi/Checkpoint';
    ELSE
      INSERT INTO public.hris_feature_migrations (migration_key, applied_at)
      VALUES ('20261210_checkpoint_mo_ci_audit_sync_and_area_rules', now())
      ON CONFLICT (migration_key) DO UPDATE
        SET applied_at = EXCLUDED.applied_at;
    END IF;
  END IF;
END
$$;

NOTIFY pgrst, 'reload schema';
