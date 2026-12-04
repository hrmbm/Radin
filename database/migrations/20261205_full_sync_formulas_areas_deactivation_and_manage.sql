-- =============================================================================
-- ReHolz HRIS Migration: 20261205_full_sync_formulas_areas_deactivation_and_manage
--
-- Scope:
--   1. Standardisasi area 100% ke "Area Sekitar" dan "Area Lain" (tanpa sisa istilah
--      "Area lainnya" / "Surabaya & Sekitarnya" pada constraint, data, maupun output RPC),
--      serta hapus trigger duplikat aaa_rh_normalize_absensi_area_trg pada public.absensi.
--   2. Sinkronisasi kode absensi (H, DL1..DLL, SDL1..SDLL, P/P1..PL, SDR-DL1..SDR-DLL)
--      pada hr_get_attendance_monitoring, hr_get_attendance_summary, dan
--      hris_incentive_calculate (ketat status VALID/DISETUJUI).
--   3. Sinkronisasi rumus insentif:
--      - Area Sekitar setara kantor, KECUALI job_code HYBRID & WFA tanpa uang makan
--        maupun subsidi transport (jam kerja tetap fleksibel).
--      - Konsolidasi hr_get_incentive_employee_recap ke hris_incentive_calculate.
--      - Perbaikan regex [[RHATT=...]] dan DL5 -> DLL, serta baca tarif extra/family dari config.
--   4. Perbaikan hr_save_attendance_adjustment agar INSERT tanggal hari ini diperbolehkan.
--   5. Validasi lampiran Time Off di server (submit_cuti membaca rh_app_rules.timeoffAttachmentRules).
--   6. Kolom & RPC Karyawan Nonaktif (deactivated_at, deactivation_reason,
--      deactivation_category, deactivation_note) + hr_get_employee_directory*.
--   7. RPC Manajemen Data berbasis rentang tanggal & penghapusan Checkpoint Sales.
-- =============================================================================

-- 1. Lepas constraint lama & trigger duplikat sebelum memperbarui fungsi & data historis.
ALTER TABLE public.absensi DROP CONSTRAINT IF EXISTS absensi_area_check;
ALTER TABLE public.pengajuan_cuti DROP CONSTRAINT IF EXISTS pengajuan_cuti_sakit_dinas_luar_check;

DROP TRIGGER IF EXISTS aaa_rh_normalize_absensi_area_trg ON public.absensi;

-- 2. Perbarui normalisasi area kanonik -> 'Area Lain' dan 'Area Sekitar' TERLEBIH DAHULU
--    agar trigger zzz_rh_normalize_absensi_area_trg memakai definisi terbaru saat UPDATE backfill.
CREATE OR REPLACE FUNCTION public.rh_normalize_absensi_area(
  p_area text,
  p_catatan text DEFAULT NULL::text,
  p_attendance_code text DEFAULT NULL::text,
  p_outside_location boolean DEFAULT NULL::boolean
)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
SET search_path TO 'pg_catalog', 'public'
AS $_$
DECLARE
  v_raw text := btrim(coalesce(p_area, ''));
  v_note text := coalesce(p_catatan, '');
  v_code text := upper(regexp_replace(btrim(coalesce(p_attendance_code, '')), '\s+', '', 'g'));
  v_marker text := '';
  v_match text[];
BEGIN
  IF v_raw = '' OR v_raw IN ('-', '—', '–') OR upper(v_raw) = 'OFFICE' THEN
    v_match := regexp_match(v_note, '\[\[RHAREA=([A-Za-z0-9 _&-]+)\]\]', 'i');
    IF v_match IS NOT NULL AND array_length(v_match, 1) >= 1 THEN
      v_raw := btrim(v_match[1]);
    ELSE
      v_raw := '';
    END IF;
  END IF;

  IF v_raw = '' THEN
    CASE v_code
      WHEN 'DL1', 'SDL1', 'P1' THEN RETURN 'Area 1';
      WHEN 'DL2', 'SDL2', 'P2' THEN RETURN 'Area 2';
      WHEN 'DL3', 'SDL3', 'P3' THEN RETURN 'Area 3';
      WHEN 'DL4', 'SDL4', 'P4' THEN RETURN 'Area 4';
      WHEN 'DLL', 'SDLL', 'PL', 'DL5', 'SDL5', 'P5', 'DL', 'SDL' THEN RETURN 'Area Lain';
      ELSE NULL;
    END CASE;
    IF p_outside_location IS TRUE THEN
      RETURN 'Area Lain';
    END IF;
    RETURN NULL;
  END IF;

  IF v_raw IN ('Area 1', 'Area 2', 'Area 3', 'Area 4', 'Area Lain', 'Area Sekitar', 'Dalam Kantor', 'Kantor') THEN
    RETURN v_raw;
  END IF;

  CASE upper(regexp_replace(v_raw, '\s+', ' ', 'g'))
    WHEN 'A1', 'DL1', 'SDL1', 'P1', 'AREA 1', 'AREA1' THEN RETURN 'Area 1';
    WHEN 'A2', 'DL2', 'SDL2', 'P2', 'AREA 2', 'AREA2' THEN RETURN 'Area 2';
    WHEN 'A3', 'DL3', 'SDL3', 'P3', 'AREA 3', 'AREA3' THEN RETURN 'Area 3';
    WHEN 'A4', 'DL4', 'SDL4', 'P4', 'AREA 4', 'AREA4' THEN RETURN 'Area 4';
    WHEN 'AX', 'A5', 'DLL', 'SDLL', 'PL', 'DL5', 'SDL5', 'P5', 'AREA LAINNYA', 'AREA LAIN', 'AREA 5', 'AREA5', 'AREA OTHER', 'OTHER' THEN
      RETURN 'Area Lain';
    WHEN 'SBY', 'AREA SEKITAR', 'SURABAYA & SEKITARNYA', 'SURABAYA DAN SEKITARNYA', 'SURABAYA SEKITAR' THEN
      RETURN 'Area Sekitar';
    WHEN 'DALAM KANTOR', 'IN OFFICE', 'INSIDE' THEN
      RETURN 'Dalam Kantor';
    WHEN 'KANTOR' THEN
      RETURN 'Kantor';
    WHEN 'OFFICE' THEN
      IF p_outside_location IS TRUE THEN
        RETURN 'Area Lain';
      END IF;
      RETURN NULL;
    ELSE NULL;
  END CASE;

  IF v_raw ~* 'surabaya.*sekitar|^area\s*sekitar$|^sby$' THEN
    RETURN 'Area Sekitar';
  END IF;
  IF v_raw ~* '^area\s*(lainnya|lain|other|5)$|^(ax|a5)$' THEN
    RETURN 'Area Lain';
  END IF;
  v_match := regexp_match(v_raw, '^area\s*([1-4])$', 'i');
  IF v_match IS NOT NULL AND array_length(v_match, 1) >= 1 THEN
    RETURN 'Area ' || v_match[1];
  END IF;

  v_match := regexp_match(v_note, '\[\[RHAREA=(A[1-5]|AX|SBY|OFFICE)\]\]', 'i');
  IF v_match IS NOT NULL AND array_length(v_match, 1) >= 1 THEN
    v_marker := upper(btrim(v_match[1]));
    CASE v_marker
      WHEN 'A1' THEN RETURN 'Area 1';
      WHEN 'A2' THEN RETURN 'Area 2';
      WHEN 'A3' THEN RETURN 'Area 3';
      WHEN 'A4' THEN RETURN 'Area 4';
      WHEN 'AX', 'A5' THEN RETURN 'Area Lain';
      WHEN 'SBY' THEN RETURN 'Area Sekitar';
      WHEN 'OFFICE' THEN
        IF p_outside_location IS TRUE THEN RETURN 'Area Lain'; END IF;
        RETURN NULL;
      ELSE NULL;
    END CASE;
  END IF;

  CASE v_code
    WHEN 'DL1', 'SDL1', 'P1' THEN RETURN 'Area 1';
    WHEN 'DL2', 'SDL2', 'P2' THEN RETURN 'Area 2';
    WHEN 'DL3', 'SDL3', 'P3' THEN RETURN 'Area 3';
    WHEN 'DL4', 'SDL4', 'P4' THEN RETURN 'Area 4';
    WHEN 'DLL', 'SDLL', 'PL', 'DL5', 'SDL5', 'P5', 'DL', 'SDL' THEN RETURN 'Area Lain';
    ELSE NULL;
  END CASE;

  IF p_outside_location IS TRUE THEN
    RETURN 'Area Lain';
  END IF;
  RETURN NULL;
END;
$_$;

-- 3. Perbarui trigger validasi luar lokasi & guard Piket/Standby SEBELUM backfill UPDATE.
CREATE OR REPLACE FUNCTION public.hris_validate_outside_location_attendance()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_area_code text;
  v_branch text;
  v_radius numeric;
  v_outside boolean;
  v_distance_is_verifiable boolean := false;
BEGIN
  v_area_code := upper(substring(COALESCE(NEW.catatan,'') from '\[\[RHAREA=(A[1-5]|AX|SBY)\]\]'));

  IF v_area_code IS NOT NULL THEN
    NEW.area := CASE v_area_code
      WHEN 'A1' THEN 'Area 1'
      WHEN 'A2' THEN 'Area 2'
      WHEN 'A3' THEN 'Area 3'
      WHEN 'A4' THEN 'Area 4'
      WHEN 'AX' THEN 'Area Lain'
      WHEN 'A5' THEN 'Area Lain'
      WHEN 'SBY' THEN 'Area Sekitar'
      ELSE 'Area Lain'
    END;
    NEW.catatan := BTRIM(regexp_replace(COALESCE(NEW.catatan,''),
      '[[:space:]]*\[\[RHAREA=(A[1-5]|AX|SBY)\]\][[:space:]]*',' ','gi'));
  ELSIF NEW.area IS NOT NULL THEN
    NEW.area := public.rh_normalize_absensi_area(NEW.area, NEW.catatan, NULL, NEW.outside_location);
  END IF;

  SELECT COALESCE(
           NULLIF(BTRIM(NEW.branch_target),''),
           NULLIF(BTRIM(NEW.employee_branch_snapshot),''),
           NULLIF(BTRIM(k.branch),'')
         )
    INTO v_branch
  FROM public.karyawan k
  WHERE k.employee_id = NEW.employee_id;

  IF v_branch IS NULL THEN
    v_branch := COALESCE(NULLIF(BTRIM(NEW.branch_target),''),
                         NULLIF(BTRIM(NEW.employee_branch_snapshot),''));
  END IF;

  SELECT lk.radius_m
    INTO v_radius
  FROM public.lokasi_kantor lk
  WHERE lk.status = 'AKTIF'
    AND LOWER(BTRIM(lk.branch)) = LOWER(BTRIM(COALESCE(v_branch,'')))
  ORDER BY lk.updated_at DESC
  LIMIT 1;

  IF NEW.distance_m IS NOT NULL THEN
    IF v_radius IS NULL THEN
      RAISE EXCEPTION 'Radius kantor aktif tidak ditemukan untuk cabang %; presensi dibatalkan.',
        COALESCE(v_branch,'(kosong)') USING ERRCODE='23514';
    END IF;
    v_distance_is_verifiable := true;
    v_outside := NEW.distance_m > v_radius;
  ELSIF TG_OP='INSERT' THEN
    RAISE EXCEPTION 'Jarak GPS hasil perhitungan server tidak tersedia; presensi dibatalkan.'
      USING ERRCODE='23514';
  ELSE
    v_outside := COALESCE(NEW.outside_location,FALSE);
  END IF;

  IF v_area_code IS NOT NULL AND v_distance_is_verifiable AND NOT v_outside THEN
    RAISE EXCEPTION 'Area luar kantor tidak sesuai: GPS berada dalam radius kantor. Perbarui lokasi GPS.'
      USING ERRCODE='23514';
  END IF;

  NEW.outside_location := COALESCE(v_outside,FALSE);

  IF NEW.tipe IN ('MASUK','PULANG') AND NEW.outside_location IS TRUE THEN
    IF NULLIF(BTRIM(COALESCE(NEW.catatan,'')),'') IS NULL THEN
      RAISE EXCEPTION 'Keterangan wajib diisi untuk presensi di luar kantor.' USING ERRCODE='23514';
    END IF;
    IF NEW.area IS NULL OR NEW.area NOT IN ('Area 1','Area 2','Area 3','Area 4','Area Lain','Area Sekitar') THEN
      RAISE EXCEPTION 'Pilih Pengaturan Lokasi yang sesuai untuk presensi di luar kantor.' USING ERRCODE='23514';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.hris_reholz_attendance_incentive_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_mode text := upper(coalesce(current_setting('app.reholz_dayoff_mode', true), ''));
  v_approver text;
  v_area_no integer;
  v_code text;
  v_norm_area text;
BEGIN
  IF NEW.tipe = 'MASUK' AND EXISTS (
    SELECT 1 FROM public.pengajuan_cuti c
    WHERE c.employee_id = NEW.employee_id
      AND c.status_atasan = 'DISETUJUI'
      AND c.status_hr = 'DISETUJUI'
      AND c.tanggal_mulai <= NEW.tanggal
      AND c.tanggal_selesai >= NEW.tanggal
  ) THEN
    RAISE EXCEPTION 'Selamat Menjalankan Time Off Anda' USING ERRCODE = 'P0001';
  END IF;

  NEW.catatan := btrim(regexp_replace(coalesce(NEW.catatan,''),
    '[[:space:]]*\[\[RHATT=(P[1-5]?|PL|SDL[1-5]|SDLL|DL[1-5]|DLL)\]\][[:space:]]*', ' ', 'gi'));

  IF NEW.tipe = 'MASUK' AND v_mode = '' AND (
       coalesce(NEW.calendar_day_type_snapshot IN ('SUNDAY','NATIONAL_HOLIDAY','JOINT_LEAVE','DAY_OFF'), false)
       OR coalesce(NEW.schedule_is_workday_snapshot = FALSE, false)
  ) THEN
    RAISE EXCEPTION 'Clock In pada hari libur harus melalui pilihan Piket atau Standby.' USING ERRCODE = '22023';
  END IF;

  IF v_mode = '' THEN
    RETURN NEW;
  END IF;
  IF NEW.tipe <> 'MASUK' THEN
    RAISE EXCEPTION 'Mode Piket/Standby hanya berlaku untuk Clock In.' USING ERRCODE = '22023';
  END IF;
  IF NOT (
    coalesce(NEW.calendar_day_type_snapshot IN ('SUNDAY','NATIONAL_HOLIDAY','JOINT_LEAVE','DAY_OFF'), false)
    OR coalesce(NEW.schedule_is_workday_snapshot = FALSE, false)
  ) THEN
    RAISE EXCEPTION 'Kalender tidak memvalidasi hari ini sebagai hari libur. Clock In Piket/Standby dibatalkan.' USING ERRCODE = '22023';
  END IF;

  v_norm_area := public.rh_normalize_absensi_area(NEW.area, NEW.catatan, NULL, NEW.outside_location);
  v_area_no := CASE v_norm_area
    WHEN 'Area 1' THEN 1
    WHEN 'Area 2' THEN 2
    WHEN 'Area 3' THEN 3
    WHEN 'Area 4' THEN 4
    WHEN 'Area Lain' THEN 5
    WHEN 'Area Sekitar' THEN 0
    ELSE NULL
  END;

  IF v_mode = 'STANDBY' THEN
    IF coalesce(NEW.outside_location,false) IS NOT TRUE OR v_area_no IS NULL OR v_area_no NOT BETWEEN 1 AND 5 THEN
      RAISE EXCEPTION 'Standby hanya berlaku untuk dinas luar Area 1–4 atau Area Lain.' USING ERRCODE = '22023';
    END IF;
    v_code := CASE WHEN v_area_no = 5 THEN 'SDLL' ELSE 'SDL' || v_area_no::text END;
  ELSIF v_mode = 'PIKET' THEN
    IF coalesce(NEW.outside_location,false) THEN
      IF v_area_no IS NULL THEN
        RAISE EXCEPTION 'Piket dinas luar wajib memiliki Area 1–4, Area Lain, atau Area Sekitar.' USING ERRCODE = '22023';
      END IF;
      v_code := CASE WHEN v_area_no = 0 THEN 'P' WHEN v_area_no = 5 THEN 'PL' ELSE 'P' || v_area_no::text END;
    ELSE
      IF NEW.area IS NOT NULL THEN
        RAISE EXCEPTION 'Piket kantor tidak boleh memiliki area dinas luar.' USING ERRCODE = '22023';
      END IF;
      v_code := 'P';
    END IF;
  ELSE
    RAISE EXCEPTION 'Mode kehadiran hari libur tidak dikenal.' USING ERRCODE = '22023';
  END IF;

  SELECT k.approval_line_id INTO v_approver
  FROM public.karyawan k
  JOIN public.karyawan a ON a.employee_id = k.approval_line_id AND a.status_akun = 'AKTIF'
  WHERE k.employee_id = NEW.employee_id;
  IF v_approver IS NULL THEN
    RAISE EXCEPTION 'Atasan langsung belum terpetakan. Hubungi HR sebelum Clock In Piket/Standby.' USING ERRCODE = '22023';
  END IF;

  NEW.atasan_id := v_approver;
  NEW.status_approval := 'PENDING_ATASAN';
  NEW.catatan := concat_ws(' ', nullif(btrim(NEW.catatan),''), '[[RHATT=' || v_code || ']]');
  RETURN NEW;
