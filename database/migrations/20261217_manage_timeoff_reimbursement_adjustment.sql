-- =============================================================================
-- Segmen 25: Penyesuaian Fleksibel Time Off & Reimbursement pada Settings
-- Manajemen Data (SUPERADMIN) + Sinkronisasi Range RPC & H-7 Trigger Guard
-- =============================================================================

-- 1. Izinkan bypass validasi H-7 pada pengajuan_cuti khusus saat penyesuaian
--    resmi Superadmin aktif (app.reholz_admin_adjustment = '1'), tanpa
--    mengubah penegakan H-7 pada pengajuan normal karyawan.
CREATE OR REPLACE FUNCTION public.hris_validate_timeoff_h7()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_label text;
  v_code text := UPPER(BTRIM(COALESCE(NEW.kode_cuti, '')));
  v_today date := (now() AT TIME ZONE 'Asia/Jakarta')::date;
  v_requires_h7 boolean := false;
BEGIN
  IF NULLIF(BTRIM(COALESCE(current_setting('app.reholz_admin_adjustment', true), '')), '') = '1' THEN
    RETURN NEW;
  END IF;
  IF NEW.tanggal_mulai IS NULL OR v_code = '' THEN
    RETURN NEW;
  END IF;

  SELECT LOWER(BTRIM(COALESCE(m.keterangan, ''))) INTO v_label
  FROM public.master_cuti m
  WHERE m.kode = v_code;

  v_requires_h7 := v_code IN ('CIH','CBA','CKA','CM','CMA','CKTN','CTPDP')
    OR v_label LIKE '%baptis anak%'
    OR v_label LIKE '%khitan%anak%'
    OR v_label LIKE '%menikah%'
    OR v_label LIKE '%menikahkan anak%'
    OR v_label LIKE '%kewajiban terhadap negara%'
    OR v_label LIKE '%aktivitas bela negara%'
    OR v_label LIKE '%aktifitas bela negara%';

  IF v_requires_h7 AND NEW.tanggal_mulai < (v_today + 7) THEN
    RAISE EXCEPTION 'This time-off request must be submitted at least 7 days in advance.' USING ERRCODE = '22023';
  END IF;

  RETURN NEW;
END;
$function$;

-- 2. Lengkapi rh_admin_get_timeoff_range dengan cancel_status, cancel_reason,
--    cancelled_at, dan delegate_name agar form edit & tabel selalu sinkron.
CREATE OR REPLACE FUNCTION public.rh_admin_get_timeoff_range(
  p_token text,
  p_start_date date,
  p_end_date date,
  p_employee_id text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_admin public.karyawan;
  v_emp_filter text := nullif(upper(btrim(coalesce(p_employee_id, ''))), '');
  v_from date := coalesce(p_start_date, ((now() AT TIME ZONE 'Asia/Jakarta')::date - interval '30 day')::date);
  v_to date := coalesce(p_end_date, (now() AT TIME ZONE 'Asia/Jakarta')::date);
  v_ts_from timestamptz;
  v_ts_to timestamptz;
  v_records jsonb;
BEGIN
  v_admin := public.session_karyawan(p_token);
  IF UPPER(COALESCE(v_admin.role, '')) NOT IN ('ADMIN', 'SUPERADMIN') THEN
    RAISE EXCEPTION 'Only Admin and Superadmin can view Time Off records.' USING ERRCODE = '42501';
  END IF;
  IF v_to < v_from OR (v_to - v_from) > 400 THEN
    RAISE EXCEPTION 'Rentang tanggal tidak valid (maksimal 401 hari).' USING ERRCODE = '22023';
  END IF;

  v_ts_from := (v_from::timestamp AT TIME ZONE 'Asia/Jakarta');
  v_ts_to := ((v_to + 1)::timestamp AT TIME ZONE 'Asia/Jakarta');

  SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.requested_at DESC), '[]'::jsonb)
  INTO v_records
  FROM (
    SELECT
      p.id,
      p."timestamp" AS requested_at,
      p.employee_id,
      coalesce(nullif(btrim(p.nama), ''), k.nama, p.employee_id) AS nama,
      p.kode_cuti,
      p.keterangan_cuti,
      p.tanggal_mulai,
      p.tanggal_selesai,
      p.total_hari,
      p.alasan,
      public.rh_timeoff_list_doc_ref(p.dokumen_path) AS dokumen_path,
      (NULLIF(BTRIM(COALESCE(p.dokumen_path, '')), '') IS NOT NULL) AS has_attachment,
      p.status_atasan,
      p.status_hr,
      p.alasan_atasan,
      p.alasan_hr,
      p.timestamp_atasan,
      p.timestamp_hr,
      p.delegate_to,
      coalesce(nullif(btrim(d.nama), ''), nullif(btrim(p.delegate_to), '')) AS delegate_name,
      p.dinas_luar_sakit,
      public.rh_normalize_absensi_area(p.area_sakit, NULL, NULL, p.dinas_luar_sakit) AS area_sakit,
      p.cancel_status,
      p.cancel_reason,
      p.cancelled_at
    FROM public.pengajuan_cuti p
    LEFT JOIN public.karyawan k ON upper(btrim(k.employee_id)) = upper(btrim(p.employee_id))
    LEFT JOIN public.karyawan d ON upper(btrim(d.employee_id)) = upper(btrim(p.delegate_to))
    WHERE (
      (p.tanggal_mulai <= v_to AND p.tanggal_selesai >= v_from)
      OR (p."timestamp" >= v_ts_from AND p."timestamp" < v_ts_to)
    )
      AND (v_emp_filter IS NULL OR upper(btrim(p.employee_id)) = v_emp_filter)
    ORDER BY p."timestamp" DESC
    LIMIT 1000
  ) q;

  RETURN jsonb_build_object('ok', true, 'success', true, 'from', v_from, 'to', v_to, 'records', v_records);
