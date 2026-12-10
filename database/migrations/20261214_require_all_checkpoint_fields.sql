-- Enforce all Checkpoint MO and CI fields as required on backend RPC rh_submit_checkpoint
-- Segmen 22: Kewajiban seluruh field checkpoint (*)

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
    IF v_note = '' THEN
      RAISE EXCEPTION 'Kolom Note wajib diisi.' USING ERRCODE = '22023';
    END IF;
    IF v_firm = '' THEN
      RAISE EXCEPTION 'Kolom Firma wajib diisi.' USING ERRCODE = '22023';
    END IF;
    IF v_pic = '' THEN
      RAISE EXCEPTION 'Kolom PIC Client wajib diisi.' USING ERRCODE = '22023';
    END IF;
    IF v_phone = '' OR v_phone !~ '[0-9]' THEN
      RAISE EXCEPTION 'Kolom No. Telepon wajib diisi dengan angka yang valid.' USING ERRCODE = '22023';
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
    checkpoint_type, sequence_no, checkpoint_at, checkpoint_date,
    employee_id, employee_name, start_from, latitude, longitude, accuracy,
    arrived_coord, transport_mode, remarks, note, company_firm, pic_client, phone,
    status, status_atasan, status_hr, atasan_id
  )
  VALUES (
    v_type, v_next_seq, v_now, v_today,
    v_emp.employee_id, coalesce(nullif(btrim(v_emp.nama), ''), v_emp.employee_id),
    v_start, p_lat, p_lon, p_accuracy,
    v_coord, v_mode, v_remarks, v_note, v_firm, v_pic, v_phone,
    'DISETUJUI', 'DISETUJUI', 'DISETUJUI', v_mgr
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
GRANT EXECUTE ON FUNCTION public.rh_submit_checkpoint(text, text, double precision, double precision, double precision, text, text, text, text, text, text, text) TO anon, authenticated, service_role;

NOTIFY pgrst, 'reload schema';
