-- ============================================================================
-- ReHolz HRIS — Migrasi SQL: Aturan Pekerjaan, Home Base Kedua & Validasi Server
-- Tanggal    : 2026-11-30
-- Target DB  : Supabase PostgreSQL (qfnlnaaamgbdfpapalvc)
-- Catatan    : Disusun berdasarkan audit langsung schema & fungsi aktual pada
--              database/AI_CONTEXT_qfnlnaaamgbdfpapalvc (1).txt
--              (memakai public.session_karyawan(p_token), public.lokasi_kantor,
--               public.submit_attendance, dan public.submit_dayoff_attendance_with_photo).
-- ============================================================================

BEGIN;

-- 1. Tabel penyimpan konfigurasi global Aturan Pekerjaan, Pembatasan Area,
--    dan Home Base Kedua per karyawan. RLS aktif tanpa akses langsung anon/authenticated.
CREATE TABLE IF NOT EXISTS public.rh_app_rules (
  id text PRIMARY KEY DEFAULT 'default',
  rules jsonb NOT NULL DEFAULT '{}'::jsonb,
  updated_at timestamp with time zone NOT NULL DEFAULT now(),
  updated_by text
);

ALTER TABLE public.rh_app_rules ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.rh_app_rules FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.rh_app_rules TO service_role;

-- 2. Helper terpusat untuk menyelesaikan daftar cabang Home Base Kedua karyawan.
--    Prioritas:
--      a) Jika employeeSecondaryOffices memiliki entri eksplisit untuk NIK tsb
--         (toleran huruf besar/kecil & spasi), gunakan daftar tersebut (termasuk []).
--      b) Jika belum ada entri eksplisit dan job_code = 'PM' serta cabang utama
--         bukan Pasuruan, kembalikan ARRAY['Pasuruan'] sesuai perilaku default lama.
CREATE OR REPLACE FUNCTION public.rh_get_secondary_branches(
  p_nik text,
  p_primary_branch text DEFAULT NULL,
  p_job_code text DEFAULT NULL
)
RETURNS text[]
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_rules jsonb;
  v_sec_map jsonb;
  v_nik_trim text := upper(btrim(coalesce(p_nik, '')));
  v_nik_compact text := regexp_replace(upper(btrim(coalesce(p_nik, ''))), '\s+', '', 'g');
  v_primary_key text := regexp_replace(upper(btrim(coalesce(p_primary_branch, ''))), '\s+', ' ', 'g');
  v_val jsonb;
  v_has_explicit boolean := FALSE;
  v_out text[] := '{}'::text[];
  v_seen text[] := '{}'::text[];
  v_item text;
  v_item_key text;
BEGIN
  SELECT r.rules INTO v_rules
  FROM public.rh_app_rules r
  WHERE r.id = 'default';

  v_sec_map := coalesce(v_rules->'employeeSecondaryOffices', '{}'::jsonb);

  IF jsonb_typeof(v_sec_map) = 'object' AND v_nik_compact <> '' THEN
    SELECT kv.value INTO v_val
    FROM jsonb_each(v_sec_map) AS kv(key, value)
    WHERE upper(btrim(kv.key)) = v_nik_trim
       OR regexp_replace(upper(btrim(kv.key)), '\s+', '', 'g') = v_nik_compact
    ORDER BY (upper(btrim(kv.key)) = v_nik_trim) DESC, kv.key
    LIMIT 1;

    IF FOUND THEN
      v_has_explicit := TRUE;
      IF jsonb_typeof(v_val) = 'array' THEN
        FOR v_item IN
          SELECT NULLIF(btrim(elem), '')
          FROM jsonb_array_elements_text(v_val) AS elem
        LOOP
          CONTINUE WHEN v_item IS NULL;
          v_item_key := regexp_replace(upper(v_item), '\s+', ' ', 'g');
          CONTINUE WHEN v_item_key = '' OR (v_primary_key <> '' AND v_item_key = v_primary_key);
          IF NOT (v_item_key = ANY(v_seen)) THEN
            v_seen := array_append(v_seen, v_item_key);
            v_out := array_append(v_out, v_item);
          END IF;
        END LOOP;
      END IF;
    END IF;
  END IF;

  IF NOT v_has_explicit
     AND upper(btrim(coalesce(p_job_code, ''))) = 'PM'
     AND v_primary_key <> 'PASURUAN' THEN
    RETURN ARRAY['Pasuruan']::text[];
  END IF;

  RETURN v_out;
