-- ReHolz HRIS: Reset Nomor Urut Checkpoint Sales per Hari (Asia/Jakarta) & per Karyawan
-- Tanggal: 2026-12-06
-- Memastikan setiap karyawan selalu memulai Checkpoint dari #0001 (Checkpoint 1) setiap hari baru,
-- baik saat input langsung, sinkronisasi ulang offline/PWA, tampilan daftar, maupun panel dashboard.

-- 1. Rapikan sequence_no historis agar berurutan 1..N per karyawan per tanggal WIB.
DO $$
BEGIN
  IF to_regclass('public.sales_checkpoints') IS NOT NULL THEN
    WITH ranked AS (
      SELECT
        id,
        ROW_NUMBER() OVER (
          PARTITION BY upper(btrim(employee_id)), checkpoint_date
          ORDER BY checkpoint_at ASC, sequence_no ASC, id ASC
        ) AS daily_seq
      FROM public.sales_checkpoints
    )
    UPDATE public.sales_checkpoints sc
    SET sequence_no = r.daily_seq
    FROM ranked r
    WHERE sc.id = r.id
      AND sc.sequence_no IS DISTINCT FROM r.daily_seq;

    CREATE INDEX IF NOT EXISTS idx_sales_checkpoints_emp_date_seq
      ON public.sales_checkpoints (upper(btrim(employee_id)), checkpoint_date, checkpoint_at, sequence_no);
  END IF;
END
$$;

-- 2. Perbarui rh_submit_checkpoint agar menghitung nomor urut harian (reset tiap hari WIB per karyawan).
CREATE OR REPLACE FUNCTION public.rh_submit_checkpoint(
  p_token text,
  p_start_from text,
  p_lat double precision,
  p_lon double precision,
  p_accuracy double precision DEFAULT NULL,
  p_transport_mode text DEFAULT 'Mobil',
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
  IF v_mode NOT IN ('Mobil', 'Motor', 'Umum') THEN
    RAISE EXCEPTION 'Mode Transport harus Mobil, Motor, atau Umum.' USING ERRCODE = '22023';
  END IF;

  v_coord := trim(to_char(p_lat, 'FM990.000000')) || ', ' || trim(to_char(p_lon, 'FM990.000000'));

  -- Kunci transaksi per (karyawan, tanggal WIB) agar nomor urut harian tidak bentrok saat submit bersamaan.
  PERFORM pg_advisory_xact_lock(hashtext('sales_checkpoint_daily:' || v_emp_key || ':' || v_today::text));

  SELECT COALESCE(MAX(sc.sequence_no), 0) + 1
  INTO v_next_seq
  FROM public.sales_checkpoints sc
  WHERE upper(btrim(sc.employee_id)) = v_emp_key
    AND sc.checkpoint_date = v_today;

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
    phone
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
    v_phone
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
      'phone', v_row.phone
    )
  );
END;
$$;

REVOKE ALL ON FUNCTION public.rh_submit_checkpoint(text, text, double precision, double precision, double precision, text, text, text, text, text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_submit_checkpoint(text, text, double precision, double precision, double precision, text, text, text, text, text, text) TO anon, authenticated, service_role;

-- 3. Perbarui rh_get_my_checkpoints agar nomor selalu berurut 1..N per tanggal WIB karyawan.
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

  SELECT coalesce(jsonb_agg(item ORDER BY item_date DESC, item_seq DESC, item_at DESC), '[]'::jsonb)
  INTO v_rows
  FROM (
    SELECT
      sc.checkpoint_date AS item_date,
      daily_seq AS item_seq,
      sc.checkpoint_at AS item_at,
      jsonb_build_object(
        'id', sc.id,
        'nomor', lpad(daily_seq::text, 4, '0'),
        'sequence_no', daily_seq,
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
        'phone', sc.phone
      ) AS item
    FROM (
      SELECT
        s.*,
        ROW_NUMBER() OVER (
          PARTITION BY upper(btrim(s.employee_id)), s.checkpoint_date
          ORDER BY s.checkpoint_at ASC, s.sequence_no ASC, s.id ASC
        ) AS daily_seq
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

-- 4. Perbarui rh_get_sales_checkpoints agar nomor selalu dihitung harian per karyawan per tanggal WIB.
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
        'nomor', lpad(sc.daily_seq::text, 4, '0'),
        'sequence_no', sc.daily_seq,
        'checkpoint_at', sc.checkpoint_at,
        'checkpoint_date', sc.checkpoint_date,
        'employee_id', sc.employee_id,
        'employee_name', coalesce(nullif(btrim(k.nama), ''), sc.employee_name, sc.employee_id),
        'branch', k.branch,
        'job_position', k.job_position,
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
        'phone', sc.phone
      ) AS item
    FROM (
      SELECT
        s.*,
        ROW_NUMBER() OVER (
          PARTITION BY upper(btrim(s.employee_id)), s.checkpoint_date
          ORDER BY s.checkpoint_at ASC, s.sequence_no ASC, s.id ASC
        ) AS daily_seq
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

-- 5. Perbarui hr_get_dashboard_panels agar nomor urut sales_checkpoints_today juga memakai daily_seq.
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
          'phone', sc.phone
        ) AS item
      FROM (
        SELECT
          s.*,
          ROW_NUMBER() OVER (
            PARTITION BY upper(btrim(s.employee_id)), s.checkpoint_date
            ORDER BY s.checkpoint_at DESC, s.sequence_no DESC, s.id DESC
          ) AS rev_seq_unused,
          ROW_NUMBER() OVER (
            PARTITION BY upper(btrim(s.employee_id)), s.checkpoint_date
            ORDER BY s.checkpoint_at ASC, s.sequence_no ASC, s.id ASC
          ) AS daily_seq
        FROM public.sales_checkpoints s
        WHERE s.checkpoint_date = v_today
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

-- 6. Catat migrasi pada ledger hris_feature_migrations.
DO $$
BEGIN
  IF to_regclass('public.hris_feature_migrations') IS NOT NULL THEN
    INSERT INTO public.hris_feature_migrations (migration_key, applied_at, notes)
    VALUES (
      '20261206_checkpoint_daily_reset',
      now(),
      'Reset nomor urut checkpoint harian per karyawan (Asia/Jakarta) dan normalisasi query checkpoint harian'
    )
    ON CONFLICT (migration_key) DO UPDATE
      SET applied_at = EXCLUDED.applied_at,
          notes = EXCLUDED.notes;
  END IF;
END
$$;

NOTIFY pgrst, 'reload schema';