END;
$function$;

-- 3. Lengkapi rh_admin_get_reimbursement_range dengan budget/overbudget,
--    cancel_status, cancel_reason, dan attachment_path ringan.
CREATE OR REPLACE FUNCTION public.rh_admin_get_reimbursement_range(
  p_token text,
  p_start_date date,
  p_end_date date,
  p_employee_id text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_admin public.karyawan;
  v_emp_filter text := nullif(upper(btrim(coalesce(p_employee_id, ''))), '');
  v_from date := coalesce(p_start_date, ((now() AT TIME ZONE 'Asia/Jakarta')::date - interval '30 day')::date);
  v_to date := coalesce(p_end_date, (now() AT TIME ZONE 'Asia/Jakarta')::date);
  v_records jsonb;
BEGIN
  v_admin := public.session_karyawan(p_token);
  IF UPPER(COALESCE(v_admin.role, '')) NOT IN ('ADMIN', 'SUPERADMIN') THEN
    RAISE EXCEPTION 'Only Admin and Superadmin can view Reimbursement records.' USING ERRCODE = '42501';
  END IF;
  IF v_to < v_from OR (v_to - v_from) > 400 THEN
    RAISE EXCEPTION 'Rentang tanggal tidak valid (maksimal 401 hari).' USING ERRCODE = '22023';
  END IF;

  SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.request_date DESC, q.created_at DESC), '[]'::jsonb)
  INTO v_records
  FROM (
    SELECT
      r.id,
      r.employee_id,
      coalesce(nullif(btrim(k.nama), ''), r.employee_id) AS employee_name,
      r.category,
      r.request_date,
      r.period_start,
      r.period_end,
      r.amount,
      r.budget_available_at_submission,
      r.over_budget_at_submission,
      r.note,
      r.status,
      r.manager_approval_at,
      r.manager_approval_by,
      r.manager_note,
      r.hr_approval_at,
      r.hr_approval_by,
      r.hr_note,
      r.cancel_status,
      r.cancel_reason,
      r.cancelled_at,
      r.created_at,
      r.updated_at,
      CASE
        WHEN left(ltrim(coalesce(r.attachment_path, '')), 5) ILIKE 'data:' THEN NULL
        ELSE NULLIF(BTRIM(COALESCE(r.attachment_path, '')), '')
      END AS attachment_path,
      (NULLIF(TRIM(COALESCE(r.attachment_path, '')), '') IS NOT NULL) AS has_attachment
    FROM public.hr_reimbursement_requests r
    LEFT JOIN public.karyawan k ON upper(btrim(k.employee_id)) = upper(btrim(r.employee_id))
    WHERE r.request_date BETWEEN v_from AND v_to
      AND (v_emp_filter IS NULL OR upper(btrim(r.employee_id)) = v_emp_filter)
    ORDER BY r.request_date DESC, r.created_at DESC
    LIMIT 1000
  ) q;

  RETURN jsonb_build_object('ok', true, 'success', true, 'from', v_from, 'to', v_to, 'records', v_records);
END;
$function$;