END;
$$;

REVOKE ALL ON FUNCTION public.rh_get_secondary_branches(text, text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_get_secondary_branches(text, text, text) TO anon, authenticated, service_role;

-- 3. RPC hr_get_app_rules(p_token, p_nik): dipanggil semua karyawan saat login /
--    membuka halaman absensi untuk memuat aturan area & daftar Home Base Kedua.
CREATE OR REPLACE FUNCTION public.hr_get_app_rules(
  p_token text,
  p_nik text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_row public.rh_app_rules%ROWTYPE;
BEGIN
  v_emp := public.session_karyawan(p_token);

  SELECT * INTO v_row
  FROM public.rh_app_rules
  WHERE id = 'default';

  IF NOT FOUND THEN
    RETURN jsonb_build_object(
      'ok', true,
      'configured', false,
      'updatedAt', null,
      'updatedBy', '',
      'rules', jsonb_build_object(
        'version', 1,
        'updatedAt', null,
        'updatedBy', '',
        'areas', '{}'::jsonb,
        'employeeAreaRules', '{}'::jsonb,
        'employeeSecondaryOffices', '{}'::jsonb,
        'attendancePolicy', '{}'::jsonb
      )
    );
  END IF;

  RETURN jsonb_build_object(
    'ok', true,
    'configured', true,
    'updatedAt', v_row.updated_at,
    'updatedBy', coalesce(v_row.updated_by, ''),
    'rules', coalesce(v_row.rules, '{}'::jsonb)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.hr_get_app_rules(text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.hr_get_app_rules(text, text) TO anon, authenticated, service_role;

-- 4. RPC hr_save_app_rules(p_token, p_rules): khusus SUPERADMIN untuk menyimpan
--    Aturan Pekerjaan, Pembatasan Area, dan Home Base Kedua ke public.rh_app_rules.
CREATE OR REPLACE FUNCTION public.hr_save_app_rules(
  p_token text,
  p_rules jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_now timestamp with time zone := now();
  v_actor text;
  v_clean_rules jsonb;
BEGIN
  v_emp := public.session_karyawan(p_token);

  IF upper(coalesce(v_emp.role, '')) <> 'SUPERADMIN' THEN
    RAISE EXCEPTION 'Hanya Superadmin yang dapat menyimpan aturan pekerjaan & lokasi.'
      USING ERRCODE = '42501';
  END IF;

  IF p_rules IS NULL OR jsonb_typeof(p_rules) <> 'object' THEN
    RAISE EXCEPTION 'Konfigurasi aturan pekerjaan tidak valid.'
      USING ERRCODE = '22023';
  END IF;

  v_actor := coalesce(nullif(btrim(v_emp.nama), ''), v_emp.employee_id, 'SUPERADMIN');
  v_clean_rules := p_rules || jsonb_build_object(
    'updatedAt', v_now,
    'updatedBy', v_actor
  );

  INSERT INTO public.rh_app_rules (id, rules, updated_at, updated_by)
  VALUES ('default', v_clean_rules, v_now, v_actor)
  ON CONFLICT (id) DO UPDATE
    SET rules = EXCLUDED.rules,
        updated_at = EXCLUDED.updated_at,
        updated_by = EXCLUDED.updated_by;

  RETURN jsonb_build_object(
    'ok', true,
    'message', 'Aturan pekerjaan & lokasi berhasil disimpan ke server.',
    'updatedAt', v_now,
    'updatedBy', v_actor,
    'rules', v_clean_rules
  );
END;
$$;

REVOKE ALL ON FUNCTION public.hr_save_app_rules(text, jsonb) FROM PUBLIC;
GRANT ALL ON FUNCTION public.hr_save_app_rules(text, jsonb) TO anon, authenticated, service_role;

-- 5. Perbarui public.submit_attendance (dipanggil oleh submit_attendance_with_photo
--    melalui submit_attendance_with_photo__v12_internal) agar membaca seluruh daftar
--    Home Base Kedua dari rh_get_secondary_branches(), bukan hardcode PM -> Pasuruan saja.
CREATE OR REPLACE FUNCTION public.submit_attendance(
  p_token text,
  p_tipe text,
  p_lat double precision,
  p_lon double precision,
  p_acc double precision,
  p_descriptor text,
  p_catatan text DEFAULT ''::text,
  p_address text DEFAULT ''::text,
  p_foto_base64 text DEFAULT NULL::text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
declare
  v_emp            karyawan;
  v_branch         text;
  v_office         lokasi_kantor;
  v_sec_branch     text;
  v_sec_office     lokasi_kantor;
  v_sec_distance   double precision;
  v_threshold      double precision;
  v_face_dist      double precision;
  v_distance       double precision;
  v_in_office      boolean;
  v_status         text;
  v_atasan         text;
  v_id             text;
  v_has_masuk      boolean;
  v_has_pulang     boolean;
  v_prior_in_status text;
  v_prior_in_manager text;
  v_prior_in_requires_approval boolean := false;
  v_approval_required boolean := false;
  v_desc_arr       double precision[];
  v_today          date := (timezone('Asia/Jakarta', now()))::date;
  v_now            time := (timezone('Asia/Jakarta', now()))::time;
begin
  -- ===== AUTH =====
  v_emp := public.session_karyawan(p_token);

  -- ===== VALIDASI DASAR =====
  p_tipe := upper(trim(coalesce(p_tipe,'')));
  if p_tipe not in ('MASUK','PULANG') then
    raise exception 'Tipe absensi tidak valid.';
  end if;
  if p_lat is null or p_lon is null then
    raise exception 'GPS belum tersedia.';
  end if;

  -- ===== PARSE FACE DESCRIPTOR DARI TEXT =====
  if p_descriptor is null or trim(p_descriptor) = '' then
    raise exception 'Face descriptor tidak valid.';
  end if;
  if left(trim(p_descriptor), 1) = '[' then
    v_desc_arr := translate(trim(p_descriptor), '[]', '{}')::double precision[];
  elsif left(trim(p_descriptor), 1) = '{' then
    v_desc_arr := p_descriptor::double precision[];
  else
    raise exception 'Format face descriptor tidak dikenali.';
  end if;
  if array_length(v_desc_arr, 1) <> 128 then
    raise exception 'Face descriptor harus 128 angka.';
  end if;
  if v_emp.face is null then
    raise exception 'Face ID belum terdaftar.';
  end if;

  -- ===== FACE MATCHING =====
  select coalesce(value::double precision, 0.55)
    into v_threshold
    from public.settings
   where key = 'FACE_MATCH_THRESHOLD';
  v_face_dist := (v_desc_arr::vector <-> v_emp.face);
  if v_face_dist > v_threshold then
    raise exception 'Wajah tidak cocok. Jarak: %.', round(v_face_dist::numeric, 3);
  end if;

  -- ===== LOKASI KANTOR BERDASARKAN MUTASI CABANG EFEKTIF =====
  SELECT h.branch INTO v_branch
  FROM public.attendance_employee_branch_history h
  WHERE h.employee_id = v_emp.employee_id
    AND h.effective_from <= v_today
    AND (h.effective_to IS NULL OR h.effective_to >= v_today)
  ORDER BY h.effective_from DESC
  LIMIT 1;
  v_branch := COALESCE(NULLIF(BTRIM(v_branch), ''), NULLIF(BTRIM(v_emp.branch), ''), 'Pusat');

  select * into v_office
    from public.lokasi_kantor
   where upper(btrim(branch)) = upper(btrim(v_branch)) and status = 'AKTIF'
   order by (branch = v_branch) desc, updated_at desc, branch
   limit 1;
  if not found then
    raise exception 'Lokasi kantor untuk branch % tidak ditemukan.', v_branch;
  end if;

  v_distance  := public.haversine_m(p_lat, p_lon, v_office.latitude, v_office.longitude);
  v_in_office := v_distance <= v_office.radius_m;

  -- Evaluasi seluruh lokasi Home Base Kedua (dari rh_app_rules atau default PM -> Pasuruan).
  -- Jika GPS berada di dalam radius cabang Home Base Kedua aktif, branch_target dan status
  -- otomatis mengikuti cabang tsb dan tersimpan sebagai VALID (tanpa pending persetujuan).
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
         AND (NOT v_in_office OR v_sec_distance < v_distance) THEN
        v_office := v_sec_office;
        v_distance := v_sec_distance;
        v_in_office := TRUE;
      END IF;
    END IF;
  END LOOP;

  IF coalesce(p_acc, 9999) > v_office.max_accuracy_m THEN
    raise exception 'Akurasi GPS terlalu rendah (% m). Maksimal % m.',
      round(p_acc), v_office.max_accuracy_m;
  end if;
  if not v_in_office and (p_catatan is null or trim(p_catatan) = '') then
    raise exception 'Absen di luar radius wajib disertai catatan.';
  end if;

  -- ===== CEK DUPLIKASI =====
  select coalesce(bool_or(tipe='MASUK'), false),
         coalesce(bool_or(tipe='PULANG'), false)
    into v_has_masuk, v_has_pulang
    from public.absensi
   where employee_id = v_emp.employee_id
     and tanggal     = v_today
     and status_approval not in ('DITOLAK_ATASAN','DITOLAK_HR');
  if p_tipe = 'MASUK'  and v_has_masuk  then raise exception 'Sudah Clock In hari ini.';  end if;
  if p_tipe = 'PULANG' and v_has_pulang then raise exception 'Sudah Clock Out hari ini.'; end if;

  -- ===== STATUS APPROVAL =====
  v_prior_in_status := NULL;
  v_prior_in_manager := NULL;
  IF p_tipe='PULANG' THEN
    SELECT a.status_approval, a.atasan_id, (COALESCE(a.approval_required,false) OR COALESCE(a.outside_location,false) OR a.approval_manager_at IS NOT NULL OR a.approval_hr_at IS NOT NULL OR a.status_approval IN ('PENDING_ATASAN','PENDING_HR'))
      INTO v_prior_in_status, v_prior_in_manager, v_prior_in_requires_approval
    FROM public.absensi a
    WHERE a.employee_id=v_emp.employee_id AND a.tanggal=v_today AND a.tipe='MASUK'
      AND a.status_approval NOT IN ('DITOLAK_ATASAN','DITOLAK_HR')
    ORDER BY a.jam DESC, a.timestamp DESC LIMIT 1;
  END IF;

  IF p_tipe='PULANG' AND v_prior_in_requires_approval THEN
    v_status := CASE WHEN v_prior_in_status IN ('PENDING_ATASAN','PENDING_HR') THEN v_prior_in_status ELSE 'PENDING_ATASAN' END;
    v_atasan := COALESCE(v_prior_in_manager, v_emp.approval_line_id);
    v_approval_required := TRUE;
  ELSIF v_in_office THEN
    v_status := 'VALID'; v_atasan := null;
  ELSE
    v_status := 'PENDING_ATASAN'; v_atasan := v_emp.approval_line_id;
    v_approval_required := TRUE;
  END IF;

  -- ===== INSERT PRESENSI =====
  v_id := 'ABS-' || to_char(timezone('Asia/Jakarta', now()), 'YYYYMMDDHH24MISS')
       || '-' || v_emp.employee_id;
  insert into public.absensi(
    id, employee_id, tanggal, jam, timestamp, tipe,
    latitude, longitude, accuracy, address, catatan,
    branch_target, distance_m, status_approval, atasan_id,
    face_match, face_distance, face_local_precheck, approval_required,
    foto_url
  ) values (
    v_id, v_emp.employee_id, v_today, v_now, now(), p_tipe,
    p_lat, p_lon, p_acc, p_address, p_catatan,
    v_office.branch, v_distance, v_status, v_atasan,
    true, v_face_dist, false, v_approval_required,
    p_foto_base64
  );

  return json_build_object(
    'success',        true,
    'id',             v_id,
    'inOffice',       v_in_office,
    'message',        case
                        when v_status = 'VALID' then
                          case when p_tipe='MASUK' then 'Clock In berhasil.'
                               else 'Clock Out berhasil.' end
                        else 'Pengajuan presensi terkirim. Menunggu persetujuan.'
                      end,
    'statusApproval', v_status,
    'tanggal',        to_char(v_today, 'YYYY-MM-DD'),
    'jam',            to_char(v_now, 'HH24:MI:SS'),
    'tipe',           p_tipe
  );
end;
$$;

GRANT ALL ON FUNCTION public.submit_attendance(text, text, double precision, double precision, double precision, text, text, text, text) TO anon, authenticated, service_role;

-- 6. Perbarui public.submit_dayoff_attendance_with_photo agar konsisten memakai
--    rh_get_secondary_branches() saat validasi Piket/Standby hari libur di Home Base Kedua.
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
    RAISE EXCEPTION 'Surabaya & Sekitarnya is not a Standby / Dinas Luar category.' USING ERRCODE = '22023';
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

  -- Home Base Kedua (dari rh_app_rules atau default PM -> Pasuruan) juga dianggap kantor pada mode hari libur.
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

  v_area_marker := substring(coalesce(p_catatan,'') FROM '\[\[RHAREA=(A1|A2|A3|A4|AX|SBY)\]\]');
  IF v_mode = 'STANDBY' AND NOT v_outside THEN
    RAISE EXCEPTION 'Standby hanya berlaku untuk karyawan yang dinas luar Area 1–5.' USING ERRCODE = '22023';
  END IF;
  IF v_mode = 'PIKET' AND v_outside AND v_area_marker IS NULL THEN
    RAISE EXCEPTION 'Piket dinas luar wajib memilih Area 1–5.' USING ERRCODE = '22023';
  END IF;
  IF v_mode = 'PIKET' AND NOT v_outside AND v_area_marker IS NOT NULL THEN
    RAISE EXCEPTION 'Piket kantor tidak boleh memilih area dinas luar.' USING ERRCODE = '22023';
  END IF;

  v_submit_note := btrim(regexp_replace(coalesce(p_catatan,''),
    '[[:space:]]*\[\[RHATT=(P[1-5]?|SDL[1-5]|SDLL|DL[1-5])\]\][[:space:]]*', ' ', 'gi'));
  v_clean_note := btrim(regexp_replace(coalesce(v_submit_note,''),
    '[[:space:]]*\[\[RHAREA=(A1|A2|A3|A4|AX|SBY)\]\][[:space:]]*', ' ', 'gi'));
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

GRANT ALL ON FUNCTION public.submit_dayoff_attendance_with_photo(text, text, double precision, double precision, double precision, text, text, text, text, text) TO anon, authenticated, service_role;

-- 7. Catat migrasi di public.hris_feature_migrations & muat ulang schema cache PostgREST.
INSERT INTO public.hris_feature_migrations (migration_key, applied_at, notes)
VALUES (
  '20261130_homebase_app_rules_v1',
  now(),
  'Tabel rh_app_rules + RPC hr_get_app_rules & hr_save_app_rules + dukungan Home Base Kedua dinamis pada submit_attendance & submit_dayoff_attendance_with_photo.'
)
ON CONFLICT (migration_key) DO UPDATE
  SET applied_at = EXCLUDED.applied_at,
      notes = EXCLUDED.notes;

COMMIT;

NOTIFY pgrst, 'reload schema';