END;
$$;

-- 3b. Backfill aman data historis (bypass trigger validasi input live dengan app.reholz_admin_adjustment = '1'),
--     lalu pasang kembali CHECK constraint dengan istilah kanonik.
DO $$
BEGIN
  PERFORM set_config('app.reholz_admin_adjustment', '1', true);

  UPDATE public.absensi
  SET area = 'Area Lain'
  WHERE lower(btrim(coalesce(area, ''))) IN ('area lainnya', 'area 5', 'area5', 'ax', 'area other', 'other');

  UPDATE public.absensi
  SET area = 'Area Sekitar'
  WHERE lower(coalesce(area, '')) ~ 'surabaya.*sekitar|^sby$|^area\s*sekitar$';

  UPDATE public.absensi
  SET area = public.rh_normalize_absensi_area(area, catatan, NULL, outside_location)
  WHERE area IS NOT NULL
    AND area NOT IN ('Area 1', 'Area 2', 'Area 3', 'Area 4', 'Area Lain', 'Area Sekitar', 'Dalam Kantor', 'Kantor');

  UPDATE public.pengajuan_cuti
  SET area_sakit = CASE
    WHEN lower(btrim(coalesce(area_sakit, ''))) ~ '^area\s*1$' THEN 'Area 1'
    WHEN lower(btrim(coalesce(area_sakit, ''))) ~ '^area\s*2$' THEN 'Area 2'
    WHEN lower(btrim(coalesce(area_sakit, ''))) ~ '^area\s*3$' THEN 'Area 3'
    WHEN lower(btrim(coalesce(area_sakit, ''))) ~ '^area\s*4$' THEN 'Area 4'
    ELSE 'Area Lain'
  END
  WHERE area_sakit IS NOT NULL
    AND area_sakit NOT IN ('Area 1', 'Area 2', 'Area 3', 'Area 4', 'Area Lain');

  PERFORM set_config('app.reholz_admin_adjustment', '', true);
END
$$;

ALTER TABLE public.absensi
  ADD CONSTRAINT absensi_area_check CHECK (
    area IS NULL
    OR area = ANY (ARRAY[
      'Area 1'::text,
      'Area 2'::text,
      'Area 3'::text,
      'Area 4'::text,
      'Area Lain'::text,
      'Area Sekitar'::text,
      'Dalam Kantor'::text,
      'Kantor'::text
    ])
  );

ALTER TABLE public.pengajuan_cuti
  ADD CONSTRAINT pengajuan_cuti_sakit_dinas_luar_check CHECK (
    (COALESCE(dinas_luar_sakit, false) = false AND area_sakit IS NULL)
    OR (
      kode_cuti = 'SDR'::text
      AND COALESCE(dinas_luar_sakit, false) = true
      AND area_sakit = ANY (ARRAY['Area 1'::text, 'Area 2'::text, 'Area 3'::text, 'Area 4'::text, 'Area Lain'::text])
    )
  );