-- 4. RPC Penyesuaian Fleksibel Time Off (INSERT & UPDATE) khusus SUPERADMIN
CREATE OR REPLACE FUNCTION public.hr_save_timeoff_adjustment(
  p_token text,
  p_action text,
  p_request_id text DEFAULT NULL::text,
  p_employee_id text DEFAULT NULL::text,
  p_kode_cuti text DEFAULT NULL::text,
  p_tanggal_mulai date DEFAULT NULL::date,
  p_tanggal_selesai date DEFAULT NULL::date,
  p_total_hari integer DEFAULT NULL::integer,
  p_alasan text DEFAULT NULL::text,
  p_status_atasan text DEFAULT NULL::text,
  p_status_hr text DEFAULT NULL::text,
  p_alasan_atasan text DEFAULT NULL::text,
  p_alasan_hr text DEFAULT NULL::text,
  p_delegate_to text DEFAULT NULL::text,
  p_dinas_luar_sakit boolean DEFAULT false,
  p_area_sakit text DEFAULT NULL::text,
  p_reason text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_admin public.karyawan;
  v_action text := upper(btrim(coalesce(p_action, '')));
  v_reason text := btrim(coalesce(p_reason, ''));
  v_req_id text := nullif(btrim(coalesce(p_request_id, '')), '');
  v_old public.pengajuan_cuti;
  v_target_emp public.karyawan;
  v_emp_lookup text;
  v_master public.master_cuti;
  v_kode text;
  v_mulai date;
  v_selesai date;
  v_total_hari integer;
  v_alasan text;
  v_sa text;
  v_sh text;
  v_alasan_sa text;
  v_alasan_hr text;
  v_ts_sa timestamptz;
  v_ts_sh timestamptz;
  v_cancel_status text;
  v_cancelled_at timestamptz;
  v_delegate_input text;
  v_delegate text;
  v_sick_outside boolean := false;
  v_sick_area text;
  v_target_id text;
  v_old_ct_days integer := 0;
  v_new_ct_days integer := 0;
  v_old_year integer;
  v_new_year integer;
  v_log_detail text;
BEGIN
  v_admin := public.session_karyawan(p_token);
  IF UPPER(COALESCE(v_admin.role, '')) <> 'SUPERADMIN' THEN
    RAISE EXCEPTION 'Hanya Superadmin yang dapat menyesuaikan data Time Off.' USING ERRCODE = '42501';
  END IF;

  IF v_action NOT IN ('INSERT', 'UPDATE') THEN
    RAISE EXCEPTION 'Aksi penyesuaian Time Off tidak valid (gunakan INSERT atau UPDATE).' USING ERRCODE = '22023';
  END IF;

  IF length(v_reason) < 8 THEN
    RAISE EXCEPTION 'Alasan penyesuaian wajib diisi minimal 8 karakter.' USING ERRCODE = '22023';
  END IF;

  IF v_action = 'UPDATE' THEN
    IF v_req_id IS NULL THEN
      RAISE EXCEPTION 'ID pengajuan Time Off wajib dipilih untuk diubah.' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO v_old
    FROM public.pengajuan_cuti
    WHERE id = v_req_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Pengajuan Time Off tidak ditemukan.' USING ERRCODE = '22023';
    END IF;
  END IF;

  v_emp_lookup := nullif(btrim(coalesce(p_employee_id, CASE WHEN v_action = 'UPDATE' THEN v_old.employee_id ELSE '' END)), '');
  IF v_emp_lookup IS NULL THEN
    RAISE EXCEPTION 'Karyawan target wajib dipilih.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_target_emp
  FROM public.karyawan
  WHERE upper(btrim(employee_id)) = upper(v_emp_lookup)
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Karyawan % tidak ditemukan.', v_emp_lookup USING ERRCODE = '22023';
  END IF;
  IF v_action = 'INSERT' AND UPPER(COALESCE(v_target_emp.status_akun, '')) <> 'AKTIF' THEN
    RAISE EXCEPTION 'Penambahan Time Off baru hanya dapat dibuat untuk karyawan aktif.' USING ERRCODE = '22023';
  END IF;

  v_kode := upper(btrim(coalesce(nullif(p_kode_cuti, ''), CASE WHEN v_action = 'UPDATE' THEN v_old.kode_cuti ELSE '' END)));
  IF v_kode = '' THEN
    RAISE EXCEPTION 'Jenis Time Off wajib dipilih.' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_master
  FROM public.master_cuti
  WHERE upper(btrim(kode)) = v_kode
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Kode Time Off % tidak terdaftar di master_cuti.', v_kode USING ERRCODE = '22023';
  END IF;

  v_mulai := coalesce(p_tanggal_mulai, CASE WHEN v_action = 'UPDATE' THEN v_old.tanggal_mulai ELSE NULL END);
  v_selesai := coalesce(p_tanggal_selesai, CASE WHEN v_action = 'UPDATE' THEN v_old.tanggal_selesai ELSE NULL END);
  IF v_mulai IS NULL OR v_selesai IS NULL THEN
    RAISE EXCEPTION 'Tanggal mulai dan tanggal selesai wajib diisi.' USING ERRCODE = '22023';
  END IF;
  IF v_selesai < v_mulai THEN
    RAISE EXCEPTION 'Tanggal selesai tidak boleh lebih awal dari tanggal mulai.' USING ERRCODE = '22023';
  END IF;

  v_total_hari := CASE
    WHEN p_total_hari IS NOT NULL THEN p_total_hari
    WHEN v_action = 'UPDATE' AND v_mulai = v_old.tanggal_mulai AND v_selesai = v_old.tanggal_selesai AND v_old.total_hari IS NOT NULL THEN v_old.total_hari
    ELSE (v_selesai - v_mulai + 1)
  END;
  IF v_total_hari IS NULL OR v_total_hari < 1 OR v_total_hari > 366 THEN
    RAISE EXCEPTION 'Total hari harus antara 1 sampai 366 hari.' USING ERRCODE = '22023';
  END IF;

  v_alasan := coalesce(
    nullif(btrim(coalesce(p_alasan, '')), ''),
    CASE WHEN v_action = 'UPDATE' THEN nullif(btrim(coalesce(v_old.alasan, '')), '') ELSE NULL END,
    v_reason
  );

  v_sa := upper(btrim(coalesce(nullif(p_status_atasan, ''), CASE WHEN v_action = 'UPDATE' THEN v_old.status_atasan ELSE 'PENDING' END)));
  v_sh := upper(btrim(coalesce(nullif(p_status_hr, ''), CASE WHEN v_action = 'UPDATE' THEN v_old.status_hr ELSE 'PENDING' END)));
  IF v_sa = 'APPROVED' THEN v_sa := 'DISETUJUI'; END IF;
  IF v_sa = 'REJECTED' THEN v_sa := 'DITOLAK'; END IF;
  IF v_sa = 'CANCELLED' THEN v_sa := 'DIBATALKAN'; END IF;
  IF v_sh = 'APPROVED' THEN v_sh := 'DISETUJUI'; END IF;
  IF v_sh = 'REJECTED' THEN v_sh := 'DITOLAK'; END IF;
  IF v_sh = 'CANCELLED' THEN v_sh := 'DIBATALKAN'; END IF;

  IF v_sa NOT IN ('PENDING', 'DISETUJUI', 'DITOLAK', 'DIBATALKAN') THEN
    RAISE EXCEPTION 'Status atasan tidak valid: %.', v_sa USING ERRCODE = '22023';
  END IF;
  IF v_sh NOT IN ('PENDING', 'DISETUJUI', 'DITOLAK', 'DIBATALKAN') THEN
    RAISE EXCEPTION 'Status HR tidak valid: %.', v_sh USING ERRCODE = '22023';
  END IF;

  IF v_sa = 'DIBATALKAN' OR v_sh = 'DIBATALKAN' THEN
    v_sa := 'DIBATALKAN';
    v_sh := 'DIBATALKAN';
    v_cancel_status := 'DISETUJUI';
    v_cancelled_at := COALESCE(CASE WHEN v_action = 'UPDATE' THEN v_old.cancelled_at ELSE NULL END, now());
  ELSE
    IF v_action = 'UPDATE' AND upper(coalesce(v_old.cancel_status, '')) = 'DISETUJUI' THEN
      v_cancel_status := NULL;
      v_cancelled_at := NULL;
    ELSIF v_action = 'UPDATE' THEN
      v_cancel_status := v_old.cancel_status;
      v_cancelled_at := v_old.cancelled_at;
    ELSE
      v_cancel_status := NULL;
      v_cancelled_at := NULL;
    END IF;
  END IF;

  v_alasan_sa := CASE
    WHEN p_alasan_atasan IS NULL AND v_action = 'UPDATE' THEN v_old.alasan_atasan
    ELSE nullif(btrim(coalesce(p_alasan_atasan, '')), '')
  END;
  v_alasan_hr := CASE
    WHEN p_alasan_hr IS NULL AND v_action = 'UPDATE' THEN v_old.alasan_hr
    ELSE nullif(btrim(coalesce(p_alasan_hr, '')), '')
  END;

  v_ts_sa := CASE
    WHEN v_sa = 'PENDING' THEN NULL
    WHEN v_action = 'UPDATE' AND v_old.status_atasan = v_sa AND v_old.timestamp_atasan IS NOT NULL THEN v_old.timestamp_atasan
    ELSE now()
  END;
  v_ts_sh := CASE
    WHEN v_sh = 'PENDING' THEN NULL
    WHEN v_action = 'UPDATE' AND v_old.status_hr = v_sh AND v_old.timestamp_hr IS NOT NULL THEN v_old.timestamp_hr
    ELSE now()
  END;

  v_delegate_input := CASE
    WHEN p_delegate_to IS NULL AND v_action = 'UPDATE' THEN nullif(btrim(coalesce(v_old.delegate_to, '')), '')
    ELSE nullif(btrim(coalesce(p_delegate_to, '')), '')
  END;
  v_delegate := NULL;
  IF v_delegate_input IS NOT NULL THEN
    IF upper(v_delegate_input) = upper(btrim(v_target_emp.employee_id)) THEN
      RAISE EXCEPTION 'Delegasi pekerjaan tidak boleh sama dengan karyawan pengaju.' USING ERRCODE = '22023';
    END IF;
    SELECT k.employee_id INTO v_delegate
    FROM public.karyawan k
    WHERE upper(btrim(k.employee_id)) = upper(v_delegate_input)
    LIMIT 1;
    IF v_delegate IS NULL THEN
      RAISE EXCEPTION 'Karyawan delegasi % tidak ditemukan.', v_delegate_input USING ERRCODE = '22023';
    END IF;
  END IF;

  IF v_master.kode = 'SDR' AND COALESCE(p_dinas_luar_sakit, false) THEN
    v_sick_outside := true;
    v_sick_area := public.rh_normalize_absensi_area(p_area_sakit, NULL, NULL, true);
    IF v_sick_area IS NULL OR v_sick_area NOT IN ('Area 1', 'Area 2', 'Area 3', 'Area 4', 'Area Lain') THEN
      RAISE EXCEPTION 'Pilih area dinas luar yang valid (Area 1–4 atau Area Lain) untuk SDR.' USING ERRCODE = '22023';
    END IF;
  ELSE
    v_sick_outside := false;
    v_sick_area := NULL;
  END IF;

  -- Hitung status penggunaan CT sebelum perubahan untuk sinkronisasi delta sisa_cuti.
  IF v_action = 'UPDATE'
     AND upper(coalesce(v_old.kode_cuti, '')) = 'CT'
     AND upper(coalesce(v_old.status_atasan, '')) = 'DISETUJUI'
     AND upper(coalesce(v_old.status_hr, '')) = 'DISETUJUI'
     AND upper(coalesce(v_old.cancel_status, '')) <> 'DISETUJUI' THEN
    v_old_ct_days := GREATEST(0, COALESCE(v_old.total_hari, 0));
  END IF;
  IF v_master.kode = 'CT'
     AND v_sa = 'DISETUJUI'
     AND v_sh = 'DISETUJUI'
     AND upper(coalesce(v_cancel_status, '')) <> 'DISETUJUI' THEN
    v_new_ct_days := GREATEST(0, COALESCE(v_total_hari, 0));
  END IF;
  v_old_year := CASE WHEN v_action = 'UPDATE' AND v_old.tanggal_mulai IS NOT NULL THEN EXTRACT(YEAR FROM v_old.tanggal_mulai)::integer ELSE NULL END;
  v_new_year := EXTRACT(YEAR FROM v_mulai)::integer;

  PERFORM set_config('app.reholz_admin_adjustment', '1', true);
  PERFORM set_config('app.employee_id', v_admin.employee_id, true);
  PERFORM set_config('app.hris_role', v_admin.role, true);

  IF v_action = 'UPDATE' THEN
    v_target_id := v_old.id;
    UPDATE public.pengajuan_cuti
    SET
      employee_id = v_target_emp.employee_id,
      nama = v_target_emp.nama,
      kode_cuti = v_master.kode,
      keterangan_cuti = v_master.keterangan,
      tanggal_mulai = v_mulai,
      tanggal_selesai = v_selesai,
      total_hari = v_total_hari,
      alasan = v_alasan,
      status_atasan = v_sa,
      status_hr = v_sh,
      alasan_atasan = v_alasan_sa,
      alasan_hr = v_alasan_hr,
      timestamp_atasan = v_ts_sa,
      timestamp_hr = v_ts_sh,
      delegate_to = v_delegate,
      dinas_luar_sakit = v_sick_outside,
      area_sakit = v_sick_area,
      cancel_status = v_cancel_status,
      cancelled_at = v_cancelled_at
    WHERE id = v_target_id;
  ELSE
    v_target_id := 'CT-ADJ-' || to_char(clock_timestamp(), 'YYYYMMDDHH24MISSMS') || '-' || v_target_emp.employee_id;
    INSERT INTO public.pengajuan_cuti (
      id, employee_id, nama, kode_cuti, keterangan_cuti,
      tanggal_mulai, tanggal_selesai, total_hari, alasan, dokumen_path,
      status_atasan, status_hr, alasan_atasan, alasan_hr,
      timestamp_atasan, timestamp_hr, delegate_to, dinas_luar_sakit, area_sakit,
      cancel_status, cancelled_at
    ) VALUES (
      v_target_id, v_target_emp.employee_id, v_target_emp.nama, v_master.kode, v_master.keterangan,
      v_mulai, v_selesai, v_total_hari, v_alasan, NULL,
      v_sa, v_sh, v_alasan_sa, v_alasan_hr,
      v_ts_sa, v_ts_sh, v_delegate, v_sick_outside, v_sick_area,
      v_cancel_status, v_cancelled_at
    );
  END IF;

  -- Sinkronisasi saldo sisa_cuti CT berbasis delta (menjaga saldo carry-over/manual)
  IF v_old_ct_days > 0
     AND (v_new_ct_days = 0 OR v_old.employee_id IS DISTINCT FROM v_target_emp.employee_id OR v_old_year IS DISTINCT FROM v_new_year) THEN
    UPDATE public.sisa_cuti
    SET sisa = GREATEST(0, COALESCE(sisa, 0) + v_old_ct_days)
    WHERE employee_id = v_old.employee_id
      AND tahun = v_old_year
      AND kode_cuti = 'CT';
    IF NOT FOUND THEN
      INSERT INTO public.sisa_cuti (employee_id, tahun, kode_cuti, sisa)
      VALUES (v_old.employee_id, v_old_year, 'CT', GREATEST(0, COALESCE(public.hris_calculate_remaining_leave(v_old.employee_id, v_old_year, 'CT'), 0)))
      ON CONFLICT (employee_id, tahun, kode_cuti) DO NOTHING;
    END IF;

    IF v_new_ct_days > 0 THEN
      UPDATE public.sisa_cuti
      SET sisa = GREATEST(0, COALESCE(sisa, 0) - v_new_ct_days)
      WHERE employee_id = v_target_emp.employee_id
        AND tahun = v_new_year
        AND kode_cuti = 'CT';
      IF NOT FOUND THEN
        INSERT INTO public.sisa_cuti (employee_id, tahun, kode_cuti, sisa)
        VALUES (v_target_emp.employee_id, v_new_year, 'CT', GREATEST(0, COALESCE(public.hris_calculate_remaining_leave(v_target_emp.employee_id, v_new_year, 'CT'), 0)))
        ON CONFLICT (employee_id, tahun, kode_cuti) DO NOTHING;
      END IF;
    END IF;
  ELSIF (v_new_ct_days - v_old_ct_days) <> 0 THEN
    UPDATE public.sisa_cuti
    SET sisa = GREATEST(0, COALESCE(sisa, 0) - (v_new_ct_days - v_old_ct_days))
    WHERE employee_id = v_target_emp.employee_id
      AND tahun = v_new_year
      AND kode_cuti = 'CT';
    IF NOT FOUND THEN
      INSERT INTO public.sisa_cuti (employee_id, tahun, kode_cuti, sisa)
      VALUES (v_target_emp.employee_id, v_new_year, 'CT', GREATEST(0, COALESCE(public.hris_calculate_remaining_leave(v_target_emp.employee_id, v_new_year, 'CT'), 0)))
      ON CONFLICT (employee_id, tahun, kode_cuti) DO NOTHING;
    END IF;
  END IF;

  PERFORM set_config('app.reholz_admin_adjustment', '', true);

  v_log_detail := format(
    '%s %s %s (%s s.d. %s, %s hari) status=%s/%s alasan=%s',
    v_action, v_target_emp.employee_id, v_master.kode, v_mulai, v_selesai, v_total_hari, v_sa, v_sh, v_reason
  );

  BEGIN
    PERFORM public.log_activity(p_token, v_action, 'PENYESUAIAN_TIME_OFF', v_target_id, left(v_log_detail, 480), 'SUCCESS');
  EXCEPTION WHEN OTHERS THEN NULL;
  END;

  RETURN jsonb_build_object(
    'ok', true,
    'success', true,
    'message', CASE WHEN v_action = 'INSERT' THEN 'Data Time Off baru berhasil ditambahkan.' ELSE 'Penyesuaian data Time Off berhasil disimpan.' END,
    'id', v_target_id,
    'employee_id', v_target_emp.employee_id,
    'kode_cuti', v_master.kode,
    'tanggal_mulai', to_char(v_mulai, 'YYYY-MM-DD'),
    'tanggal_selesai', to_char(v_selesai, 'YYYY-MM-DD'),
    'total_hari', v_total_hari,
    'status_atasan', v_sa,
    'status_hr', v_sh
  );
END;
$function$;

-- 5. RPC Penyesuaian Fleksibel Reimbursement (INSERT & UPDATE) khusus SUPERADMIN
CREATE OR REPLACE FUNCTION public.hr_save_reimbursement_adjustment(
  p_token text,
  p_action text,
  p_request_id text DEFAULT NULL::text,
  p_employee_id text DEFAULT NULL::text,
  p_category text DEFAULT NULL::text,
  p_request_date date DEFAULT NULL::date,
  p_amount numeric DEFAULT NULL::numeric,
  p_note text DEFAULT NULL::text,
  p_status text DEFAULT NULL::text,
  p_manager_note text DEFAULT NULL::text,
  p_hr_note text DEFAULT NULL::text,
  p_reason text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_admin public.karyawan;
  v_action text := upper(btrim(coalesce(p_action, '')));
  v_reason text := btrim(coalesce(p_reason, ''));
  v_req_id text := nullif(btrim(coalesce(p_request_id, '')), '');
  v_old public.hr_reimbursement_requests;
  v_target_emp public.karyawan;
  v_emp_lookup text;
  v_category text;
  v_date date;
  v_amount numeric;
  v_note text;
  v_status text;
  v_mgr_note text;
  v_hr_note text;
  v_mgr_at timestamptz;
  v_mgr_by text;
  v_hr_at timestamptz;
  v_hr_by text;
  v_cancel_status text;
  v_cancelled_at timestamptz;
  v_period_start date;
  v_period_end date;
  v_limit numeric := 0;
  v_used numeric := 0;
  v_available numeric := 0;
  v_over numeric := 0;
  v_target_id text;
  v_log_detail text;
BEGIN
  v_admin := public.session_karyawan(p_token);
  IF UPPER(COALESCE(v_admin.role, '')) <> 'SUPERADMIN' THEN
    RAISE EXCEPTION 'Hanya Superadmin yang dapat menyesuaikan data Reimbursement.' USING ERRCODE = '42501';
  END IF;

  IF v_action NOT IN ('INSERT', 'UPDATE') THEN
    RAISE EXCEPTION 'Aksi penyesuaian Reimbursement tidak valid (gunakan INSERT atau UPDATE).' USING ERRCODE = '22023';
  END IF;

  IF length(v_reason) < 8 THEN
    RAISE EXCEPTION 'Alasan penyesuaian wajib diisi minimal 8 karakter.' USING ERRCODE = '22023';
  END IF;

  IF v_action = 'UPDATE' THEN
    IF v_req_id IS NULL THEN
      RAISE EXCEPTION 'ID pengajuan Reimbursement wajib dipilih untuk diubah.' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO v_old
    FROM public.hr_reimbursement_requests
    WHERE id = v_req_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Pengajuan Reimbursement tidak ditemukan.' USING ERRCODE = '22023';
    END IF;
  END IF;

  v_emp_lookup := nullif(btrim(coalesce(p_employee_id, CASE WHEN v_action = 'UPDATE' THEN v_old.employee_id ELSE '' END)), '');
  IF v_emp_lookup IS NULL THEN
    RAISE EXCEPTION 'Karyawan target wajib dipilih.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_target_emp
  FROM public.karyawan
  WHERE upper(btrim(employee_id)) = upper(v_emp_lookup)
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Karyawan % tidak ditemukan.', v_emp_lookup USING ERRCODE = '22023';
  END IF;
  IF v_action = 'INSERT' AND UPPER(COALESCE(v_target_emp.status_akun, '')) <> 'AKTIF' THEN
    RAISE EXCEPTION 'Penambahan Reimbursement baru hanya dapat dibuat untuk karyawan aktif.' USING ERRCODE = '22023';
  END IF;

  v_category := upper(btrim(coalesce(nullif(p_category, ''), CASE WHEN v_action = 'UPDATE' THEN v_old.category ELSE '' END)));
  IF v_category NOT IN ('ENTERTAIN', 'TRANSPORT') THEN
    RAISE EXCEPTION 'Kategori Reimbursement wajib ENTERTAIN atau TRANSPORT.' USING ERRCODE = '22023';
  END IF;

  v_date := coalesce(p_request_date, CASE WHEN v_action = 'UPDATE' THEN v_old.request_date ELSE NULL END);
  IF v_date IS NULL THEN
    RAISE EXCEPTION 'Tanggal pengeluaran wajib diisi.' USING ERRCODE = '22023';
  END IF;

  v_amount := coalesce(p_amount, CASE WHEN v_action = 'UPDATE' THEN v_old.amount ELSE NULL END);
  IF v_amount IS NULL OR v_amount <= 0 THEN
    RAISE EXCEPTION 'Nominal Reimbursement harus lebih dari 0.' USING ERRCODE = '22023';
  END IF;

  v_note := left(
    CASE
      WHEN p_note IS NULL AND v_action = 'UPDATE' THEN coalesce(v_old.note, '')
      ELSE btrim(coalesce(p_note, ''))
    END,
    1000
  );

  v_status := upper(btrim(coalesce(nullif(p_status, ''), CASE WHEN v_action = 'UPDATE' THEN v_old.status ELSE 'PENDING_ATASAN' END)));
  IF v_status = 'APPROVED' THEN v_status := 'DISETUJUI'; END IF;
  IF v_status = 'REJECTED' THEN v_status := 'DITOLAK_HR'; END IF;
  IF v_status = 'CANCELLED' THEN v_status := 'DIBATALKAN'; END IF;
  IF v_status NOT IN ('PENDING_ATASAN', 'PENDING_HR', 'DISETUJUI', 'DITOLAK_ATASAN', 'DITOLAK_HR', 'DIBATALKAN') THEN
    RAISE EXCEPTION 'Status Reimbursement tidak valid: %.', v_status USING ERRCODE = '22023';
  END IF;

  IF v_status = 'DIBATALKAN' THEN
    v_cancel_status := 'DISETUJUI';
    v_cancelled_at := COALESCE(CASE WHEN v_action = 'UPDATE' THEN v_old.cancelled_at ELSE NULL END, now());
  ELSE
    IF v_action = 'UPDATE' AND upper(coalesce(v_old.cancel_status, '')) = 'DISETUJUI' THEN
      v_cancel_status := NULL;
      v_cancelled_at := NULL;
    ELSIF v_action = 'UPDATE' THEN
      v_cancel_status := v_old.cancel_status;
      v_cancelled_at := v_old.cancelled_at;
    ELSE
      v_cancel_status := NULL;
      v_cancelled_at := NULL;
    END IF;
  END IF;

  v_mgr_note := CASE
    WHEN p_manager_note IS NULL AND v_action = 'UPDATE' THEN v_old.manager_note
    ELSE nullif(left(btrim(coalesce(p_manager_note, '')), 500), '')
  END;
  v_hr_note := CASE
    WHEN p_hr_note IS NULL AND v_action = 'UPDATE' THEN v_old.hr_note
    ELSE nullif(left(btrim(coalesce(p_hr_note, '')), 500), '')
  END;

  IF v_status = 'PENDING_ATASAN' THEN
    v_mgr_at := NULL;
    v_mgr_by := NULL;
    v_hr_at := NULL;
    v_hr_by := NULL;
  ELSIF v_status IN ('PENDING_HR', 'DITOLAK_ATASAN') THEN
    v_mgr_at := COALESCE(CASE WHEN v_action = 'UPDATE' THEN v_old.manager_approval_at ELSE NULL END, now());
    v_mgr_by := COALESCE(CASE WHEN v_action = 'UPDATE' THEN nullif(v_old.manager_approval_by, '') ELSE NULL END, v_admin.employee_id);
    v_hr_at := NULL;
    v_hr_by := NULL;
  ELSIF v_status IN ('DISETUJUI', 'DITOLAK_HR') THEN
    v_mgr_at := COALESCE(CASE WHEN v_action = 'UPDATE' THEN v_old.manager_approval_at ELSE NULL END, now());
    v_mgr_by := COALESCE(CASE WHEN v_action = 'UPDATE' THEN nullif(v_old.manager_approval_by, '') ELSE NULL END, v_admin.employee_id);
    v_hr_at := COALESCE(CASE WHEN v_action = 'UPDATE' THEN v_old.hr_approval_at ELSE NULL END, now());
    v_hr_by := COALESCE(CASE WHEN v_action = 'UPDATE' THEN nullif(v_old.hr_approval_by, '') ELSE NULL END, v_admin.employee_id);
  ELSE
    v_mgr_at := CASE WHEN v_action = 'UPDATE' THEN v_old.manager_approval_at ELSE NULL END;
    v_mgr_by := CASE WHEN v_action = 'UPDATE' THEN v_old.manager_approval_by ELSE NULL END;
    v_hr_at := CASE WHEN v_action = 'UPDATE' THEN v_old.hr_approval_at ELSE NULL END;
    v_hr_by := CASE WHEN v_action = 'UPDATE' THEN v_old.hr_approval_by ELSE NULL END;
  END IF;

  SELECT b.period_start, b.period_end
  INTO v_period_start, v_period_end
  FROM public.hr_reimbursement_period_bounds(v_date) b;

  INSERT INTO public.hr_reimbursement_period_locks (employee_id, category, period_start, touched_at)
  VALUES (v_target_emp.employee_id, v_category, v_period_start, now())
  ON CONFLICT (employee_id, category, period_start) DO NOTHING;

  PERFORM 1
  FROM public.hr_reimbursement_period_locks
  WHERE employee_id = v_target_emp.employee_id
    AND category = v_category
    AND period_start = v_period_start
  FOR UPDATE;

  SELECT
    CASE
      WHEN v_category = 'ENTERTAIN' THEN COALESCE(l.entertain_limit, 1800000)
      ELSE COALESCE(l.transport_limit, 1200000)
    END
  INTO v_limit
  FROM public.incentive_reimbursement_limits l
  WHERE l.id = 1
  LIMIT 1;
  IF v_limit IS NULL OR v_limit <= 0 THEN
    v_limit := CASE WHEN v_category = 'ENTERTAIN' THEN 1800000 ELSE 1200000 END;
  END IF;

  SELECT COALESCE(SUM(r.amount), 0)
  INTO v_used
  FROM public.hr_reimbursement_requests r
  WHERE upper(btrim(r.employee_id)) = upper(btrim(v_target_emp.employee_id))
    AND r.category = v_category
    AND r.period_start = v_period_start
    AND (v_req_id IS NULL OR r.id <> v_req_id)
    AND UPPER(COALESCE(r.status, '')) NOT IN ('DITOLAK_ATASAN', 'DITOLAK_HR', 'REJECTED', 'DIBATALKAN', 'CANCELLED')
    AND UPPER(COALESCE(r.cancel_status, '')) <> 'DISETUJUI';

  v_available := GREATEST(0, COALESCE(v_limit, 0) - COALESCE(v_used, 0));
  v_over := GREATEST(0, v_amount - v_available);

  IF v_action = 'UPDATE' THEN
    v_target_id := v_old.id;
    UPDATE public.hr_reimbursement_requests
    SET
      employee_id = v_target_emp.employee_id,
      category = v_category,
      request_date = v_date,
      period_start = v_period_start,
      period_end = v_period_end,
      amount = v_amount,
      budget_available_at_submission = v_available,
      over_budget_at_submission = v_over,
      note = v_note,
      status = v_status,
      manager_approval_at = v_mgr_at,
      manager_approval_by = v_mgr_by,
      manager_note = v_mgr_note,
      hr_approval_at = v_hr_at,
      hr_approval_by = v_hr_by,
      hr_note = v_hr_note,
      cancel_status = v_cancel_status,
      cancelled_at = v_cancelled_at,
      updated_at = now()
    WHERE id = v_target_id;
  ELSE
    v_target_id := 'RMB-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 20));
    INSERT INTO public.hr_reimbursement_requests (
      id, employee_id, category, request_date, period_start, period_end,
      amount, budget_available_at_submission, over_budget_at_submission,
      note, attachment_path, status,
      manager_approval_at, manager_approval_by, manager_note,
      hr_approval_at, hr_approval_by, hr_note,
      cancel_status, cancelled_at
    ) VALUES (
      v_target_id, v_target_emp.employee_id, v_category, v_date, v_period_start, v_period_end,
      v_amount, v_available, v_over,
      v_note, NULL, v_status,
      v_mgr_at, v_mgr_by, v_mgr_note,
      v_hr_at, v_hr_by, v_hr_note,
      v_cancel_status, v_cancelled_at
    );
  END IF;

  INSERT INTO public.approval_log (id, actor_id, actor_role, action_type, target_id, target_nik, status, alasan)
  VALUES (
    'RMBLOG-' || gen_random_uuid()::text,
    v_admin.employee_id,
    v_admin.role,
    'REIMBURSEMENT_ADMIN_' || v_action,
    v_target_id,
    v_target_emp.employee_id,
    v_status,
    v_reason
  );

  v_log_detail := format(
    '%s %s %s tgl=%s nominal=%s status=%s over=%s alasan=%s',
    v_action, v_target_emp.employee_id, v_category, v_date, v_amount, v_status, v_over, v_reason
  );

  BEGIN
    PERFORM public.log_activity(p_token, v_action, 'PENYESUAIAN_REIMBURSEMENT', v_target_id, left(v_log_detail, 480), 'SUCCESS');
  EXCEPTION WHEN OTHERS THEN NULL;
  END;

  RETURN jsonb_build_object(
    'ok', true,
    'success', true,
    'message', CASE WHEN v_action = 'INSERT' THEN 'Data Reimbursement baru berhasil ditambahkan.' ELSE 'Penyesuaian data Reimbursement berhasil disimpan.' END,
    'id', v_target_id,
    'employee_id', v_target_emp.employee_id,
    'category', v_category,
    'request_date', to_char(v_date, 'YYYY-MM-DD'),
    'period_start', to_char(v_period_start, 'YYYY-MM-DD'),
    'period_end', to_char(v_period_end, 'YYYY-MM-DD'),
    'amount', v_amount,
    'budget_available_at_submission', v_available,
    'over_budget_at_submission', v_over,
    'status', v_status
  );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.rh_admin_get_timeoff_range(text, date, date, text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.rh_admin_get_reimbursement_range(text, date, date, text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.hr_save_timeoff_adjustment(text, text, text, text, text, date, date, integer, text, text, text, text, text, text, boolean, text, text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.hr_save_reimbursement_adjustment(text, text, text, text, text, date, numeric, text, text, text, text, text) TO anon, authenticated, service_role;

INSERT INTO public.hris_feature_migrations (migration_key, notes)
VALUES (
  '20261217_manage_timeoff_reimbursement_adjustment',
  'Menambahkan penyesuaian fleksibel Time Off & Reimbursement (INSERT/UPDATE Superadmin), bypass H-7 khusus admin adjustment, delta sync sisa_cuti, hitung ulang periode & budget reimbursement, serta perluasan kolom rh_admin_get_timeoff_range & rh_admin_get_reimbursement_range.'
)
ON CONFLICT (migration_key) DO UPDATE SET
  applied_at = now(),
  notes = EXCLUDED.notes;

NOTIFY pgrst, 'reload schema';