CREATE OR REPLACE FUNCTION public.submit_dayoff_attendance_with_photo(
  p_token text,
  p_tipe text,
  p_lat double precision,
  p_lon double precision,
  p_acc double precision,
  p_descriptor text,
  p_catatan text,
  p_address text,
  p_foto_base64 text,
  p_attendance_mode text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_mode text := upper(coalesce(p_attendance_mode,''));
  v_today date := (timezone('Asia/Jakarta', now()))::date;
  v_branch text;
  v_office public.lokasi_kantor%ROWTYPE;
  v_sec_branch text;
  v_sec_office public.lokasi_kantor%ROWTYPE;
  v_sec_distance double precision;
  v_distance double precision;
  v_outside boolean;
  v_area_marker text;
  v_clean_note text;
  v_submit_note text;
  v_result json;
BEGIN
  v_emp := public.session_karyawan(p_token);

  IF substring(coalesce(p_catatan,'') FROM '\[\[RHAREA=SBY\]\]') IS NOT NULL AND v_mode <> 'PIKET' THEN
    RAISE EXCEPTION 'Area Sekitar bukan kategori Standby / Dinas Luar.' USING ERRCODE = '22023';
  END IF;
  IF upper(coalesce(p_tipe,'')) <> 'MASUK' THEN
    RAISE EXCEPTION 'Mode Piket/Standby hanya berlaku untuk Clock In.' USING ERRCODE = '22023';
  END IF;
  IF v_mode NOT IN ('PIKET','STANDBY') THEN
    RAISE EXCEPTION 'Mode hari libur tidak valid.' USING ERRCODE = '22023';
  END IF;
  IF p_lat IS NULL OR p_lon IS NULL OR p_descriptor IS NULL OR p_acc IS NULL THEN
    RAISE EXCEPTION 'GPS dan verifikasi Face ID wajib tersedia.' USING ERRCODE = '22023';
  END IF;

  SELECT h.branch INTO v_branch
  FROM public.attendance_employee_branch_history h
  WHERE h.employee_id = v_emp.employee_id
    AND h.effective_from <= v_today
    AND (h.effective_to IS NULL OR h.effective_to >= v_today)
  ORDER BY h.effective_from DESC LIMIT 1;
  v_branch := coalesce(nullif(btrim(v_branch),''), nullif(btrim(v_emp.branch),''), 'Pusat');

  SELECT * INTO v_office
  FROM public.lokasi_kantor l
  WHERE upper(btrim(l.branch)) = upper(btrim(coalesce(v_branch,'')))
    AND l.status = 'AKTIF'
  ORDER BY (l.branch = v_branch) DESC, l.updated_at DESC, l.branch
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Lokasi kantor aktif untuk branch % tidak ditemukan.', v_branch USING ERRCODE = '22023';
  END IF;

  v_distance := public.haversine_m(p_lat, p_lon, v_office.latitude, v_office.longitude);
  v_outside := v_distance > v_office.radius_m;

  FOR v_sec_branch IN
    SELECT b
    FROM unnest(public.rh_get_secondary_branches(v_emp.employee_id, v_branch, v_emp.job_code)) AS b
  LOOP
    SELECT * INTO v_sec_office
    FROM public.lokasi_kantor l
    WHERE regexp_replace(upper(btrim(l.branch)), '\s+', ' ', 'g') =
          regexp_replace(upper(btrim(v_sec_branch)), '\s+', ' ', 'g')
      AND l.status = 'AKTIF'
    ORDER BY (l.branch = v_sec_branch) DESC, l.updated_at DESC, l.branch
    LIMIT 1;
    IF FOUND THEN
      v_sec_distance := public.haversine_m(
        p_lat, p_lon, v_sec_office.latitude, v_sec_office.longitude
      );
      IF v_sec_distance <= v_sec_office.radius_m
         AND (v_outside OR v_sec_distance < v_distance) THEN
        v_office := v_sec_office;
        v_distance := v_sec_distance;
        v_outside := FALSE;
      END IF;
    END IF;
  END LOOP;

  IF coalesce(p_acc,9999) > v_office.max_accuracy_m THEN
    RAISE EXCEPTION 'Akurasi GPS terlalu rendah (% m). Maksimal % m.', round(p_acc), v_office.max_accuracy_m USING ERRCODE = '22023';
  END IF;

  v_area_marker := substring(coalesce(p_catatan,'') FROM '\[\[RHAREA=(A[1-5]|AX|SBY)\]\]');
  IF v_mode = 'STANDBY' AND NOT v_outside THEN
    RAISE EXCEPTION 'Standby hanya berlaku untuk karyawan yang dinas luar Area 1–4 atau Area Lain.' USING ERRCODE = '22023';
  END IF;
  IF v_mode = 'PIKET' AND v_outside AND v_area_marker IS NULL THEN
    RAISE EXCEPTION 'Piket dinas luar wajib memilih Area 1–4, Area Lain, atau Area Sekitar.' USING ERRCODE = '22023';
  END IF;
  IF v_mode = 'PIKET' AND NOT v_outside AND v_area_marker IS NOT NULL THEN
    RAISE EXCEPTION 'Piket kantor tidak boleh memilih area dinas luar.' USING ERRCODE = '22023';
  END IF;

  v_submit_note := btrim(regexp_replace(coalesce(p_catatan,''),
    '[[:space:]]*\[\[RHATT=(P[1-5]?|PL|SDL[1-5]|SDLL|DL[1-5]|DLL)\]\][[:space:]]*', ' ', 'gi'));
  v_clean_note := btrim(regexp_replace(coalesce(v_submit_note,''),
    '[[:space:]]*\[\[RHAREA=(A[1-5]|AX|SBY)\]\][[:space:]]*', ' ', 'gi'));
  IF v_outside AND nullif(v_clean_note,'') IS NULL THEN
    RAISE EXCEPTION 'Keterangan wajib diisi untuk Piket/Standby di luar kantor.' USING ERRCODE = '22023';
  END IF;

  PERFORM set_config('app.reholz_dayoff_mode', v_mode, true);
  v_result := public.submit_attendance_with_photo(
    p_token, 'MASUK', p_lat, p_lon, p_acc, p_descriptor, v_submit_note, coalesce(p_address,''), p_foto_base64
  );
  PERFORM set_config('app.reholz_dayoff_mode', '', true);
  RETURN v_result;
END;
$$;

-- 4. Validasi Time Off Attachment di server + Area Lain pada submit_cuti.
CREATE OR REPLACE FUNCTION public.submit_cuti(
  p_token text,
  p_kode text,
  p_mulai date,
  p_selesai date,
  p_alasan text,
  p_dokumen text,
  p_delegate_to text,
  p_sakit_dinas_luar boolean,
  p_sakit_area text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_master public.master_cuti;
  v_id text;
  v_days integer;
  v_year integer;
  v_sisa integer;
  v_delegate text := NULLIF(BTRIM(COALESCE(p_delegate_to, '')), '');
  v_sick_outside boolean := COALESCE(p_sakit_dinas_luar,false);
  v_sick_area text := NULLIF(BTRIM(COALESCE(p_sakit_area,'')), '');
  v_rules jsonb := '{}'::jsonb;
  v_attach_rules jsonb := '{}'::jsonb;
  v_attach_mode text := 'CUSTOM';
  v_attach_required boolean := false;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF UPPER(COALESCE(v_emp.role, '')) = 'ADMIN' THEN
    RAISE EXCEPTION 'Role Admin hanya dapat melihat data.' USING ERRCODE = '42501';
  END IF;
  IF p_mulai IS NULL OR p_selesai IS NULL THEN
    RAISE EXCEPTION 'Silakan pilih tanggal mulai dan selesai.' USING ERRCODE = '22023';
  END IF;
  IF p_selesai < p_mulai THEN
    RAISE EXCEPTION 'Tanggal selesai tidak boleh lebih awal dari tanggal mulai.' USING ERRCODE = '22023';
  END IF;
  IF NULLIF(BTRIM(COALESCE(p_alasan, '')), '') IS NULL THEN
    RAISE EXCEPTION 'Alasan wajib diisi.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_master
  FROM public.master_cuti
  WHERE kode = UPPER(BTRIM(COALESCE(p_kode, '')))
    AND status = 'AKTIF';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Jenis Time Off yang dipilih tidak aktif.' USING ERRCODE = '22023';
  END IF;

  IF v_sick_area IS NOT NULL AND lower(btrim(v_sick_area)) IN ('area lainnya', 'area 5', 'area5', 'ax', 'other', 'area other') THEN
    v_sick_area := 'Area Lain';
  END IF;

  IF v_master.kode <> 'SDR' AND (v_sick_outside OR v_sick_area IS NOT NULL) THEN
    RAISE EXCEPTION 'Area dinas luar sakit hanya berlaku untuk SDR.' USING ERRCODE = '22023';
  END IF;
  IF v_master.kode = 'SDR' AND v_sick_outside AND (v_sick_area IS NULL OR v_sick_area NOT IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')) THEN
    RAISE EXCEPTION 'Pilih area dinas luar yang valid (Area 1–4 atau Area Lain) untuk SDR.' USING ERRCODE = '22023';
  END IF;
  IF v_master.kode = 'SDR' AND NOT v_sick_outside THEN
    v_sick_area := NULL;
  END IF;

  -- Validasi kewajiban lampiran dari rh_app_rules.rules.timeoffAttachmentRules
  BEGIN
    SELECT r.rules INTO v_rules
    FROM public.rh_app_rules r
    WHERE r.id = 'default'
    LIMIT 1;
  EXCEPTION WHEN OTHERS THEN
    v_rules := '{}'::jsonb;
  END;
  v_attach_rules := COALESCE(v_rules->'timeoffAttachmentRules', '{}'::jsonb);
  v_attach_mode := UPPER(COALESCE(NULLIF(BTRIM(v_attach_rules->>'mode'), ''), 'CUSTOM'));

  IF v_attach_mode = 'ALL_REQUIRED' THEN
    v_attach_required := true;
  ELSIF v_attach_mode = 'ALL_OPTIONAL' THEN
    v_attach_required := false;
  ELSE
    IF jsonb_typeof(v_attach_rules->'byCode'->v_master.kode) = 'boolean' THEN
      v_attach_required := (v_attach_rules->'byCode'->>v_master.kode)::boolean;
    ELSE
      v_attach_required := COALESCE(
        (to_jsonb(v_master)->>'wajib_dokumen')::boolean,
        v_master.kode IN ('SDR','CKM','CRM','CMA','CKA','CBA','CL','CK','CIH','CIM','CTPDP','CTSPB')
      );
    END IF;
  END IF;

  IF v_attach_required AND NULLIF(BTRIM(COALESCE(p_dokumen, '')), '') IS NULL THEN
    RAISE EXCEPTION 'Lampiran dokumen wajib diunggah untuk jenis Time Off %.', v_master.kode USING ERRCODE = '22023';
  END IF;

  v_days := p_selesai - p_mulai + 1;
  v_year := EXTRACT(YEAR FROM p_mulai)::integer;

  IF v_delegate IS NOT NULL THEN
    IF v_delegate = v_emp.employee_id THEN
      RAISE EXCEPTION 'Pilih karyawan lain sebagai delegasi, atau kosongkan delegasi.' USING ERRCODE = '22023';
    END IF;
    PERFORM 1 FROM public.karyawan k
    WHERE k.employee_id = v_delegate AND k.status_akun = 'AKTIF';
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Delegasi yang dipilih bukan karyawan aktif ReHolz.' USING ERRCODE = '22023';
    END IF;
  END IF;

  IF v_master.kode = 'CT' THEN
    SELECT s.sisa INTO v_sisa
    FROM public.sisa_cuti s
    WHERE s.employee_id = v_emp.employee_id
      AND s.tahun = v_year
      AND s.kode_cuti = 'CT';
    IF NOT FOUND THEN
      v_sisa := COALESCE(public.hris_calculate_remaining_leave(v_emp.employee_id, v_year, 'CT'), 0);
    END IF;
    IF v_sisa < v_days THEN
      RAISE EXCEPTION 'Sisa cuti tahunan tidak mencukupi (tersisa: % hari).', v_sisa USING ERRCODE = '22023';
    END IF;
  END IF;

  v_id := 'CT-' || to_char(clock_timestamp(), 'YYYYMMDDHH24MISSMS') || '-' || v_emp.employee_id;
  INSERT INTO public.pengajuan_cuti (
    id, employee_id, nama, kode_cuti, keterangan_cuti,
    tanggal_mulai, tanggal_selesai, total_hari, alasan, dokumen_path,
    delegate_to, status_atasan, status_hr, dinas_luar_sakit, area_sakit
  ) VALUES (
    v_id, v_emp.employee_id, v_emp.nama, v_master.kode, v_master.keterangan,
    p_mulai, p_selesai, v_days, BTRIM(p_alasan), p_dokumen,
    v_delegate,
    CASE WHEN v_emp.approval_line_id IS NULL THEN 'DISETUJUI' ELSE 'PENDING' END,
    'PENDING',
    CASE WHEN v_master.kode='SDR' THEN v_sick_outside ELSE false END,
    CASE WHEN v_master.kode='SDR' AND v_sick_outside THEN v_sick_area ELSE NULL END
  );

  RETURN json_build_object('success', true, 'message', 'Pengajuan Time Off berhasil dikirim.', 'id', v_id);
END;
$$;

-- 5. Perbarui admin_get_attendance_history dan hr_save_attendance_adjustment (termasuk INSERT hari ini!).
CREATE OR REPLACE FUNCTION public.admin_get_attendance_history(
  p_token text,
  p_employee_id text,
  p_year integer,
  p_month integer
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $_$
DECLARE
  v_actor public.karyawan;
  v_emp_id text := btrim(coalesce(p_employee_id, ''));
  v_start date;
  v_end date;
  v_records jsonb;
BEGIN
  v_actor := public.session_karyawan(p_token);
  IF upper(btrim(coalesce(v_actor.role, ''))) NOT IN ('ADMIN', 'SUPERADMIN') THEN
    RAISE EXCEPTION 'Akses ditolak.' USING ERRCODE = '42501';
  END IF;

  v_start := make_date(p_year, p_month, 1);
  v_end := (v_start + interval '1 month - 1 day')::date;

  SELECT coalesce(jsonb_agg(row_json ORDER BY sort_date DESC, sort_time DESC, sort_ts DESC), '[]'::jsonb)
  INTO v_records
  FROM (
    SELECT
      a.tanggal AS sort_date,
      coalesce(a.jam, (timezone('Asia/Jakarta', a.timestamp))::time) AS sort_time,
      a.timestamp AS sort_ts,
      jsonb_build_object(
        'id', a.id,
        'employee_id', a.employee_id,
        'tanggal', to_char(a.tanggal, 'YYYY-MM-DD'),
        'jam', to_char(coalesce(a.jam, (timezone('Asia/Jakarta', a.timestamp))::time), 'HH24:MI:SS'),
        'tipe', a.tipe,
        'statusApproval', a.status_approval,
        'status_approval', a.status_approval,
        'catatan', coalesce(a.catatan, ''),
        'outside_location', coalesce(a.outside_location, false),
        'branch_target', coalesce(a.branch_target, ''),
        'location_gps_name', coalesce(a.branch_target, ''),
        'distance_m', a.distance_m,
        'approval_required', coalesce(a.approval_required, false),
        'area', coalesce(
          public.rh_normalize_absensi_area(to_jsonb(a)->>'area', a.catatan, to_jsonb(a)->>'attendance_code', a.outside_location),
          ''
        ),
        'attendance_mode', coalesce(
          nullif(upper(btrim(to_jsonb(a)->>'attendance_mode')), ''),
          nullif(upper(substring(coalesce(a.catatan, '') FROM '\[\[RHMODE=([^\]]+)\]\]')), ''),
          CASE
            WHEN coalesce(a.catatan, '') ~* '\[\[RHATT=SDL' THEN 'STANDBY'
            WHEN coalesce(a.catatan, '') ~* '\[\[RHATT=P([1-5]|L)?\]\]' THEN 'PIKET'
            ELSE 'REGULER'
          END
        ),
        'attendance_code', coalesce(
          nullif(upper(btrim(to_jsonb(a)->>'attendance_code')), ''),
          upper(substring(coalesce(a.catatan, '') FROM '\[\[RHATT=([^\]]+)\]\]')),
          ''
        )
      ) AS row_json
    FROM public.absensi a
    WHERE upper(btrim(a.employee_id)) = upper(v_emp_id)
      AND a.tanggal >= v_start
      AND a.tanggal <= v_end
  ) sub;

  RETURN jsonb_build_object('ok', true, 'records', v_records);
END;
$_$;

CREATE OR REPLACE FUNCTION public.hr_save_attendance_adjustment(
  p_token text,
  p_action text,
  p_attendance_id text DEFAULT NULL::text,
  p_employee_id text DEFAULT NULL::text,
  p_date date DEFAULT NULL::date,
  p_type text DEFAULT NULL::text,
  p_time text DEFAULT NULL::text,
  p_reason text DEFAULT NULL::text,
  p_area text DEFAULT NULL::text,
  p_is_outside boolean DEFAULT NULL::boolean,
  p_attendance_mode text DEFAULT NULL::text,
  p_status_approval text DEFAULT NULL::text,
  p_catatan text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $_$
DECLARE
  v_actor public.karyawan;
  v_target_emp public.karyawan;
  v_action text := upper(btrim(coalesce(p_action, '')));
  v_type_raw text := upper(regexp_replace(btrim(coalesce(p_type, '')), '[\s_-]+', ' ', 'g'));
  v_type text;
  v_reason text := btrim(coalesce(p_reason, ''));
  v_time_raw text := replace(btrim(coalesce(p_time, '')), '.', ':');
  v_time time;
  v_ts timestamp with time zone;
  v_today_wib date := (timezone('Asia/Jakarta', now()))::date;
  v_emp_id_clean text := btrim(coalesce(p_employee_id, ''));
  v_att_id_clean text := btrim(coalesce(p_attendance_id, ''));
  v_row public.absensi%ROWTYPE;
  v_branch text;
  v_area_raw text := btrim(coalesce(p_area, ''));
  v_area text := '';
  v_area_code text := '';
  v_is_outside boolean;
  v_mode text := upper(btrim(coalesce(p_attendance_mode, 'REGULER')));
  v_att_code text := '';
  v_status text;
  v_approval_required boolean := false;
  v_clean_note text;
  v_markers text := '';
  v_final_catatan text;
  v_distance double precision;
  v_target_id text;
  v_has_area_col boolean := false;
  v_has_mode_col boolean := false;
  v_has_code_col boolean := false;
  v_log_detail text;
BEGIN
  v_actor := public.session_karyawan(p_token);
  IF upper(btrim(coalesce(v_actor.role, ''))) <> 'SUPERADMIN' THEN
    RAISE EXCEPTION 'Hanya Superadmin yang dapat menyesuaikan data absensi.' USING ERRCODE = '42501';
  END IF;

  IF v_action NOT IN ('INSERT', 'UPDATE') THEN
    RAISE EXCEPTION 'Aksi penyesuaian tidak valid (harus INSERT atau UPDATE).' USING ERRCODE = '22023';
  END IF;

  v_type := CASE
    WHEN v_type_raw IN ('MASUK', 'CLOCK IN', 'CHECK IN', 'IN') THEN 'MASUK'
    WHEN v_type_raw IN ('PULANG', 'CLOCK OUT', 'CHECK OUT', 'OUT') THEN 'PULANG'
    ELSE ''
  END;
  IF v_type = '' THEN
    RAISE EXCEPTION 'Jenis absensi tidak valid (harus MASUK atau PULANG).' USING ERRCODE = '22023';
  END IF;

  IF p_date IS NULL THEN
    RAISE EXCEPTION 'Tanggal absensi wajib diisi.' USING ERRCODE = '22023';
  END IF;

  IF p_date > v_today_wib THEN
    RAISE EXCEPTION 'Penyesuaian data absensi hanya diperbolehkan sampai tanggal hari ini (%).', to_char(v_today_wib, 'YYYY-MM-DD') USING ERRCODE = '22023';
  END IF;

  IF v_time_raw !~ '^\d{1,2}:\d{2}(:\d{2})?$' THEN
    RAISE EXCEPTION 'Format jam absensi tidak valid (%). Gunakan HH:MM.', coalesce(p_time, '') USING ERRCODE = '22023';
  END IF;
  v_time := v_time_raw::time;
  v_ts := ((p_date::text || ' ' || to_char(v_time, 'HH24:MI:SS'))::timestamp AT TIME ZONE 'Asia/Jakarta');

  IF char_length(v_reason) < 8 THEN
    RAISE EXCEPTION 'Alasan penyesuaian minimal 8 karakter.' USING ERRCODE = '22023';
  END IF;

  IF v_emp_id_clean = '' THEN
    RAISE EXCEPTION 'NIK karyawan wajib diisi.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_target_emp
  FROM public.karyawan k
  WHERE upper(btrim(k.employee_id)) = upper(v_emp_id_clean)
  ORDER BY (k.employee_id = v_emp_id_clean) DESC
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Karyawan % tidak ditemukan.', v_emp_id_clean USING ERRCODE = 'P0002';
  END IF;

  SELECT h.branch INTO v_branch
  FROM public.attendance_employee_branch_history h
  WHERE h.employee_id = v_target_emp.employee_id
    AND h.effective_from <= p_date
    AND (h.effective_to IS NULL OR h.effective_to >= p_date)
  ORDER BY h.effective_from DESC
  LIMIT 1;
  v_branch := coalesce(nullif(btrim(v_branch), ''), nullif(btrim(v_target_emp.branch), ''), 'Pusat');

  IF v_area_raw <> '' THEN
    IF v_area_raw ~* 'surabaya.*sekitar|area\s*sekitar|^sby$' THEN
      v_area := 'Area Sekitar';
      v_area_code := 'SBY';
    ELSIF v_area_raw ~* '^area\s*(lain|lainnya|other|5)\b|^(ax|a5)$' THEN
      v_area := 'Area Lain';
      v_area_code := 'AX';
    ELSIF v_area_raw ~* '^area\s*1\b|^a1$' THEN
      v_area := 'Area 1';
      v_area_code := 'A1';
    ELSIF v_area_raw ~* '^area\s*2\b|^a2$' THEN
      v_area := 'Area 2';
      v_area_code := 'A2';
    ELSIF v_area_raw ~* '^area\s*3\b|^a3$' THEN
      v_area := 'Area 3';
      v_area_code := 'A3';
    ELSIF v_area_raw ~* '^area\s*4\b|^a4$' THEN
      v_area := 'Area 4';
      v_area_code := 'A4';
    ELSIF v_area_raw ~* 'dalam\s*kantor|^kantor$|^office$' THEN
      v_area := '';
      v_area_code := '';
    ELSE
      v_area := coalesce(public.rh_normalize_absensi_area(v_area_raw, NULL, NULL, p_is_outside), '');
    END IF;
  END IF;

  IF v_mode NOT IN ('REGULER', 'PIKET', 'STANDBY') THEN
    v_mode := 'REGULER';
  END IF;

  v_is_outside := coalesce(p_is_outside, v_area <> '');
  IF NOT v_is_outside THEN
    v_area := '';
    v_area_code := '';
  END IF;

  IF v_mode = 'STANDBY' THEN
    v_att_code := CASE
      WHEN v_area_code IN ('A1', 'A2', 'A3', 'A4') THEN 'SDL' || substr(v_area_code, 2, 1)
      WHEN v_area_code = 'AX' THEN 'SDLL'
      ELSE ''
    END;
  ELSIF v_mode = 'PIKET' THEN
    v_att_code := CASE
      WHEN NOT v_is_outside OR v_area_code = 'SBY' OR v_area_code = '' THEN 'P'
      WHEN v_area_code IN ('A1', 'A2', 'A3', 'A4') THEN 'P' || substr(v_area_code, 2, 1)
      WHEN v_area_code = 'AX' THEN 'PL'
      ELSE 'P'
    END;
  ELSIF v_is_outside THEN
    v_att_code := CASE
      WHEN v_area_code IN ('A1', 'A2', 'A3', 'A4') THEN 'DL' || substr(v_area_code, 2, 1)
      WHEN v_area_code = 'AX' THEN 'DLL'
      WHEN v_area_code = 'SBY' THEN 'H'
      ELSE ''
    END;
  ELSE
    v_att_code := 'H';
  END IF;

  v_clean_note := btrim(regexp_replace(
    regexp_replace(
      regexp_replace(coalesce(p_catatan, ''), '\[\[RHAREA=[^\]]+\]\]', '', 'gi'),
      '\[\[RHATT=[^\]]+\]\]', '', 'gi'
    ),
    '\[\[RHMODE=[^\]]+\]\]', '', 'gi'
  ));
  v_clean_note := regexp_replace(v_clean_note, '\s+', ' ', 'g');

  IF v_mode IN ('PIKET', 'STANDBY') THEN
    v_markers := trim(v_markers || ' [[RHMODE=' || v_mode || ']]');
  END IF;
  IF v_att_code <> '' AND v_att_code <> 'H' THEN
    v_markers := trim(v_markers || ' [[RHATT=' || v_att_code || ']]');
  END IF;
  IF v_is_outside AND v_area_code <> '' THEN
    v_markers := trim(v_markers || ' [[RHAREA=' || v_area_code || ']]');
  END IF;

  v_final_catatan := btrim(trim(v_markers || ' ' || coalesce(v_clean_note, '')));

  SELECT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='absensi' AND column_name='area') INTO v_has_area_col;
  SELECT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='absensi' AND column_name='attendance_mode') INTO v_has_mode_col;
  SELECT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='absensi' AND column_name='attendance_code') INTO v_has_code_col;

  PERFORM set_config('app.reholz_admin_adjustment', '1', true);

  IF v_action = 'UPDATE' THEN
    IF v_att_id_clean <> '' THEN
      SELECT * INTO v_row
      FROM public.absensi a
      WHERE a.id = v_att_id_clean
        AND upper(btrim(a.employee_id)) = upper(v_target_emp.employee_id)
      LIMIT 1;
    END IF;

    IF NOT FOUND AND v_att_id_clean = '' THEN
      SELECT * INTO v_row
      FROM public.absensi a
      WHERE upper(btrim(a.employee_id)) = upper(v_target_emp.employee_id)
        AND a.tanggal = p_date
        AND upper(btrim(a.tipe)) = v_type
      ORDER BY a.timestamp DESC
      LIMIT 1;
    END IF;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Catatan presensi target tidak ditemukan untuk diperbarui.' USING ERRCODE = 'P0002';
    END IF;

    v_target_id := v_row.id;
    v_status := nullif(upper(btrim(coalesce(p_status_approval, ''))), '');
    IF v_status IS NULL THEN
      v_status := coalesce(nullif(upper(btrim(v_row.status_approval)), ''), 'VALID');
    END IF;
    IF v_status NOT IN ('VALID', 'DISETUJUI', 'PENDING_ATASAN', 'PENDING_HR', 'DITOLAK', 'DITOLAK_ATASAN', 'DITOLAK_HR') THEN
      RAISE EXCEPTION 'Status validasi tidak valid: %.', v_status USING ERRCODE = '22023';
    END IF;

    v_approval_required := v_status IN ('PENDING_ATASAN', 'PENDING_HR');
    v_distance := CASE WHEN v_is_outside THEN greatest(coalesce(v_row.distance_m, 0), 500) ELSE 0 END;

    IF p_catatan IS NULL AND p_area IS NULL AND p_is_outside IS NULL AND p_attendance_mode IS NULL THEN
      v_final_catatan := v_row.catatan;
      v_is_outside := coalesce(v_row.outside_location, false);
      v_distance := coalesce(v_row.distance_m, 0);
      v_area := coalesce(public.rh_normalize_absensi_area(to_jsonb(v_row)->>'area', v_row.catatan, to_jsonb(v_row)->>'attendance_code', v_is_outside), '');
    END IF;

    EXECUTE
      'UPDATE public.absensi SET ' ||
      'tanggal = $1, jam = $2, timestamp = $3, tipe = $4, catatan = $5, ' ||
      'outside_location = $6, branch_target = $7, distance_m = $8, ' ||
      'status_approval = $9, approval_required = $10, atasan_id = $11' ||
      CASE WHEN v_has_area_col AND (p_area IS NOT NULL OR p_is_outside IS NOT NULL) THEN ', area = $12' ELSE '' END ||
      CASE WHEN v_has_mode_col AND p_attendance_mode IS NOT NULL THEN ', attendance_mode = $13' ELSE '' END ||
      CASE WHEN v_has_code_col AND (p_area IS NOT NULL OR p_is_outside IS NOT NULL OR p_attendance_mode IS NOT NULL) THEN ', attendance_code = $14' ELSE '' END ||
      ' WHERE id = $15'
    USING
      p_date, v_time, v_ts, v_type, v_final_catatan,
      v_is_outside, coalesce(nullif(btrim(v_row.branch_target), ''), v_branch), v_distance,
      v_status, v_approval_required,
      CASE WHEN v_approval_required THEN coalesce(v_row.atasan_id, v_target_emp.approval_line_id) ELSE v_row.atasan_id END,
      CASE WHEN v_is_outside THEN nullif(v_area, '') ELSE NULL END,
      v_mode,
      nullif(v_att_code, ''),
      v_target_id;
  ELSE
    v_status := coalesce(nullif(upper(btrim(coalesce(p_status_approval, ''))), ''), 'VALID');
    IF v_status NOT IN ('VALID', 'DISETUJUI', 'PENDING_ATASAN', 'PENDING_HR', 'DITOLAK', 'DITOLAK_ATASAN', 'DITOLAK_HR') THEN
      RAISE EXCEPTION 'Status validasi tidak valid: %.', v_status USING ERRCODE = '22023';
    END IF;

    v_approval_required := v_status IN ('PENDING_ATASAN', 'PENDING_HR');
    v_distance := CASE WHEN v_is_outside THEN 500 ELSE 0 END;
    v_target_id := 'ABS-ADJ-' || to_char(p_date, 'YYYYMMDD') || replace(to_char(v_time, 'HH24MISS'), ':', '') || '-' || v_target_emp.employee_id;

    EXECUTE
      'INSERT INTO public.absensi (' ||
      'id, employee_id, tanggal, jam, timestamp, tipe, catatan, branch_target, distance_m, outside_location, ' ||
      'status_approval, atasan_id, approval_required, face_match, face_local_precheck' ||
      CASE WHEN v_has_area_col THEN ', area' ELSE '' END ||
      CASE WHEN v_has_mode_col THEN ', attendance_mode' ELSE '' END ||
      CASE WHEN v_has_code_col THEN ', attendance_code' ELSE '' END ||
      ') VALUES (' ||
      '$1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, true, false' ||
      CASE WHEN v_has_area_col THEN ', $14' ELSE '' END ||
      CASE WHEN v_has_mode_col THEN ', $15' ELSE '' END ||
      CASE WHEN v_has_code_col THEN ', $16' ELSE '' END ||
      ')'
    USING
      v_target_id, v_target_emp.employee_id, p_date, v_time, v_ts, v_type, v_final_catatan,
      v_branch, v_distance, v_is_outside, v_status,
      CASE WHEN v_approval_required THEN v_target_emp.approval_line_id ELSE NULL END,
      v_approval_required,
      CASE WHEN v_has_area_col THEN CASE WHEN v_is_outside THEN nullif(v_area, '') ELSE NULL END ELSE NULL END,
      CASE WHEN v_has_mode_col THEN v_mode ELSE NULL END,
      nullif(v_att_code, '');
  END IF;

  PERFORM set_config('app.reholz_admin_adjustment', '', true);

  v_log_detail := format(
    '%s %s %s %s jam=%s lokasi=%s mode=%s status=%s alasan=%s',
    v_action, v_target_emp.employee_id, p_date, v_type, to_char(v_time, 'HH24:MI'),
    CASE WHEN v_is_outside THEN coalesce(nullif(v_area, ''), 'Luar Kantor') ELSE 'Dalam Kantor' END,
    v_mode, v_status, v_reason
  );

  BEGIN
    PERFORM public.log_activity(p_token, v_action, 'PENYESUAIAN_ABSENSI', v_target_id, left(v_log_detail, 480), 'OK');
  EXCEPTION WHEN OTHERS THEN NULL;
  END;

  RETURN jsonb_build_object(
    'ok', true,
    'success', true,
    'message', 'Penyesuaian data absensi berhasil disimpan.',
    'id', v_target_id,
    'employee_id', v_target_emp.employee_id,
    'tanggal', to_char(p_date, 'YYYY-MM-DD'),
    'jam', to_char(v_time, 'HH24:MI:SS'),
    'tipe', v_type,
    'area', CASE WHEN v_is_outside THEN nullif(v_area, '') ELSE NULL END,
    'outside_location', v_is_outside,
    'attendance_mode', v_mode,
    'attendance_code', nullif(v_att_code, ''),
    'status_approval', v_status,
    'catatan', coalesce(v_final_catatan, '')
  );
END;
$_$;

-- 6. Sinkronisasi hr_get_attendance_summary dan hr_get_attendance_monitoring
--    (ketat status VALID/DISETUJUI untuk kode & hitungan DL/SDL/P/H + Area Sekitar/Area Lain).
CREATE OR REPLACE FUNCTION public.hr_get_attendance_summary(
  p_token text,
  p_start_date date,
  p_end_date date
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_rows jsonb;
  v_is_approver boolean := false;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_is_approver := EXISTS (SELECT 1 FROM public.karyawan b WHERE b.approval_line_id=v_emp.employee_id AND b.status_akun='AKTIF');
  IF UPPER(COALESCE(v_emp.role, '')) NOT IN ('HR','ADMIN','SUPERADMIN') AND NOT v_is_approver THEN
    RAISE EXCEPTION 'Access denied.' USING ERRCODE='42501';
  END IF;
  IF p_start_date IS NULL OR p_end_date IS NULL OR p_start_date > p_end_date OR p_end_date - p_start_date > 400 THEN
    RAISE EXCEPTION 'Invalid summary range (maximum 401 days).';
  END IF;

  WITH dates AS (
    SELECT d::date AS dt
    FROM generate_series(p_start_date, p_end_date, interval '1 day') d
  ), emp_days AS (
    SELECT
      k.employee_id::text AS employee_id,
      k.nama,
      k.organization,
      k.job_position,
      k.job_code,
      k.status_akun,
      k.join_date,
      k.contract_end_date,
      d.dt,
      COALESCE(h.branch, NULLIF(BTRIM(k.branch),''), 'Pusat') AS profile_branch
    FROM public.karyawan k
    CROSS JOIN dates d
    LEFT JOIN LATERAL (
      SELECT bh.branch
      FROM public.attendance_employee_branch_history bh
      WHERE bh.employee_id = k.employee_id::text
        AND bh.effective_from <= d.dt
        AND (bh.effective_to IS NULL OR bh.effective_to >= d.dt)
      ORDER BY bh.effective_from DESC
      LIMIT 1
    ) h ON TRUE
    WHERE (k.join_date IS NULL OR k.join_date <= d.dt)
      AND (UPPER(COALESCE(k.status_akun,'')) = 'AKTIF' OR d.dt <= COALESCE(k.deactivated_at, (k.updated_at AT TIME ZONE 'Asia/Jakarta')::date))
      AND (UPPER(COALESCE(v_emp.role,'')) IN ('HR','ADMIN','SUPERADMIN') OR k.approval_line_id = v_emp.employee_id)
  ), actual AS (
    SELECT
      a.employee_id::text AS employee_id,
      a.tanggal AS dt,
      MIN(a.jam) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')) AS check_in,
      MAX(a.jam) FILTER (WHERE a.tipe='PULANG' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')) AS check_out,
      MAX(a.employee_branch_snapshot) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')) AS event_branch,
      MAX(a.shift_name_snapshot) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')) AS event_shift_name,
      MAX(a.shift_code_snapshot) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')) AS event_shift_code,
      MAX(a.shift_label_snapshot) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')) AS event_shift_label,
      MAX(a.scheduled_check_in_snapshot) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')) AS event_scheduled_in,
      MAX(a.scheduled_check_out_snapshot) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')) AS event_scheduled_out,
      MAX(a.calendar_day_type_snapshot) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')) AS event_day_type,
      COALESCE(
        MAX(upper(substring(COALESCE(a.catatan,'') FROM '\[\[RHATT=(H|DL[1-5]?|DLL|SDL[1-5]?|SDLL|P[1-5]?|PL)\]\]')))
          FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')),
        MAX(upper(substring(COALESCE(a.catatan,'') FROM '\[\[RHATT=(H|DL[1-5]?|DLL|SDL[1-5]?|SDLL|P[1-5]?|PL)\]\]')))
          FILTER (WHERE a.tipe='PULANG' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI'))
      ) AS event_attendance_marker,
      public.rh_normalize_absensi_area(
        MAX(a.area) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')),
        MAX(a.catatan) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')),
        NULL,
        BOOL_OR(COALESCE(a.outside_location,FALSE)) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI'))
      ) AS first_in_area,
      COALESCE(BOOL_OR(COALESCE(a.outside_location,FALSE)) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')),FALSE) AS first_in_outside,
      CASE
        WHEN BOOL_OR(COALESCE(a.outside_location,FALSE)) FILTER (WHERE COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')) IS TRUE THEN
          public.rh_normalize_absensi_area(
            COALESCE(
              MAX(a.area) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI') AND COALESCE(a.outside_location,FALSE) IS TRUE),
              MAX(a.area) FILTER (WHERE a.tipe='PULANG' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI') AND COALESCE(a.outside_location,FALSE) IS TRUE)
            ),
            COALESCE(
              MAX(a.catatan) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI') AND COALESCE(a.outside_location,FALSE) IS TRUE),
              MAX(a.catatan) FILTER (WHERE a.tipe='PULANG' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI') AND COALESCE(a.outside_location,FALSE) IS TRUE)
            ),
            NULL,
            TRUE
          )
        ELSE NULL::text
      END AS event_area,
      COALESCE(BOOL_OR(COALESCE(a.outside_location,FALSE)) FILTER (WHERE COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')), FALSE) AS outside_any
    FROM public.absensi a
    WHERE a.tanggal BETWEEN p_start_date AND p_end_date
      AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')
    GROUP BY a.employee_id, a.tanggal
  ), emp_actual AS (
    SELECT
      e.*,
      a.check_in,
      a.check_out,
      a.event_shift_name,
      a.event_shift_code,
      a.event_shift_label,
      a.event_scheduled_in,
      a.event_scheduled_out,
      a.event_day_type,
      a.event_attendance_marker,
      a.event_area,
      a.first_in_area,
      a.first_in_outside,
      a.outside_any,
      COALESCE(a.event_branch, e.profile_branch) AS resolved_branch
    FROM emp_days e
    LEFT JOIN actual a ON a.employee_id = e.employee_id AND a.dt = e.dt
  ), resolved_day_types AS (
    SELECT
      u.dt,
      u.branch_key,
      public.attendance_resolved_day_type(u.dt, u.branch_sample) AS resolved_day_type
    FROM (
      SELECT
        ea.dt,
        LOWER(BTRIM(ea.resolved_branch)) AS branch_key,
        MIN(ea.resolved_branch) AS branch_sample
      FROM emp_actual ea
      GROUP BY ea.dt, LOWER(BTRIM(ea.resolved_branch))
    ) u
  ), base AS (
    SELECT
      ea.employee_id,
      ea.nama,
      ea.organization,
      ea.job_position,
      ea.job_code,
      ea.status_akun,
      ea.join_date,
      ea.contract_end_date,
      ea.dt,
      ea.profile_branch,
      ea.check_in,
      ea.check_out,
      ea.event_attendance_marker,
      ea.event_area,
      ea.first_in_area,
      COALESCE(ea.first_in_outside,FALSE) AS first_in_outside,
      COALESCE(ea.outside_any,FALSE) AS outside_any,
      ea.resolved_branch AS branch,
      COALESCE(ea.event_shift_name,r.shift_name) AS shift_name,
      COALESCE(ea.event_shift_code,r.shift_code) AS shift_code,
      COALESCE(ea.event_shift_label,r.shift_label) AS shift_label,
      COALESCE(ea.event_scheduled_in,r.scheduled_check_in) AS scheduled_in,
      COALESCE(ea.event_scheduled_out,r.scheduled_check_out) AS scheduled_out,
      COALESCE(ea.event_day_type, rdt.resolved_day_type) AS day_type,
      COALESCE(r.is_workday,FALSE) AS rule_is_workday,
      lv.kode_cuti AS time_off_code,
      lv.total_hari AS time_off_days,
      COALESCE(lv.dinas_luar_sakit,false) AS sick_outside_leave,
      public.rh_normalize_absensi_area(lv.area_sakit, NULL, NULL, COALESCE(lv.dinas_luar_sakit,false)) AS sick_outside_area
    FROM emp_actual ea
    JOIN resolved_day_types rdt
      ON rdt.dt = ea.dt AND rdt.branch_key = LOWER(BTRIM(ea.resolved_branch))
    LEFT JOIN LATERAL (
      SELECT sr.*
      FROM public.attendance_schedule_rules sr
      WHERE LOWER(BTRIM(sr.branch)) = LOWER(BTRIM(ea.resolved_branch))
        AND sr.effective_from <= ea.dt
        AND (sr.effective_to IS NULL OR sr.effective_to >= ea.dt)
        AND (
          rdt.resolved_day_type NOT IN ('SUNDAY','NATIONAL_HOLIDAY','DAY_OFF')
          OR (EXTRACT(ISODOW FROM ea.dt)::integer = 7 AND rdt.resolved_day_type = 'WORKING_DAY')
        )
        AND (
          sr.day_of_week = EXTRACT(ISODOW FROM ea.dt)::integer
          OR (EXTRACT(ISODOW FROM ea.dt)::integer = 7 AND rdt.resolved_day_type = 'WORKING_DAY' AND sr.day_of_week BETWEEN 1 AND 6 AND sr.is_workday = TRUE)
        )
        AND NOT (
          EXTRACT(ISODOW FROM ea.dt)::integer = 7 AND rdt.resolved_day_type = 'WORKING_DAY' AND sr.day_of_week = 7 AND sr.is_workday = FALSE
        )
      ORDER BY
        CASE WHEN sr.day_of_week = EXTRACT(ISODOW FROM ea.dt)::integer THEN 0 ELSE 1 END,
        sr.effective_from DESC,
        sr.day_of_week
      LIMIT 1
    ) r ON TRUE
    LEFT JOIN LATERAL (
      SELECT c.kode_cuti, c.total_hari, c.dinas_luar_sakit, c.area_sakit
      FROM public.pengajuan_cuti c
      WHERE c.employee_id=ea.employee_id
        AND c.status_atasan='DISETUJUI'
        AND c.status_hr='DISETUJUI'
        AND c.tanggal_mulai<=ea.dt
        AND c.tanggal_selesai>=ea.dt
      ORDER BY c.tanggal_mulai DESC, c."timestamp" DESC
      LIMIT 1
    ) lv ON TRUE
  ), final_rows AS (
    SELECT
      employee_id,
      UPPER(COALESCE(NULLIF(BTRIM(nama),''),employee_id)) AS full_name,
      branch,
      organization,
      job_position,
      job_code,
      dt AS date,
      COALESCE(shift_name, CASE WHEN day_type IN ('SUNDAY','NATIONAL_HOLIDAY','JOINT_LEAVE','DAY_OFF') THEN 'Day Off' ELSE '—' END) AS shift,
      shift_code,
      shift_label,
      to_char(scheduled_in,'HH24:MI') AS schedule_check_in,
      to_char(scheduled_out,'HH24:MI') AS schedule_check_out,
      CASE
        WHEN time_off_code='SDR' AND sick_outside_leave AND sick_outside_area='Area 1' THEN 'SDR-DL1'
        WHEN time_off_code='SDR' AND sick_outside_leave AND sick_outside_area='Area 2' THEN 'SDR-DL2'
        WHEN time_off_code='SDR' AND sick_outside_leave AND sick_outside_area='Area 3' THEN 'SDR-DL3'
        WHEN time_off_code='SDR' AND sick_outside_leave AND sick_outside_area='Area 4' THEN 'SDR-DL4'
        WHEN time_off_code='SDR' AND sick_outside_leave AND sick_outside_area='Area Lain' THEN 'SDR-DLL'
        WHEN event_attendance_marker IN ('P','P1','P2','P3','P4','PL') THEN event_attendance_marker
        WHEN event_attendance_marker = 'P5' THEN 'PL'
        WHEN event_attendance_marker IN ('SDL1','SDL2','SDL3','SDL4','SDLL') THEN event_attendance_marker
        WHEN event_attendance_marker = 'SDL5' THEN 'SDLL'
        WHEN event_attendance_marker IN ('DL1','DL2','DL3','DL4','DLL') THEN event_attendance_marker
        WHEN event_attendance_marker = 'DL5' THEN 'DLL'
        WHEN COALESCE(first_in_area, event_area) = 'Area Sekitar' AND (check_in IS NOT NULL OR check_out IS NOT NULL) THEN 'H'
        WHEN COALESCE(event_attendance_marker,'') !~ '^P' AND outside_any AND COALESCE(first_in_area, event_area) = 'Area 1' THEN 'DL1'
        WHEN COALESCE(event_attendance_marker,'') !~ '^P' AND outside_any AND COALESCE(first_in_area, event_area) = 'Area 2' THEN 'DL2'
        WHEN COALESCE(event_attendance_marker,'') !~ '^P' AND outside_any AND COALESCE(first_in_area, event_area) = 'Area 3' THEN 'DL3'
        WHEN COALESCE(event_attendance_marker,'') !~ '^P' AND outside_any AND COALESCE(first_in_area, event_area) = 'Area 4' THEN 'DL4'
        WHEN COALESCE(event_attendance_marker,'') !~ '^P' AND outside_any AND COALESCE(first_in_area, event_area) = 'Area Lain' THEN 'DLL'
        WHEN (check_in IS NOT NULL OR check_out IS NOT NULL) AND day_type IN ('SUNDAY','NATIONAL_HOLIDAY','JOINT_LEAVE','DAY_OFF') THEN 'P'
        WHEN (check_in IS NOT NULL OR check_out IS NOT NULL) THEN 'H'
        WHEN time_off_code IS NOT NULL THEN time_off_code
        ELSE NULL
      END AS attendance_code,
      time_off_code,
      NULL::text AS hourly_time_off_breakdown,
      to_char(check_in,'HH24:MI') AS check_in,
      to_char(check_out,'HH24:MI') AS check_out,
      (check_in IS NOT NULL) AS has_clock_in,
      (UPPER(COALESCE(status_akun,''))='AKTIF') AS employee_is_active,
      (rule_is_workday AND day_type NOT IN ('SUNDAY','NATIONAL_HOLIDAY','JOINT_LEAVE','DAY_OFF')) AS expected_workday,
      day_type AS calendar_day_type,
      CASE
        WHEN time_off_code='SDR' AND sick_outside_leave THEN sick_outside_area
        WHEN outside_any OR COALESCE(first_in_area, '') = 'Area Sekitar' THEN COALESCE(first_in_area, event_area)
        ELSE NULL::text
      END AS area,
      ((outside_any AND COALESCE(first_in_area, event_area, '') <> 'Area Sekitar') OR (time_off_code='SDR' AND sick_outside_leave)) AS outside_location,
      CASE
        WHEN check_in IS NULL THEN '-'
        WHEN UPPER(COALESCE(job_code,'')) IN ('WFA','HYBRID')
          OR COALESCE(event_attendance_marker,'') ~ '^(DL|SDL)'
          OR (COALESCE(event_attendance_marker,'') !~ '^P' AND first_in_outside IS TRUE AND COALESCE(first_in_area,'') IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')) THEN 'Ontime'
        WHEN scheduled_in IS NULL THEN 'Ontime'
        WHEN check_in >= scheduled_in + interval '1 minute' THEN 'Late'
        ELSE 'Ontime'
      END AS punctuality_status
    FROM base
  )
  SELECT COALESCE(jsonb_agg(to_jsonb(f) ORDER BY f.date, f.branch, f.full_name), '[]'::jsonb)
    INTO v_rows
  FROM final_rows f;

  RETURN jsonb_build_object(
    'ok',true,
    'records',v_rows,
    'from_date',p_start_date,
    'to_date',p_end_date,
    'total',jsonb_array_length(v_rows)
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.hr_get_attendance_monitoring(
  p_token text,
  p_start_date date,
  p_end_date date
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_records jsonb := '[]'::jsonb;
  v_summary jsonb;
  v_summary_rows jsonb;
  v_ontime bigint := 0;
  v_late bigint := 0;
  v_early bigint := 0;
  v_no_out bigint := 0;
  v_no_in bigint := 0;
  v_has_timing boolean := false;
  v_is_approver boolean := false;
  v_full boolean := false;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_full := UPPER(COALESCE(v_emp.role, '')) IN ('HR','ADMIN','SUPERADMIN');
  v_is_approver := EXISTS (SELECT 1 FROM public.karyawan b WHERE b.approval_line_id=v_emp.employee_id AND b.status_akun='AKTIF');
  IF NOT v_full AND NOT v_is_approver THEN
    RAISE EXCEPTION 'Access denied.' USING ERRCODE = '42501';
  END IF;
  IF p_start_date IS NULL OR p_end_date IS NULL OR p_start_date > p_end_date
     OR p_end_date - p_start_date > 400 THEN
    RAISE EXCEPTION 'Invalid monitoring range (maximum 401 days).';
  END IF;

  WITH scoped_absensi AS (
    SELECT
      a.*,
      k.nama AS k_nama,
      k.job_position AS k_job_position,
      k.branch AS k_branch,
      k.job_code AS k_job_code,
      public.rh_normalize_absensi_area(a.area, a.catatan, NULL, a.outside_location) AS norm_area,
      BOOL_OR(
        a.tipe = 'MASUK'
        AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')
        AND (
          COALESCE(a.catatan,'') ~ '\[\[RHATT=(DL[1-5]?|DLL|SDL[1-5]?|SDLL)\]\]'
          OR (
            COALESCE(a.catatan,'') !~ '\[\[RHATT=P'
            AND COALESCE(a.outside_location,FALSE) IS TRUE
            AND public.rh_normalize_absensi_area(a.area, a.catatan, NULL, a.outside_location) IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')
          )
        )
      ) OVER (PARTITION BY a.employee_id, a.tanggal) AS has_outside_dl_in
    FROM public.absensi a
    LEFT JOIN public.karyawan k ON k.employee_id = a.employee_id
    WHERE a.tanggal BETWEEN p_start_date AND p_end_date
      AND (v_full OR k.approval_line_id = v_emp.employee_id)
  )
  SELECT COALESCE(
    jsonb_agg(to_jsonb(x) ORDER BY x.date DESC, x.time DESC, x.employee_name),
    '[]'::jsonb
  )
  INTO v_records
  FROM (
    SELECT
      a.id,
      UPPER(COALESCE(NULLIF(BTRIM(a.k_nama), ''), a.employee_id)) AS employee_name,
      a.employee_id,
      a.tanggal AS date,
      a.jam AS time,
      CASE WHEN a.tipe = 'MASUK' THEN 'Clock In'
           WHEN a.tipe = 'PULANG' THEN 'Clock Out' ELSE a.tipe END AS type,
      a.k_job_position AS job_position,
      CASE
        WHEN a.storage_path IS NOT NULL AND EXISTS (
          SELECT 1 FROM storage.objects o
          WHERE o.bucket_id = 'evidence' AND o.name = a.storage_path
        ) THEN a.storage_path
        WHEN NULLIF(BTRIM(a.foto_path), '') ~* '^https?://' THEN BTRIM(a.foto_path)
        WHEN NULLIF(BTRIM(a.foto_url), '') ~* '^https?://' THEN BTRIM(a.foto_url)
        ELSE NULL
      END AS photo_url,
      CASE
        WHEN a.face_distance IS NOT NULL AND a.face_match IS TRUE THEN 'Matched'
        WHEN a.face_distance IS NOT NULL AND a.face_match IS FALSE THEN 'Not matched'
        WHEN a.face_match IS TRUE THEN 'Matched'
        WHEN a.face_local_precheck IS TRUE THEN 'Local precheck only'
        ELSE NULL
      END AS face_recognition,
      NULL::text AS liveness_validation,
      COALESCE(NULLIF(BTRIM(a.employee_branch_snapshot), ''), NULLIF(BTRIM(a.k_branch), ''), 'Pusat') AS location_setting_name,
      COALESCE(NULLIF(BTRIM(a.branch_target), ''), '—') AS location_gps_name,
      a.norm_area AS area,
      a.catatan AS note,
      a.status_approval AS status_approval,
      a.address AS location_address,
      a.latitude,
      a.longitude,
      a.accuracy,
      a.distance_m,
      a.face_match,
      a.face_distance,
      a.face_local_precheck,
      a.shift_name_snapshot AS shift_name,
      a.shift_code_snapshot AS shift_code,
      a.shift_label_snapshot AS shift_label,
      to_char(a.scheduled_check_in_snapshot, 'HH24:MI') AS schedule_check_in,
      to_char(a.scheduled_check_out_snapshot, 'HH24:MI') AS schedule_check_out,
      CASE WHEN a.tipe='MASUK' THEN
        CASE WHEN UPPER(COALESCE(a.k_job_code,'')) IN ('WFA','HYBRID') OR a.has_outside_dl_in THEN 'ON_TIME'
          WHEN a.scheduled_check_in_snapshot IS NULL THEN 'ON_TIME'
          WHEN a.jam >= a.scheduled_check_in_snapshot + interval '1 minute' THEN 'LATE'
          ELSE 'ON_TIME' END
        ELSE a.punctuality_status END AS punctuality_status,
      a.attendance_warning,
      a.calendar_day_type_snapshot,
      a.employee_branch_snapshot,
      a.outside_location,
      (a.tipe='PULANG' AND a.scheduled_check_out_snapshot IS NOT NULL AND a.jam < (a.scheduled_check_out_snapshot - make_interval(mins => COALESCE(a.early_window_minutes_snapshot,0)))
        AND UPPER(COALESCE(a.k_job_code,'')) NOT IN ('WFA','HYBRID')
        AND NOT a.has_outside_dl_in) AS is_early_clock_out
    FROM scoped_absensi a
  ) x;

  WITH daily_events AS (
    SELECT
      a.employee_id::text AS employee_id,
      a.tanggal AS dt,
      BOOL_OR(a.tipe = 'MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')) AS has_in,
      BOOL_OR(a.tipe = 'PULANG' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')) AS has_out,
      MIN(a.jam) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')) AS first_in_time,
      MAX(a.scheduled_check_in_snapshot) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')) AS scheduled_in,
      substring(MAX(a.catatan) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')) FROM '\[\[RHATT=([A-Za-z0-9]+)\]\]') AS attendance_marker,
      MAX(k.job_code) AS job_code,
      BOOL_OR(COALESCE(a.outside_location,false)) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')) AS first_in_outside,
      public.rh_normalize_absensi_area(
        MAX(a.area) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')),
        MAX(a.catatan) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')),
        NULL,
        BOOL_OR(COALESCE(a.outside_location,false)) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI'))
      ) AS first_in_area,
      MAX(a.jam) FILTER (WHERE a.tipe='PULANG' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')) AS last_out,
      COALESCE(MAX(a.scheduled_check_out_snapshot) FILTER (WHERE a.tipe='PULANG' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')),
               MAX(a.scheduled_check_out_snapshot) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI'))) AS scheduled_out,
      COALESCE(MAX(a.early_window_minutes_snapshot) FILTER (WHERE a.tipe='PULANG' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')),
               MAX(a.early_window_minutes_snapshot) FILTER (WHERE a.tipe='MASUK' AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI'))) AS early_window_minutes
    FROM public.absensi a
    LEFT JOIN public.karyawan k ON k.employee_id=a.employee_id
    WHERE a.tanggal BETWEEN p_start_date AND p_end_date
      AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI')
      AND (v_full OR k.approval_line_id=v_emp.employee_id)
    GROUP BY a.employee_id, a.tanggal
  )
  SELECT
    COUNT(*) FILTER (WHERE has_in AND (
      UPPER(COALESCE(job_code,'')) IN ('WFA','HYBRID') OR COALESCE(attendance_marker,'') ~ '^(DL|SDL)' OR
      (COALESCE(attendance_marker,'') !~ '^P' AND first_in_outside IS TRUE AND COALESCE(first_in_area,'') IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')) OR
      (scheduled_in IS NOT NULL AND first_in_time < scheduled_in + interval '1 minute'))),
    COUNT(*) FILTER (WHERE has_in AND scheduled_in IS NOT NULL AND
      UPPER(COALESCE(job_code,'')) NOT IN ('WFA','HYBRID') AND COALESCE(attendance_marker,'') !~ '^(DL|SDL)' AND
      NOT (COALESCE(attendance_marker,'') !~ '^P' AND first_in_outside IS TRUE AND COALESCE(first_in_area,'') IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')) AND
      first_in_time >= scheduled_in + interval '1 minute'),
    COUNT(*) FILTER (WHERE has_out AND scheduled_out IS NOT NULL AND
      UPPER(COALESCE(job_code,'')) NOT IN ('WFA','HYBRID') AND COALESCE(attendance_marker,'') !~ '^(DL|SDL)' AND
      NOT (COALESCE(attendance_marker,'') !~ '^P' AND first_in_outside IS TRUE AND COALESCE(first_in_area,'') IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')) AND
      last_out < (scheduled_out - make_interval(mins => COALESCE(early_window_minutes,0)))),
    COUNT(*) FILTER (WHERE has_in AND NOT has_out),
    COALESCE(BOOL_OR(has_in AND (UPPER(COALESCE(job_code,'')) IN ('WFA','HYBRID') OR COALESCE(attendance_marker,'') ~ '^(DL|SDL)' OR
      (COALESCE(attendance_marker,'') !~ '^P' AND first_in_outside IS TRUE AND COALESCE(first_in_area,'') IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')) OR scheduled_in IS NOT NULL)), FALSE)
  INTO v_ontime, v_late, v_early, v_no_out, v_has_timing
  FROM daily_events;

  v_summary_rows := (public.hr_get_attendance_summary(p_token, p_start_date, p_end_date) -> 'records');
  IF v_summary_rows IS NOT NULL AND jsonb_typeof(v_summary_rows) = 'array' THEN
    SELECT COUNT(*)
    INTO v_no_in
    FROM jsonb_array_elements(v_summary_rows) r
    WHERE COALESCE((r ->> 'employee_is_active')::boolean, FALSE) = TRUE
      AND COALESCE((r ->> 'has_clock_in')::boolean, FALSE) = FALSE;
  END IF;

  IF NOT v_has_timing THEN
    v_ontime := NULL;
    v_late := NULL;
  END IF;

  v_summary := jsonb_build_object(
    'ontime', v_ontime,
    'lateClockIn', v_late,
    'earlyClockOut', v_early,
    'noClockOut', v_no_out,
    'noClockIn', v_no_in
  );

  RETURN jsonb_build_object(
    'ok', true,
    'summary', v_summary,
    'records', COALESCE(v_records, '[]'::jsonb),
    'total', jsonb_array_length(COALESCE(v_records, '[]'::jsonb)),
    'from_date', p_start_date,
    'to_date', p_end_date,
    'timezone', 'Asia/Jakarta'
  );
END;
$$;

-- 7. Sinkronisasi hris_incentive_calculate (single source of truth) + hr_get_incentive_employee_recap + hr_save_incentive_formula.
CREATE OR REPLACE FUNCTION public.hris_incentive_calculate(
  p_start_date date,
  p_end_date date,
  p_employee_id text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_formula public.incentive_formula_versions%ROWTYPE;
  v_records jsonb;
  v_cfg jsonb;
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

  WITH employees AS (
    SELECT k.employee_id, k.nama, k.branch, k.organization, k.job_position, k.job_code, k.bank_name, k.bank_account, k.join_date, k.contract_end_date
    FROM public.karyawan k
    WHERE k.status_akun = 'AKTIF'
      AND (p_employee_id IS NULL OR k.employee_id = p_employee_id)
      AND NOT EXISTS (
        SELECT 1
        FROM public.incentive_employee_exclusions AS exclusion
        WHERE exclusion.employee_id = k.employee_id
          AND exclusion.is_excluded = true
      )
  ), raw_events AS (
    SELECT a.*
    FROM public.absensi a
    JOIN employees e ON e.employee_id = a.employee_id
    WHERE a.tanggal BETWEEN p_start_date AND p_end_date
  ), daily0 AS (
    SELECT
      a.employee_id,
      a.tanggal,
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
        COALESCE(
          max(a.area) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE AND a.area IS NOT NULL),
          max(a.area) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE AND a.area IS NOT NULL)
        ),
        COALESCE(
          max(a.catatan) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')),
          max(a.catatan) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI'))
        ),
        NULL,
        bool_or(a.outside_location) FILTER (WHERE a.status_approval IN ('VALID','DISETUJUI'))
      ) AS area,
      count(DISTINCT public.rh_normalize_absensi_area(a.area, a.catatan, NULL, a.outside_location))
        FILTER (
          WHERE a.tipe IN ('MASUK','PULANG')
            AND a.status_approval IN ('VALID','DISETUJUI')
            AND a.outside_location IS TRUE
            AND public.rh_normalize_absensi_area(a.area, a.catatan, NULL, a.outside_location) IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')
        ) AS area_count,
      CASE
        upper(coalesce(
          max(substring(COALESCE(a.catatan,'') FROM '\[\[RHATT=(H|P[1-5]?|PL|SDL[1-5]|SDLL|DL[1-5]|DLL)\]\]'))
            FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')),
          max(substring(COALESCE(a.catatan,'') FROM '\[\[RHATT=(H|P[1-5]?|PL|SDL[1-5]|SDLL|DL[1-5]|DLL)\]\]'))
            FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI')),
          ''
        ))
        WHEN 'P5' THEN 'PL'
        WHEN 'SDL5' THEN 'SDLL'
        WHEN 'DL5' THEN 'DLL'
        ELSE nullif(upper(coalesce(
          max(substring(COALESCE(a.catatan,'') FROM '\[\[RHATT=(H|P[1-5]?|PL|SDL[1-5]|SDLL|DL[1-5]|DLL)\]\]'))
            FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')),
          max(substring(COALESCE(a.catatan,'') FROM '\[\[RHATT=(H|P[1-5]?|PL|SDL[1-5]|SDLL|DL[1-5]|DLL)\]\]'))
            FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI')),
          ''
        )), '')
      END AS attendance_marker,
      max(a.punctuality_status) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS punctuality_status,
      max(a.scheduled_check_in_snapshot) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS scheduled_check_in,
      max(a.late_tolerance_minutes_snapshot) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS late_tolerance_minutes,
      max(a.branch_target) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS branch_target,
      count(*) AS event_count,
      string_agg(DISTINCT a.status_approval, ', ' ORDER BY a.status_approval) AS statuses
    FROM raw_events a
    GROUP BY a.employee_id, a.tanggal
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
      NULL::time AS clock_in, NULL::time AS clock_out,
      NULL::text AS clock_in_status, NULL::text AS clock_out_status,
      FALSE AS valid_clock_in, FALSE AS valid_clock_out, FALSE AS any_final,
      FALSE AS has_pending, FALSE AS has_rejected,
      FALSE AS clock_in_outside, FALSE AS clock_out_outside,
      public.rh_normalize_absensi_area(c.area_sakit, NULL, NULL, TRUE) AS area,
      1::bigint AS area_count,
      NULL::text AS attendance_marker, NULL::text AS punctuality_status,
      NULL::time AS scheduled_check_in, NULL::integer AS late_tolerance_minutes,
      NULL::text AS branch_target,
      0::bigint AS event_count, 'APPROVED_SDR_DL'::text AS statuses,
      TRUE AS sick_outside
    FROM public.pengajuan_cuti c
    CROSS JOIN LATERAL generate_series(c.tanggal_mulai,c.tanggal_selesai,interval '1 day') g(dt)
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
      AND public.rh_normalize_absensi_area(c.area_sakit, NULL, NULL, TRUE) IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')
      AND c.status_atasan='DISETUJUI' AND c.status_hr='DISETUJUI'
      AND g.dt::date BETWEEN p_start_date AND p_end_date
      AND NOT EXISTS (SELECT 1 FROM daily0 d WHERE d.employee_id=c.employee_id AND d.tanggal=g.dt::date)
  ), daily_seed AS (
    SELECT d.*,
      EXISTS (SELECT 1 FROM public.pengajuan_cuti c WHERE c.employee_id=d.employee_id
        AND c.kode_cuti='SDR' AND c.dinas_luar_sakit IS TRUE AND c.area_sakit IS NOT NULL
        AND c.status_atasan='DISETUJUI' AND c.status_hr='DISETUJUI'
        AND c.tanggal_mulai<=d.tanggal AND c.tanggal_selesai>=d.tanggal) AS sick_outside,
      COALESCE(
        (SELECT public.rh_normalize_absensi_area(c.area_sakit, NULL, NULL, TRUE)
         FROM public.pengajuan_cuti c WHERE c.employee_id=d.employee_id
           AND c.kode_cuti='SDR' AND c.dinas_luar_sakit IS TRUE AND c.area_sakit IS NOT NULL
           AND c.status_atasan='DISETUJUI' AND c.status_hr='DISETUJUI'
           AND c.tanggal_mulai<=d.tanggal AND c.tanggal_selesai>=d.tanggal
         ORDER BY c.tanggal_mulai DESC, c."timestamp" DESC LIMIT 1),
        d.area
      ) AS effective_area
    FROM daily0 d
    UNION ALL
    SELECT sd.*, sd.area AS effective_area FROM sick_outside_days sd
  ), day0 AS (
    SELECT d.*,
      CASE WHEN d.sick_outside THEN TRUE
           WHEN d.effective_area = 'Area Sekitar' THEN FALSE
           ELSE (coalesce(d.clock_in_outside,false) OR coalesce(d.clock_out_outside,false)) END AS outside_flag,
      EXISTS (
        SELECT 1 FROM public.pengajuan_cuti c
        WHERE c.employee_id=d.employee_id
          AND c.status_atasan='DISETUJUI' AND c.status_hr='DISETUJUI'
          AND c.tanggal_mulai <= d.tanggal AND c.tanggal_selesai >= d.tanggal
          AND NOT (d.sick_outside AND c.kode_cuti='SDR' AND c.dinas_luar_sakit IS TRUE)
      ) AS timeoff_conflict
    FROM daily_seed d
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
      (UPPER(COALESCE(e.job_code,'')) IN ('HYBRID','WFA')) AS is_flexible_no_allowance,
      CASE WHEN c.sick_outside
           OR (c.attendance_code IN ('SDL1','SDL2','SDL3','SDL4','SDLL')
               AND coalesce((v_cfg->'eligibility'->>'standby_as_outside')::boolean,true))
           OR (c.outside_flag AND c.attendance_code IN ('DL1','DL2','DL3','DL4','DLL'))
        THEN NULLIF(v_cfg->'outside_rates'->c.area_rate_key->>upper(coalesce(e.job_code,'')),'')::numeric
        ELSE NULL END AS outside_rate,
      (NOT c.sick_outside AND (c.attendance_marker = 'P' OR c.attendance_marker IN ('P1','P2','P3','P4','PL'))) AS is_picket,
      (NOT c.sick_outside AND c.attendance_marker IN ('SDL1','SDL2','SDL3','SDL4','SDLL')) AS is_standby,
      (c.any_final AND NOT c.timeoff_conflict AND NOT c.sick_outside) AS attendance_eligible,
      (c.any_final AND NOT c.timeoff_conflict AND NOT c.sick_outside AND NOT c.outside_flag
        AND UPPER(COALESCE(e.job_code,'')) NOT IN ('HYBRID','WFA')
        AND coalesce(c.attendance_marker,'') NOT IN ('P1','P2','P3','P4','PL','SDL1','SDL2','SDL3','SDL4','SDLL')) AS transport_eligible,
      (c.any_final AND NOT c.timeoff_conflict AND NOT c.sick_outside) AS phone_eligible,
      (c.valid_clock_in AND NOT c.timeoff_conflict AND NOT c.sick_outside AND NOT c.outside_flag
        AND UPPER(COALESCE(e.job_code,'')) NOT IN ('HYBRID','WFA')
        AND c.on_time_by_snapshot) AS meal_eligible,
      ((c.sick_outside OR c.any_final) AND NOT c.timeoff_conflict AND (c.sick_outside OR c.area_count <= 1)
        AND (c.sick_outside OR c.outside_flag) AND c.area_rate_key IS NOT NULL
        AND (c.sick_outside OR c.attendance_code IN ('DL1','DL2','DL3','DL4','DLL')
          OR (c.attendance_code IN ('SDL1','SDL2','SDL3','SDL4','SDLL')
            AND coalesce((v_cfg->'eligibility'->>'standby_as_outside')::boolean,true)))) AS outside_eligible,
      CASE
        WHEN NOT c.sick_outside AND c.clock_in IS NOT NULL AND c.clock_out IS NOT NULL AND c.clock_out > c.clock_in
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
      CASE WHEN r.is_picket AND r.picket_paid_hours >= coalesce((v_cfg->>'piket_min_hours')::integer,4)
        THEN r.picket_paid_hours * coalesce((v_cfg->>'piket_hourly_rate')::numeric,15000) ELSE 0 END AS picket_amount_day,
      (r.is_picket AND r.picket_paid_hours >= coalesce((v_cfg->>'piket_min_hours')::integer,4)) AS picket_eligible,
      (UPPER(COALESCE(e.job_code,''))='PM'
        AND regexp_replace(upper(btrim(coalesce(e.branch,''))), '\s+', ' ', 'g') <> 'PASURUAN'
        AND regexp_replace(upper(btrim(coalesce(r.branch_target,''))), '\s+', ' ', 'g') = 'PASURUAN'
        AND NOT r.outside_flag
        AND r.any_final) AS pasuruan_visit_flag,
      array_remove(ARRAY[
        CASE WHEN r.timeoff_conflict THEN 'Konflik: ada absensi pada tanggal Time Off final; hari dikecualikan.' END,
        CASE WHEN r.area_count > 1 AND NOT r.sick_outside THEN 'Konflik area: lebih dari satu Area pada tanggal yang sama; tarif area dan Piket dikecualikan.' END,
        CASE WHEN r.has_pending THEN 'Ada event absensi yang masih menunggu approval; event pending tidak dihitung.' END,
        CASE WHEN r.has_rejected THEN 'Ada event absensi yang ditolak; event tersebut tidak dihitung.' END,
        CASE WHEN r.is_flexible_no_allowance AND NOT r.outside_flag AND NOT r.sick_outside AND r.any_final
          THEN 'Job Code ' || UPPER(COALESCE(e.job_code,'')) || ': tidak menerima uang makan & transport (jam kerja fleksibel).' END,
        CASE WHEN r.outside_flag AND NOT r.sick_outside AND r.area IS NULL THEN 'Dinas luar tanpa Area tervalidasi pada Clock In/Clock Out; tarif DL tidak dihitung.' END,
        CASE WHEN r.sick_outside AND (r.outside_rate IS NULL OR r.outside_rate <= 0) THEN 'Tarif SDR-DL belum aktif: periksa kombinasi Area dan Kode Jabatan pada Formula Insentif.' END,
        CASE WHEN r.outside_eligible AND (r.outside_rate IS NULL OR r.outside_rate <= 0) THEN 'Tarif DL untuk kombinasi Area/Job Code kosong atau nol; nominal tidak dibayarkan.' END,
        CASE WHEN r.valid_clock_in AND NOT r.is_flexible_no_allowance AND r.clock_in IS NOT NULL AND r.punctuality_status IS NULL AND r.scheduled_check_in IS NULL THEN 'Uang makan tidak dihitung: snapshot jadwal masuk tidak tersedia.' END,
        CASE WHEN r.is_picket AND (r.clock_in IS NULL OR r.clock_out IS NULL) THEN 'Piket belum memiliki pasangan Clock In dan Clock Out; jam Piket belum dapat dihitung.' END,
        CASE WHEN r.is_picket AND r.clock_in IS NOT NULL AND r.clock_out IS NOT NULL AND r.clock_out <= r.clock_in THEN 'Durasi Piket tidak valid: Clock Out tidak setelah Clock In.' END,
        CASE WHEN r.is_picket AND r.clock_in IS NOT NULL AND r.clock_out IS NOT NULL AND r.clock_out > r.clock_in
          AND r.picket_paid_hours < coalesce((v_cfg->>'piket_min_hours')::integer,4) THEN 'Durasi Piket di bawah 4 jam; nominal Piket Rp0.' END,
        CASE WHEN r.is_picket AND r.clock_in_status NOT IN ('VALID','DISETUJUI') THEN 'Piket belum mendapat persetujuan final; nominal Piket tidak dihitung.' END,
        CASE WHEN nullif(btrim(e.job_code),'') IS NULL AND r.outside_flag THEN 'Job Code kosong; tarif dinas luar tidak dihitung.' END
      ], NULL) AS day_warnings
    FROM rated r JOIN employees e ON e.employee_id=r.employee_id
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
          AND public.rh_normalize_absensi_area(a.area, a.catatan, NULL, a.outside_location) IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')) AS outside_attendance,
        BOOL_OR(a.status_approval IN ('VALID','DISETUJUI')
          AND (
            COALESCE(a.outside_location,FALSE)=FALSE
            OR public.rh_normalize_absensi_area(a.area, a.catatan, NULL, a.outside_location) = 'Area Sekitar'
          )) AS home_branch_attendance,
        BOOL_OR(a.status_approval IN ('VALID','DISETUJUI')
          AND upper(coalesce(substring(COALESCE(a.catatan,'') FROM '\[\[RHATT=(P[1-5]?|PL|SDL[1-5]|SDLL)\]\]'),'')) ~ '^(P[1-4]|PL|P5|SDL[1-5]|SDLL)$') AS special_dayoff_marker
      FROM raw_events a
      WHERE a.employee_id=pc.employee_id AND a.tanggal=pc.tanggal
    ) att ON TRUE
    LEFT JOIN LATERAL (
      SELECT EXISTS (
        SELECT 1 FROM public.pengajuan_cuti c
        WHERE c.employee_id=pc.employee_id AND c.kode_cuti='SDR'
          AND c.dinas_luar_sakit IS TRUE
          AND public.rh_normalize_absensi_area(c.area_sakit, NULL, NULL, TRUE) IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')
          AND c.status_atasan='DISETUJUI' AND c.status_hr='DISETUJUI'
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
  ), pm_pasuruan_daily AS (
    SELECT a.employee_id, a.tanggal
    FROM raw_events a
    JOIN employees e ON e.employee_id=a.employee_id
    WHERE UPPER(COALESCE(e.job_code,''))='PM'
      AND regexp_replace(upper(btrim(coalesce(e.branch,''))), '\s+', ' ', 'g') <> 'PASURUAN'
      AND (
        regexp_replace(upper(btrim(coalesce(a.branch_target,''))), '\s+', ' ', 'g') = 'PASURUAN'
        OR coalesce(a.catatan,'') ~* '\bpasuruan\b'
      )
      AND a.status_approval IN ('VALID','DISETUJUI')
      AND COALESCE(public.rh_normalize_absensi_area(a.area, a.catatan, NULL, a.outside_location), '') !~* '^area\s*[1-4]'
      AND a.tipe IN ('MASUK','PULANG')
    GROUP BY a.employee_id,a.tanggal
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
      AND r.period_start=p_start_date AND r.period_end=p_end_date
      AND r.status='DISETUJUI'
    GROUP BY r.employee_id
  ), underpay_by_emp AS (
    SELECT u.employee_id, u.amount
    FROM public.incentive_underpayments u
    WHERE u.period_start=p_start_date AND u.period_end=p_end_date
  ), per_employee AS (
    SELECT e.employee_id, e.nama, e.branch, e.organization, e.job_position, e.job_code, e.bank_name, e.bank_account,
      count(*) FILTER (WHERE d.attendance_eligible) AS attendance_days,
      count(*) FILTER (WHERE d.meal_eligible) AS punctual_days,
      coalesce(sum(d.meal_amount_day),0)::numeric(18,0) AS meal_amount,
      count(*) FILTER (WHERE d.transport_eligible) AS transport_days,
      CASE WHEN count(*) FILTER (WHERE d.transport_eligible) >= coalesce((v_cfg->>'transport_threshold')::integer,25)
        THEN coalesce((v_cfg->>'transport_cap')::numeric,0)
        ELSE (count(*) FILTER (WHERE d.transport_eligible) * coalesce((v_cfg->>'transport_daily')::numeric,0)) END::numeric(18,0) AS transport_amount,
      count(*) FILTER (WHERE d.phone_eligible) AS phone_days,
      CASE WHEN count(*) FILTER (WHERE d.phone_eligible) >= coalesce((v_cfg->>'phone_threshold')::integer,25)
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
      CASE WHEN v_is_period_ended
        AND v_family_trip_rate > 0
        AND COALESCE(epf.scheduled_work_days,0)>0
        AND epf.outside_work_days=epf.scheduled_work_days
        AND COALESCE(epf.schedule_unknown_days,0)=0
        AND COALESCE(epf.returned_home,FALSE)=FALSE
        THEN round(v_family_trip_rate) ELSE 0 END::numeric(18,0) AS family_trip_amount,
      CASE WHEN UPPER(COALESCE(e.job_code,''))='PM'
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
      COALESCE(pp.pasuruan_days,0) AS extra_transport_days,
      COALESCE(pp.pasuruan_dates,'[]'::jsonb) AS extra_transport_dates,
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
        'area', d.effective_area,
        'office_branch', d.branch_target,
        'pasuruan_visit', d.pasuruan_visit_flag,
        'extra_transport_eligible', d.pasuruan_visit_flag,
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
      e.bank_name, e.bank_account, epf.scheduled_work_days, epf.outside_work_days,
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

CREATE OR REPLACE FUNCTION public.hr_get_incentive_employee_recap(
  p_token text,
  p_start_date date,
  p_end_date date,
  p_employee_id text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
BEGIN
  v_emp := public.hris_assert_incentive_reader(p_token);
  IF p_employee_id IS NOT NULL AND btrim(p_employee_id) <> '' AND NOT EXISTS (
    SELECT 1 FROM public.karyawan WHERE employee_id=p_employee_id AND status_akun='AKTIF'
  ) THEN
    RAISE EXCEPTION 'Karyawan tidak aktif atau tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;
  RETURN public.hris_incentive_calculate(p_start_date, p_end_date, nullif(btrim(coalesce(p_employee_id,'')), ''));
END;
$$;

CREATE OR REPLACE FUNCTION public.hr_save_incentive_formula(
  p_token text,
  p_config jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_version integer;
  v_effective date := (timezone('Asia/Jakarta', now()))::date;
  v_pair record;
  v_flag text;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF upper(coalesce(v_emp.role,'')) <> 'SUPERADMIN' THEN
    RAISE EXCEPTION 'Hanya Superadmin yang dapat menyimpan formula.' USING ERRCODE = '42501';
  END IF;
  IF p_config IS NULL OR jsonb_typeof(p_config) <> 'object' THEN
    RAISE EXCEPTION 'Konfigurasi formula tidak valid.' USING ERRCODE = '22023';
  END IF;
  IF coalesce(jsonb_typeof(p_config->'outside_rates'),'') <> 'object' THEN
    RAISE EXCEPTION 'Tarif dinas luar wajib berbentuk object.' USING ERRCODE = '22023';
  END IF;
  IF coalesce(jsonb_typeof(p_config->'eligibility'),'') <> 'object' THEN
    RAISE EXCEPTION 'Aturan kelayakan formula wajib berbentuk object.' USING ERRCODE = '22023';
  END IF;
  FOREACH v_flag IN ARRAY ARRAY[
    'meal_requires_on_time','meal_exclude_outside','transport_exclude_outside',
    'phone_include_outside','outside_accept_either_event','outside_requires_clock_in',
    'outside_ignore_late_early','standby_as_outside','piket_paid'
  ] LOOP
    IF jsonb_typeof(p_config->'eligibility'->v_flag) IS DISTINCT FROM 'boolean' THEN
      RAISE EXCEPTION 'Flag eligibility % harus bernilai boolean.', v_flag USING ERRCODE = '22023';
    END IF;
  END LOOP;
  IF coalesce((p_config->>'meal_other')::numeric, -1) < 0
     OR coalesce((p_config->>'meal_ob')::numeric, -1) < 0
     OR coalesce((p_config->>'transport_daily')::numeric, -1) < 0
     OR coalesce((p_config->>'transport_cap')::numeric, -1) < 0
     OR coalesce((p_config->>'transport_threshold')::integer, 0) < 1
     OR coalesce((p_config->>'phone_daily')::numeric, -1) < 0
     OR coalesce((p_config->>'phone_cap')::numeric, -1) < 0
     OR coalesce((p_config->>'phone_threshold')::integer, 0) < 1
     OR coalesce((p_config->>'piket_hourly_rate')::numeric, -1) < 0
     OR coalesce((p_config->>'piket_min_hours')::integer, 0) < 1
     OR coalesce((p_config->>'piket_max_hours')::integer, 0) < coalesce((p_config->>'piket_min_hours')::integer, 1) THEN
    RAISE EXCEPTION 'Nilai formula tidak valid. Periksa nominal, ambang hari, dan aturan Piket.' USING ERRCODE = '22023';
  END IF;

  FOR v_pair IN
    SELECT kv.key AS area_key, rate.key AS job_key, rate.value AS rate_value
    FROM jsonb_each(p_config->'outside_rates') kv
    CROSS JOIN LATERAL jsonb_each(kv.value) rate
  LOOP
    IF jsonb_typeof(v_pair.rate_value) <> 'number' OR (v_pair.rate_value::text)::numeric < 0 THEN
      RAISE EXCEPTION 'Tarif dinas luar % / % tidak valid.', v_pair.area_key, v_pair.job_key USING ERRCODE = '22023';
    END IF;
  END LOOP;

  PERFORM pg_advisory_xact_lock(hashtext('public.incentive_formula_versions'));
  SELECT coalesce(max(version_no),0)+1 INTO v_version FROM public.incentive_formula_versions;
  INSERT INTO public.incentive_formula_versions
    (version_no, effective_from, config, change_note, created_by_employee_id)
  VALUES
    (v_version, v_effective, p_config, 'Disimpan melalui Formula Insentif.', v_emp.employee_id);
  RETURN jsonb_build_object('ok', true, 'version', v_version, 'effective_from', v_effective,
    'message', 'Formula berhasil disimpan sebagai versi baru.');
END;
$$;

-- 8. Kolom & RPC Karyawan Nonaktif (Tanggal Nonaktif, Alasan, Keterangan).
ALTER TABLE public.karyawan
  ADD COLUMN IF NOT EXISTS deactivated_at date,
  ADD COLUMN IF NOT EXISTS deactivation_reason text,
  ADD COLUMN IF NOT EXISTS deactivation_category text,
  ADD COLUMN IF NOT EXISTS deactivation_note text;

DROP FUNCTION IF EXISTS public.hr_deactivate_karyawan(text, text);
DROP FUNCTION IF EXISTS public.hr_deactivate_karyawan(text, text, text);
DROP FUNCTION IF EXISTS public.hr_deactivate_karyawan(text, text, text, date, text, text);

CREATE OR REPLACE FUNCTION public.hr_deactivate_karyawan(
  p_token text,
  p_nik text,
  p_reason text DEFAULT NULL,
  p_deactivated_at date DEFAULT NULL,
  p_reason_category text DEFAULT NULL,
  p_note text DEFAULT NULL
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_today date := (timezone('Asia/Jakarta', now()))::date;
  v_eff_date date := coalesce(p_deactivated_at, v_today);
  v_cat text := nullif(btrim(coalesce(p_reason_category, p_reason, '')), '');
  v_reason text := nullif(btrim(coalesce(p_reason, p_reason_category, '')), '');
  v_note text := nullif(btrim(coalesce(p_note, '')), '');
BEGIN
  v_emp := public.session_karyawan(p_token);
  PERFORM set_config('app.employee_id', COALESCE(v_emp.employee_id::text, ''), true);
  PERFORM set_config('app.hris_role', COALESCE(v_emp.role, ''), true);

  IF UPPER(COALESCE(v_emp.role,'')) <> 'SUPERADMIN' THEN
    RAISE EXCEPTION 'Only Superadmin can perform this action.' USING ERRCODE = '42501';
  END IF;
  IF v_emp.employee_id = p_nik THEN
    RAISE EXCEPTION 'Tidak dapat menonaktifkan akun sendiri.';
  END IF;

  UPDATE public.karyawan
  SET status_akun = 'NONAKTIF',
      deactivated_at = v_eff_date,
      deactivation_category = v_cat,
      deactivation_reason = v_reason,
      deactivation_note = v_note
  WHERE employee_id = p_nik;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Karyawan tidak ditemukan.';
  END IF;

  RETURN json_build_object(
    'success', true,
    'message', 'Karyawan dinonaktifkan.',
    'deactivated_at', to_char(v_eff_date, 'YYYY-MM-DD')
  );
END;
$$;

REVOKE ALL ON FUNCTION public.hr_deactivate_karyawan(text, text, text, date, text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.hr_deactivate_karyawan(text, text, text, date, text, text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.hr_reactivate_karyawan(p_token text, p_nik text)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_emp public.karyawan;
BEGIN
  v_emp := public.session_karyawan(p_token);
  PERFORM set_config('app.employee_id', COALESCE(v_emp.employee_id::text, ''), true);
  PERFORM set_config('app.hris_role', COALESCE(v_emp.role, ''), true);

  IF UPPER(COALESCE(v_emp.role,'')) <> 'SUPERADMIN' THEN
    RAISE EXCEPTION 'Only Superadmin can perform this action.' USING ERRCODE = '42501';
  END IF;

  UPDATE public.karyawan
  SET status_akun = 'AKTIF',
      deactivated_at = NULL,
      deactivation_category = NULL,
      deactivation_reason = NULL,
      deactivation_note = NULL
  WHERE employee_id = p_nik;

  RETURN json_build_object('success', true, 'message', 'Karyawan diaktifkan kembali.');
END;
$$;

CREATE OR REPLACE FUNCTION public.hr_get_employee_directory(p_token text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_is_admin boolean := false;
  v_list jsonb;
BEGIN
  IF p_token IS NULL OR BTRIM(p_token) = '' THEN
    RAISE EXCEPTION 'Unauthorized' USING ERRCODE = '42501';
  END IF;
  v_emp := public.session_karyawan(p_token);
  v_is_admin := UPPER(COALESCE(v_emp.role,'')) IN ('HR','ADMIN','SUPERADMIN');
  IF NOT v_is_admin AND NOT public.rh_is_active_approver(v_emp.employee_id) THEN
    RAISE EXCEPTION 'Unauthorized' USING ERRCODE='42501';
  END IF;

  SELECT COALESCE(jsonb_agg(
    CASE WHEN v_is_admin THEN to_jsonb(r)
      ELSE jsonb_build_object(
        'id',r.id,'employee_id',r.employee_id,'nik',r.nik,'nama',r.nama,
        'branch',r.branch,'organization',r.organization,'org',r.org,'department',r.department,
        'job_level',r.job_level,'level',r.level,'job_position',r.job_position,'posisi',r.posisi,
        'job_code',r.job_code,'grade',r.grade,'class',r.class,
        'employment_status',r.employment_status,'statusKerja',r."statusKerja",
        'approval_line_name',r.approval_line_name,'atasanNama',r."atasanNama",
        'approval_line_id',r.approval_line_id,'atasanId',r."atasanId",
        'join_date',r.join_date,'joinDate',r."joinDate",
        'working_period',r.working_period,'workingPeriod',r."workingPeriod",
        'status_akun',r.status_akun,'akun',r.akun,'role',r.role,
        'deactivated_at',r.deactivated_at,'deactivation_reason',r.deactivation_reason,
        'deactivation_category',r.deactivation_category,'deactivation_note',r.deactivation_note,
        'faceVer',r."faceVer",'facePhotoVer',r."facePhotoVer",'gender',r.gender
      ) END ORDER BY r.nama
    ),'[]'::jsonb)
  INTO v_list
  FROM (
    SELECT
      k.id, k.employee_id, k.employee_id AS nik, k.nama, k.branch,
      k.organization, k.organization AS org, k.organization AS department,
      k.job_level, k.job_level AS level, k.job_position, k.job_position AS posisi,
      k.job_code, k.grade, k.class, k.total_reprimand, k.reprimand_type, k.reprimand_status,
      k.employment_status, k.employment_status AS "statusKerja",
      k.approval_line_name, k.approval_line_name AS "atasanNama",
      k.approval_line_id, k.approval_line_id AS "atasanId",
      k.join_date, k.join_date AS "joinDate",
      public.karyawan_working_period(k.join_date, CURRENT_DATE) AS working_period,
      public.karyawan_working_period(k.join_date, CURRENT_DATE) AS "workingPeriod",
      k.contract_start_date, k.contract_start_date AS "contractStartDate",
      k.contract_end_date, k.contract_end_date AS "contractEndDate",
      k.address, k.ktp_number, k.place_of_birth, k.birth_date, k.phone, k.email,
      k.education, k.gender, k.religion, k.marital_status, k.npwp,
      k.bpjs_kesehatan, k.bpjs_ketenagakerjaan, k.bank_name, k.bank_account,
      k.status_akun, k.status_akun AS akun, k.role,
      k.deactivated_at, k.deactivation_reason, k.deactivation_category, k.deactivation_note,
      CASE WHEN k.face IS NULL THEN 'NO' ELSE 'YES' END AS face,
      k.face_version AS "faceVer", k.face_photo_ver AS "facePhotoVer"
    FROM public.karyawan AS k
    WHERE v_is_admin OR k.approval_line_id=v_emp.employee_id
  ) AS r;
  RETURN jsonb_build_object('ok', true, 'list', v_list);
END;
$$;

CREATE OR REPLACE FUNCTION public.hr_get_employee_directory_summary(p_token text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE v_emp public.karyawan; v_list jsonb; v_is_admin boolean;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_is_admin := UPPER(COALESCE(v_emp.role,'')) IN ('HR','ADMIN','SUPERADMIN');
  IF NOT v_is_admin AND NOT EXISTS (SELECT 1 FROM public.karyawan b WHERE b.approval_line_id=v_emp.employee_id AND b.status_akun='AKTIF') THEN
    RAISE EXCEPTION 'Unauthorized' USING ERRCODE='42501';
  END IF;
  SELECT COALESCE(jsonb_agg(to_jsonb(r) ORDER BY r.nama),'[]'::jsonb) INTO v_list
  FROM (
    SELECT k.employee_id AS nik,k.employee_id,k.nama,k.branch,k.organization,k.organization AS org,k.organization AS department,
      k.job_level,k.job_level AS level,k.job_position,k.job_position AS posisi,k.job_code,k.grade,k.class,
      k.employment_status,k.employment_status AS "statusKerja",k.status_akun,k.status_akun AS akun,k.role,
      k.join_date,k.contract_end_date,k.approval_line_id,k.approval_line_name,
      k.deactivated_at,k.deactivation_reason,k.deactivation_category,k.deactivation_note,
      COALESCE(k.face_photo_ver,0) AS "facePhotoVer",COALESCE(k.face_version,0) AS "faceVer",k.gender
    FROM public.karyawan k
    WHERE v_is_admin OR k.approval_line_id=v_emp.employee_id
  ) r;
  RETURN jsonb_build_object('ok',true,'list',v_list);
END;
$$;

-- 9. Manajemen Data berbasis rentang tanggal + penghapusan Checkpoint Sales.
CREATE OR REPLACE FUNCTION public.rh_admin_get_attendance_range(
  p_token text,
  p_start_date date,
  p_end_date date,
  p_employee_id text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $_$
DECLARE
  v_actor public.karyawan;
  v_emp_filter text := nullif(upper(btrim(coalesce(p_employee_id, ''))), '');
  v_from date := coalesce(p_start_date, ((now() AT TIME ZONE 'Asia/Jakarta')::date - interval '30 day')::date);
  v_to date := coalesce(p_end_date, (now() AT TIME ZONE 'Asia/Jakarta')::date);
  v_records jsonb;
BEGIN
  v_actor := public.session_karyawan(p_token);
  IF upper(btrim(coalesce(v_actor.role, ''))) NOT IN ('ADMIN', 'SUPERADMIN') THEN
    RAISE EXCEPTION 'Akses ditolak.' USING ERRCODE = '42501';
  END IF;
  IF v_to < v_from OR (v_to - v_from) > 400 THEN
    RAISE EXCEPTION 'Rentang tanggal tidak valid (maksimal 401 hari).' USING ERRCODE = '22023';
  END IF;

  SELECT coalesce(jsonb_agg(row_json ORDER BY sort_date DESC, sort_time DESC, sort_ts DESC), '[]'::jsonb)
  INTO v_records
  FROM (
    SELECT
      a.tanggal AS sort_date,
      coalesce(a.jam, (timezone('Asia/Jakarta', a.timestamp))::time) AS sort_time,
      a.timestamp AS sort_ts,
      jsonb_build_object(
        'id', a.id,
        'employee_id', a.employee_id,
        'employee_name', coalesce(nullif(btrim(k.nama), ''), a.employee_id),
        'tanggal', to_char(a.tanggal, 'YYYY-MM-DD'),
        'jam', to_char(coalesce(a.jam, (timezone('Asia/Jakarta', a.timestamp))::time), 'HH24:MI:SS'),
        'tipe', a.tipe,
        'statusApproval', a.status_approval,
        'status_approval', a.status_approval,
        'catatan', coalesce(a.catatan, ''),
        'outside_location', coalesce(a.outside_location, false),
        'branch_target', coalesce(a.branch_target, ''),
        'location_gps_name', coalesce(a.branch_target, ''),
        'distance_m', a.distance_m,
        'approval_required', coalesce(a.approval_required, false),
        'area', coalesce(
          public.rh_normalize_absensi_area(to_jsonb(a)->>'area', a.catatan, to_jsonb(a)->>'attendance_code', a.outside_location),
          ''
        ),
        'attendance_mode', coalesce(
          nullif(upper(btrim(to_jsonb(a)->>'attendance_mode')), ''),
          nullif(upper(substring(coalesce(a.catatan, '') FROM '\[\[RHMODE=([^\]]+)\]\]')), ''),
          CASE
            WHEN coalesce(a.catatan, '') ~* '\[\[RHATT=SDL' THEN 'STANDBY'
            WHEN coalesce(a.catatan, '') ~* '\[\[RHATT=P([1-5]|L)?\]\]' THEN 'PIKET'
            ELSE 'REGULER'
          END
        ),
        'attendance_code', coalesce(
          nullif(upper(btrim(to_jsonb(a)->>'attendance_code')), ''),
          upper(substring(coalesce(a.catatan, '') FROM '\[\[RHATT=([^\]]+)\]\]')),
          ''
        )
      ) AS row_json
    FROM public.absensi a
    LEFT JOIN public.karyawan k ON upper(btrim(k.employee_id)) = upper(btrim(a.employee_id))
    WHERE a.tanggal BETWEEN v_from AND v_to
      AND (v_emp_filter IS NULL OR upper(btrim(a.employee_id)) = v_emp_filter)
    ORDER BY a.tanggal DESC, a.timestamp DESC
    LIMIT 1500
  ) sub;

  RETURN jsonb_build_object('ok', true, 'from', v_from, 'to', v_to, 'records', v_records);
END;
$_$;

REVOKE ALL ON FUNCTION public.rh_admin_get_attendance_range(text, date, date, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_admin_get_attendance_range(text, date, date, text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.rh_admin_get_timeoff_range(
  p_token text,
  p_start_date date,
  p_end_date date,
  p_employee_id text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_admin public.karyawan;
  v_emp_filter text := nullif(upper(btrim(coalesce(p_employee_id, ''))), '');
  v_from date := coalesce(p_start_date, ((now() AT TIME ZONE 'Asia/Jakarta')::date - interval '30 day')::date);
  v_to date := coalesce(p_end_date, (now() AT TIME ZONE 'Asia/Jakarta')::date);
  v_records jsonb;
BEGIN
  v_admin := public.session_karyawan(p_token);
  IF UPPER(COALESCE(v_admin.role, '')) NOT IN ('ADMIN', 'SUPERADMIN') THEN
    RAISE EXCEPTION 'Only Admin and Superadmin can view Time Off records.' USING ERRCODE = '42501';
  END IF;
  IF v_to < v_from OR (v_to - v_from) > 400 THEN
    RAISE EXCEPTION 'Rentang tanggal tidak valid (maksimal 401 hari).' USING ERRCODE = '22023';
  END IF;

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
      p.status_atasan,
      p.status_hr,
      p.alasan_atasan,
      p.alasan_hr,
      p.timestamp_atasan,
      p.timestamp_hr,
      p.delegate_to,
      p.dinas_luar_sakit,
      public.rh_normalize_absensi_area(p.area_sakit, NULL, NULL, p.dinas_luar_sakit) AS area_sakit
    FROM public.pengajuan_cuti p
    LEFT JOIN public.karyawan k ON upper(btrim(k.employee_id)) = upper(btrim(p.employee_id))
    WHERE (
      (p.tanggal_mulai <= v_to AND p.tanggal_selesai >= v_from)
      OR (p."timestamp" AT TIME ZONE 'Asia/Jakarta')::date BETWEEN v_from AND v_to
    )
      AND (v_emp_filter IS NULL OR upper(btrim(p.employee_id)) = v_emp_filter)
    ORDER BY p."timestamp" DESC
    LIMIT 1000
  ) q;

  RETURN jsonb_build_object('ok', true, 'success', true, 'from', v_from, 'to', v_to, 'records', v_records);
END;
$$;

REVOKE ALL ON FUNCTION public.rh_admin_get_timeoff_range(text, date, date, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_admin_get_timeoff_range(text, date, date, text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.rh_admin_get_reimbursement_range(
  p_token text,
  p_start_date date,
  p_end_date date,
  p_employee_id text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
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
      r.note,
      r.status,
      r.manager_approval_at,
      r.manager_approval_by,
      r.manager_note,
      r.hr_approval_at,
      r.hr_approval_by,
      r.hr_note,
      r.created_at,
      r.updated_at,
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
$$;

REVOKE ALL ON FUNCTION public.rh_admin_get_reimbursement_range(text, date, date, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_admin_get_reimbursement_range(text, date, date, text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.rh_admin_delete_sales_checkpoint(
  p_token text,
  p_id text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_admin public.karyawan;
  v_target_id text := btrim(coalesce(p_id, ''));
  v_deleted integer := 0;
BEGIN
  v_admin := public.session_karyawan(p_token);
  IF UPPER(COALESCE(v_admin.role, '')) <> 'SUPERADMIN' THEN
    RAISE EXCEPTION 'Only Superadmin can delete sales checkpoints.' USING ERRCODE = '42501';
  END IF;
  IF v_target_id = '' THEN
    RAISE EXCEPTION 'ID checkpoint tidak valid.' USING ERRCODE = '22023';
  END IF;

  DELETE FROM public.sales_checkpoints
  WHERE id::text = v_target_id;
  GET DIAGNOSTICS v_deleted = ROW_COUNT;

  IF v_deleted = 0 THEN
    RAISE EXCEPTION 'Data checkpoint tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  BEGIN
    PERFORM public.log_activity(p_token, 'DELETE', 'SALES_CHECKPOINT', v_target_id, 'Superadmin menghapus checkpoint sales.', 'SUCCESS');
  EXCEPTION WHEN OTHERS THEN NULL;
  END;

  RETURN jsonb_build_object('ok', true, 'success', true, 'deletedCount', v_deleted, 'message', 'Checkpoint sales berhasil dihapus.');
END;
$$;

REVOKE ALL ON FUNCTION public.rh_admin_delete_sales_checkpoint(text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_admin_delete_sales_checkpoint(text, text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.rh_admin_delete_sales_checkpoints_range(
  p_token text,
  p_start_date date,
  p_end_date date,
  p_employee_id text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_admin public.karyawan;
  v_emp_filter text := nullif(upper(btrim(coalesce(p_employee_id, ''))), '');
  v_deleted integer := 0;
BEGIN
  v_admin := public.session_karyawan(p_token);
  IF UPPER(COALESCE(v_admin.role, '')) <> 'SUPERADMIN' THEN
    RAISE EXCEPTION 'Only Superadmin can delete sales checkpoints.' USING ERRCODE = '42501';
  END IF;
  IF p_start_date IS NULL OR p_end_date IS NULL OR p_end_date < p_start_date THEN
    RAISE EXCEPTION 'Rentang tanggal tidak valid.' USING ERRCODE = '22023';
  END IF;

  DELETE FROM public.sales_checkpoints sc
  WHERE sc.checkpoint_date BETWEEN p_start_date AND p_end_date
    AND (v_emp_filter IS NULL OR upper(btrim(sc.employee_id)) = v_emp_filter);
  GET DIAGNOSTICS v_deleted = ROW_COUNT;

  BEGIN
    PERFORM public.log_activity(
      p_token, 'DELETE', 'SALES_CHECKPOINT',
      coalesce(v_emp_filter, 'ALL'),
      format('Hapus checkpoint rentang %s..%s (%s data)', p_start_date, p_end_date, v_deleted),
      'SUCCESS'
    );
  EXCEPTION WHEN OTHERS THEN NULL;
  END;

  RETURN jsonb_build_object('ok', true, 'success', true, 'deletedCount', v_deleted, 'message', format('%s checkpoint sales dihapus.', v_deleted));
END;
$$;

REVOKE ALL ON FUNCTION public.rh_admin_delete_sales_checkpoints_range(text, date, date, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_admin_delete_sales_checkpoints_range(text, date, date, text) TO anon, authenticated, service_role;

-- 9b. Perbarui hr_get_dashboard_panels agar menyertakan ringkasan Checkpoint Sales hari ini.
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
        sc.sequence_no AS seq,
        jsonb_build_object(
          'id', sc.id,
          'nomor', lpad(sc.sequence_no::text, 4, '0'),
          'sequence_no', sc.sequence_no,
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
      FROM public.sales_checkpoints sc
      LEFT JOIN public.karyawan k ON upper(btrim(k.employee_id)) = upper(btrim(sc.employee_id))
      WHERE sc.checkpoint_date = v_today
        AND (v_admin OR upper(btrim(coalesce(k.approval_line_id,''))) = upper(btrim(v_emp.employee_id)))
      ORDER BY sc.checkpoint_at DESC, sc.sequence_no DESC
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

-- 10. Catat migrasi pada ledger hris_feature_migrations.
DO $$
BEGIN
  IF to_regclass('public.hris_feature_migrations') IS NOT NULL THEN
    INSERT INTO public.hris_feature_migrations (migration_key, applied_at, notes)
    VALUES (
      '20261205_full_sync_formulas_areas_deactivation_and_manage',
      now(),
      'Sinkronisasi penuh terminologi Area Sekitar & Area Lain, kode absensi ketat VALID/DISETUJUI, aturan HYBRID/WFA, perbaikan INSERT adjust hari ini, validasi lampiran Time Off, kolom nonaktif karyawan, serta RPC range Manajemen Data & hapus Checkpoint Sales.'
    )
    ON CONFLICT (migration_key) DO UPDATE
      SET applied_at = EXCLUDED.applied_at,
          notes = EXCLUDED.notes;
  END IF;
END
$$;

NOTIFY pgrst, 'reload schema';
