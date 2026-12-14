-- Segmen 30: Reimbursement Requester Identity, Approver Names, & Profile Photo Consistency
-- Ensures user history, admin profile records, approval queues, cancellations, recap, and pending tracking
-- all return complete requester identity (employee_id/nik, employee_name/nama), approval line & approver names,
-- cancellation metadata, and face_photo_ver / facePhotoVer while preserving 20261219 component eligibility rules.

BEGIN;

CREATE OR REPLACE FUNCTION public.hr_get_my_reimbursement_requests(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_app_rules jsonb := '{}'::jsonb;
  v_actor text;
  v_rows jsonb;
  v_entertain_limit numeric(14,2);
  v_transport_limit numeric(14,2);
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
  IF to_regclass('public.rh_app_rules') IS NOT NULL THEN
    SELECT COALESCE(rules, '{}'::jsonb) INTO v_app_rules FROM public.rh_app_rules WHERE id = 'default' LIMIT 1;
  END IF;
  IF NOT public.rh_inc_component_eligible(v_app_rules, 'REIMBURSEMENT', v_emp.employee_id, v_emp.job_code, v_emp.branch, v_emp.role) THEN
    RAISE EXCEPTION 'Modul reimbursement belum diaktifkan untuk akun atau jabatan Anda sesuai pengaturan.' USING ERRCODE = '42501';
  END IF;
  SELECT COALESCE(entertain_limit, 1800000), COALESCE(transport_limit, 1200000)
  INTO v_entertain_limit, v_transport_limit
  FROM public.incentive_reimbursement_limits
  WHERE id = 1;
  v_entertain_limit := COALESCE(v_entertain_limit, 1800000);
  v_transport_limit := COALESCE(v_transport_limit, 1200000);

  WITH active_rows AS (
    SELECT
      r.*,
      COALESCE(k.employee_id, r.employee_id, v_emp.employee_id) AS resolved_nik,
      COALESCE(NULLIF(btrim(k.nama), ''), NULLIF(btrim(v_emp.nama), ''), r.employee_id) AS resolved_nama,
      COALESCE(k.job_code, v_emp.job_code) AS resolved_job_code,
      COALESCE(k.branch, v_emp.branch) AS resolved_branch,
      COALESCE(k.approval_line_id, v_emp.approval_line_id) AS resolved_approval_line_id,
      al.nama AS approval_line_name,
      ma.nama AS manager_approver_name,
      ha.nama AS hr_approver_name,
      COALESCE(k.face_photo_ver, v_emp.face_photo_ver, 0) AS resolved_face_ver,
      sum(
        CASE
          WHEN r.status IN ('PENDING_ATASAN', 'PENDING_HR', 'DISETUJUI')
            AND upper(coalesce(r.cancel_status, '')) <> 'DISETUJUI'
          THEN r.amount ELSE 0
        END
      ) OVER (
        PARTITION BY r.employee_id, r.category, r.period_start
        ORDER BY r.created_at, r.id
        ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
      ) AS running_total
    FROM public.hr_reimbursement_requests r
    LEFT JOIN public.karyawan k ON upper(btrim(coalesce(k.employee_id, ''))) = upper(btrim(coalesce(r.employee_id, '')))
    LEFT JOIN public.karyawan al ON upper(btrim(coalesce(al.employee_id, ''))) = upper(btrim(coalesce(k.approval_line_id, v_emp.approval_line_id, '')))
    LEFT JOIN public.karyawan ma ON upper(btrim(coalesce(ma.employee_id, ''))) = upper(btrim(coalesce(r.manager_approval_by, '')))
    LEFT JOIN public.karyawan ha ON upper(btrim(coalesce(ha.employee_id, ''))) = upper(btrim(coalesce(r.hr_approval_by, '')))
    WHERE upper(btrim(coalesce(r.employee_id, ''))) = v_actor
      AND r.status IN ('PENDING_ATASAN', 'PENDING_HR', 'DISETUJUI', 'DITOLAK_ATASAN', 'DITOLAK_HR', 'DIBATALKAN')
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'id', a.id,
    'request_id', a.id,
    'employee_id', a.resolved_nik,
    'nik', a.resolved_nik,
    'employee_name', a.resolved_nama,
    'nama', a.resolved_nama,
    'job_code', a.resolved_job_code,
    'branch', a.resolved_branch,
    'approval_line_id', a.resolved_approval_line_id,
    'approval_line_name', a.approval_line_name,
    'category', a.category,
    'request_date', a.request_date,
    'amount', a.amount,
    'note', a.note,
    'attachment_path', a.attachment_path,
    'status', a.status,
    'pending_stage', CASE
      WHEN a.status = 'PENDING_ATASAN' THEN 'ATASAN'
      WHEN a.status = 'PENDING_HR' THEN 'HR'
      ELSE NULL
    END,
    'period_start', a.period_start,
    'period_end', a.period_end,
    'over_budget_at_submission', COALESCE(a.over_budget_at_submission, 0),
    'over_budget_amount', CASE
      WHEN a.status IN ('DITOLAK_ATASAN', 'DITOLAK_HR', 'DIBATALKAN')
        OR upper(coalesce(a.cancel_status, '')) = 'DISETUJUI'
      THEN 0
      ELSE GREATEST(0, a.running_total - CASE WHEN a.category = 'ENTERTAIN' THEN v_entertain_limit ELSE v_transport_limit END)
        - GREATEST(0, a.running_total - a.amount - CASE WHEN a.category = 'ENTERTAIN' THEN v_entertain_limit ELSE v_transport_limit END)
    END,
    'manager_approval_at', a.manager_approval_at,
    'manager_approval_by', a.manager_approval_by,
    'manager_approver_name', a.manager_approver_name,
    'manager_note', a.manager_note,
    'hr_approval_at', a.hr_approval_at,
    'hr_approval_by', a.hr_approval_by,
    'hr_approver_name', a.hr_approver_name,
    'hr_note', a.hr_note,
    'cancel_status', a.cancel_status,
    'cancel_reason', a.cancel_reason,
    'cancel_requested_at', a.cancel_requested_at,
    'cancelled_at', a.cancelled_at,
    'cancel_atasan_by', a.cancel_atasan_by,
    'cancel_atasan_note', a.cancel_atasan_note,
    'cancel_hr_by', a.cancel_hr_by,
    'cancel_hr_note', a.cancel_hr_note,
    'face_photo_ver', a.resolved_face_ver,
    'facePhotoVer', a.resolved_face_ver,
    'created_at', a.created_at
  ) ORDER BY a.created_at DESC), '[]'::jsonb)
  INTO v_rows
  FROM active_rows a;

  RETURN jsonb_build_object('ok', true, 'requests', v_rows);
END;
$function$;


CREATE OR REPLACE FUNCTION public.admin_get_reimbursement_records(p_token text, p_employee_id text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_admin public.karyawan;
  v_records json;
  v_target text;
BEGIN
  v_admin := public.session_karyawan(p_token);
  IF UPPER(COALESCE(v_admin.role, '')) NOT IN ('ADMIN', 'SUPERADMIN') THEN
    RAISE EXCEPTION 'Only Admin and Superadmin can view Reimbursement records.' USING ERRCODE = '42501';
  END IF;
  v_target := upper(btrim(coalesce(p_employee_id, '')));
  IF v_target = '' THEN
    RAISE EXCEPTION 'Pilih karyawan terlebih dahulu.';
  END IF;

  SELECT COALESCE(json_agg(to_jsonb(q) ORDER BY q.request_date DESC, q.created_at DESC), '[]'::json)
    INTO v_records
  FROM (
    SELECT
      r.id,
      r.id AS request_id,
      COALESCE(k.employee_id, r.employee_id) AS employee_id,
      COALESCE(k.employee_id, r.employee_id) AS nik,
      COALESCE(NULLIF(btrim(k.nama), ''), r.employee_id) AS employee_name,
      COALESCE(NULLIF(btrim(k.nama), ''), r.employee_id) AS nama,
      k.job_code,
      k.branch,
      k.approval_line_id,
      al.nama AS approval_line_name,
      r.category,
      r.request_date,
      r.period_start,
      r.period_end,
      r.amount,
      COALESCE(r.over_budget_at_submission, 0) AS over_budget_at_submission,
      COALESCE(r.over_budget_at_submission, 0) AS over_budget_amount,
      r.note,
      r.attachment_path,
      r.status,
      CASE
        WHEN r.status = 'PENDING_ATASAN' THEN 'ATASAN'
        WHEN r.status = 'PENDING_HR' THEN 'HR'
        ELSE NULL
      END AS pending_stage,
      r.manager_approval_at,
      r.manager_approval_by,
      ma.nama AS manager_approver_name,
      r.manager_note,
      r.hr_approval_at,
      r.hr_approval_by,
      ha.nama AS hr_approver_name,
      r.hr_note,
      r.cancel_status,
      r.cancel_reason,
      r.cancel_requested_at,
      r.cancelled_at,
      r.cancel_atasan_by,
      r.cancel_atasan_note,
      r.cancel_hr_by,
      r.cancel_hr_note,
      COALESCE(k.face_photo_ver, 0) AS face_photo_ver,
      COALESCE(k.face_photo_ver, 0) AS "facePhotoVer",
      r.created_at,
      r.updated_at,
      (NULLIF(TRIM(COALESCE(r.attachment_path, '')), '') IS NOT NULL) AS has_attachment
    FROM public.hr_reimbursement_requests r
    LEFT JOIN public.karyawan k ON upper(btrim(coalesce(k.employee_id, ''))) = upper(btrim(coalesce(r.employee_id, '')))
    LEFT JOIN public.karyawan al ON upper(btrim(coalesce(al.employee_id, ''))) = upper(btrim(coalesce(k.approval_line_id, '')))
    LEFT JOIN public.karyawan ma ON upper(btrim(coalesce(ma.employee_id, ''))) = upper(btrim(coalesce(r.manager_approval_by, '')))
    LEFT JOIN public.karyawan ha ON upper(btrim(coalesce(ha.employee_id, ''))) = upper(btrim(coalesce(r.hr_approval_by, '')))
    WHERE upper(btrim(coalesce(r.employee_id, ''))) = v_target
    ORDER BY r.request_date DESC, r.created_at DESC
    LIMIT 250
  ) q;

  RETURN json_build_object('success', TRUE, 'ok', TRUE, 'records', COALESCE(v_records, '[]'::json));
END;
$function$;


CREATE OR REPLACE FUNCTION public.hr_get_pending_reimbursement_approvals(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_app_rules jsonb := '{}'::jsonb;
  v_actor text;
  v_role text;
  v_today date := (timezone('Asia/Jakarta', now()))::date;
  v_delegators text[] := '{}'::text[];
  v_is_super_eff boolean := false;
  v_rows jsonb;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
  v_role := upper(btrim(coalesce(v_emp.role, '')));
  v_delegators := public.rh_delegators_for_actor(v_actor, v_today);
  v_is_super_eff := (v_role = 'SUPERADMIN') OR public.rh_actor_has_superadmin_delegation(v_actor, v_today);

  IF v_role NOT IN ('KARYAWAN', 'SUPERADMIN') AND NOT v_is_super_eff AND NOT public.rh_is_active_approver(v_emp.employee_id) THEN
    RAISE EXCEPTION 'Akun ini tidak memiliki tugas persetujuan reimbursement.' USING ERRCODE = '42501';
  END IF;

  IF to_regclass('public.rh_app_rules') IS NOT NULL THEN
    SELECT COALESCE(rules, '{}'::jsonb) INTO v_app_rules FROM public.rh_app_rules WHERE id = 'default' LIMIT 1;
  END IF;

  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'id', r.id,
    'request_id', r.id,
    'employee_id', coalesce(k.employee_id, r.employee_id),
    'nik', coalesce(k.employee_id, r.employee_id),
    'employee_name', coalesce(nullif(btrim(k.nama), ''), r.employee_id),
    'nama', coalesce(nullif(btrim(k.nama), ''), r.employee_id),
    'job_code', k.job_code,
    'branch', k.branch,
    'approval_line_id', k.approval_line_id,
    'approval_line_name', al.nama,
    'category', r.category,
    'request_date', r.request_date,
    'amount', r.amount,
    'note', r.note,
    'period_start', r.period_start,
    'period_end', r.period_end,
    'status', r.status,
    'pending_stage', CASE WHEN r.status = 'PENDING_ATASAN' THEN 'ATASAN' ELSE 'HR' END,
    'over_budget_at_submission', COALESCE(r.over_budget_at_submission, 0),
    'over_budget_amount', COALESCE(r.over_budget_at_submission, 0),
    'attachment_path', r.attachment_path,
    'created_at', r.created_at,
    'manager_approval_at', r.manager_approval_at,
    'manager_approval_by', r.manager_approval_by,
    'manager_approver_name', ma.nama,
    'manager_note', r.manager_note,
    'hr_approval_at', r.hr_approval_at,
    'hr_approval_by', r.hr_approval_by,
    'hr_approver_name', ha.nama,
    'hr_note', r.hr_note,
    'cancel_status', r.cancel_status,
    'cancel_reason', r.cancel_reason,
    'cancel_requested_at', r.cancel_requested_at,
    'cancelled_at', r.cancelled_at,
    'cancel_atasan_by', r.cancel_atasan_by,
    'cancel_atasan_note', r.cancel_atasan_note,
    'cancel_hr_by', r.cancel_hr_by,
    'cancel_hr_note', r.cancel_hr_note,
    'face_photo_ver', COALESCE(k.face_photo_ver, 0),
    'facePhotoVer', COALESCE(k.face_photo_ver, 0)
  ) ORDER BY r.created_at), '[]'::jsonb)
  INTO v_rows
  FROM public.hr_reimbursement_requests r
  JOIN public.karyawan k ON upper(btrim(coalesce(k.employee_id, ''))) = upper(btrim(coalesce(r.employee_id, '')))
  LEFT JOIN public.karyawan al ON upper(btrim(coalesce(al.employee_id, ''))) = upper(btrim(coalesce(k.approval_line_id, '')))
  LEFT JOIN public.karyawan ma ON upper(btrim(coalesce(ma.employee_id, ''))) = upper(btrim(coalesce(r.manager_approval_by, '')))
  LEFT JOIN public.karyawan ha ON upper(btrim(coalesce(ha.employee_id, ''))) = upper(btrim(coalesce(r.hr_approval_by, '')))
  WHERE upper(btrim(coalesce(r.employee_id, ''))) <> v_actor
    AND (
      (r.status = 'PENDING_ATASAN'
        AND v_role IN ('KARYAWAN', 'SUPERADMIN')
        AND (
          upper(btrim(coalesce(k.approval_line_id, ''))) = v_actor
          OR upper(btrim(coalesce(k.approval_line_id, ''))) = ANY(v_delegators)
        ))
      OR (r.status = 'PENDING_HR' AND v_is_super_eff)
    )
    AND public.rh_inc_component_eligible(v_app_rules, 'REIMBURSEMENT', k.employee_id, k.job_code, k.branch, k.role);

  RETURN jsonb_build_object('ok', true, 'requests', v_rows);
END;
$function$;


CREATE OR REPLACE FUNCTION public.rh_get_pending_cancellation_approvals(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_actor text;
  v_role text;
  v_today date := (timezone('Asia/Jakarta', now()))::date;
  v_delegators text[] := '{}'::text[];
  v_is_super boolean := false;
  v_cuti jsonb := '[]'::jsonb;
  v_reim jsonb := '[]'::jsonb;
  v_cuti_info jsonb := public.rh_cuti_schema_info();
  v_cuti_tbl text := coalesce(v_cuti_info->>'table', '');
  v_cuti_emp_col text := coalesce(nullif(v_cuti_info->>'emp_col', ''), 'employee_id');
  v_tbl text := public.rh_reimbursement_table_name();
  v_reim_relid oid;
  v_reim_emp_col text := 'employee_id';
  v_reim_has_mgr boolean := false;
  v_reim_has_hr boolean := false;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
  v_role := upper(btrim(coalesce(v_emp.role, '')));
  IF to_regprocedure('public.rh_delegators_for_actor(text, date)') IS NOT NULL THEN
    v_delegators := public.rh_delegators_for_actor(v_actor, v_today);
  END IF;
  v_is_super := (v_role IN ('SUPERADMIN', 'ADMIN'))
    OR (to_regprocedure('public.rh_actor_has_superadmin_delegation(text, date)') IS NOT NULL
        AND public.rh_actor_has_superadmin_delegation(v_actor, v_today));

  IF v_cuti_tbl <> '' THEN
    EXECUTE format($fmt$
      SELECT coalesce(jsonb_agg(to_jsonb(c) || jsonb_build_object(
        'employee_id', coalesce(k.employee_id, c.%I::text, ''),
        'nik', coalesce(k.employee_id, c.%I::text, ''),
        'employee_name', coalesce(nullif(btrim(k.nama), ''), c.%I::text),
        'nama', coalesce(nullif(btrim(k.nama), ''), c.%I::text),
        'approval_line_id', k.approval_line_id,
        'approval_line_name', coalesce(m.nama, ''),
        'face_photo_ver', coalesce(k.face_photo_ver, 0),
        'facePhotoVer', coalesce(k.face_photo_ver, 0)
      ) ORDER BY c.cancel_requested_at DESC NULLS LAST), '[]'::jsonb)
      FROM public.%I c
      LEFT JOIN public.karyawan k ON upper(btrim(coalesce(k.employee_id, ''))) = upper(btrim(coalesce(c.%I::text, '')))
      LEFT JOIN public.karyawan m ON upper(btrim(coalesce(m.employee_id, ''))) = upper(btrim(coalesce(k.approval_line_id, '')))
      WHERE upper(coalesce(c.cancel_status, '')) IN ('PENDING_ATASAN', 'PENDING_HR')
        AND (
          $1
          OR (
            upper(coalesce(c.cancel_status, '')) = 'PENDING_ATASAN'
            AND upper(btrim(coalesce(k.approval_line_id, ''))) <> ''
            AND (
              upper(btrim(coalesce(k.approval_line_id, ''))) = $2
              OR upper(btrim(coalesce(k.approval_line_id, ''))) = ANY($3)
            )
          )
        )
    $fmt$, v_cuti_emp_col, v_cuti_emp_col, v_cuti_emp_col, v_cuti_emp_col, v_cuti_tbl, v_cuti_emp_col)
    INTO v_cuti USING v_is_super, v_actor, v_delegators;
  END IF;

  IF v_tbl <> '' THEN
    SELECT c.oid INTO v_reim_relid
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = v_tbl AND c.relkind IN ('r', 'p')
    LIMIT 1;
    IF v_reim_relid IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM pg_catalog.pg_attribute a
      WHERE a.attrelid = v_reim_relid AND a.attnum > 0 AND NOT a.attisdropped AND a.attname = 'employee_id'
    ) AND EXISTS (
      SELECT 1 FROM pg_catalog.pg_attribute a
      WHERE a.attrelid = v_reim_relid AND a.attnum > 0 AND NOT a.attisdropped AND a.attname = 'nik'
    ) THEN
      v_reim_emp_col := 'nik';
    END IF;
    v_reim_has_mgr := (v_reim_relid IS NOT NULL AND EXISTS (
      SELECT 1 FROM pg_catalog.pg_attribute a
      WHERE a.attrelid = v_reim_relid AND a.attnum > 0 AND NOT a.attisdropped AND a.attname = 'manager_approval_by'
    ));
    v_reim_has_hr := (v_reim_relid IS NOT NULL AND EXISTS (
      SELECT 1 FROM pg_catalog.pg_attribute a
      WHERE a.attrelid = v_reim_relid AND a.attnum > 0 AND NOT a.attisdropped AND a.attname = 'hr_approval_by'
    ));

    EXECUTE format($fmt$
      SELECT coalesce(jsonb_agg(to_jsonb(r) || jsonb_build_object(
        'employee_id', coalesce(k.employee_id, r.%I::text, ''),
        'nik', coalesce(k.employee_id, r.%I::text, ''),
        'employee_name', coalesce(nullif(btrim(k.nama), ''), r.%I::text),
        'nama', coalesce(nullif(btrim(k.nama), ''), r.%I::text),
        'job_code', k.job_code,
        'branch', k.branch,
        'approval_line_id', k.approval_line_id,
        'approval_line_name', coalesce(m.nama, ''),
        'manager_approver_name', %s,
        'hr_approver_name', %s,
        'pending_stage', CASE WHEN upper(coalesce(r.cancel_status, '')) = 'PENDING_HR' THEN 'HR' ELSE 'ATASAN' END,
        'face_photo_ver', coalesce(k.face_photo_ver, 0),
        'facePhotoVer', coalesce(k.face_photo_ver, 0)
      ) ORDER BY r.cancel_requested_at DESC NULLS LAST), '[]'::jsonb)
      FROM public.%I r
      LEFT JOIN public.karyawan k ON upper(btrim(coalesce(k.employee_id, ''))) = upper(btrim(coalesce(r.%I::text, '')))
      LEFT JOIN public.karyawan m ON upper(btrim(coalesce(m.employee_id, ''))) = upper(btrim(coalesce(k.approval_line_id, '')))
      %s
      %s
      WHERE upper(coalesce(r.cancel_status, '')) IN ('PENDING_ATASAN', 'PENDING_HR')
        AND (
          $1
          OR (
            upper(coalesce(r.cancel_status, '')) = 'PENDING_ATASAN'
            AND upper(btrim(coalesce(k.approval_line_id, ''))) <> ''
            AND (
              upper(btrim(coalesce(k.approval_line_id, ''))) = $2
              OR upper(btrim(coalesce(k.approval_line_id, ''))) = ANY($3)
            )
          )
        )
    $fmt$,
      v_reim_emp_col,
      v_reim_emp_col,
      v_reim_emp_col,
      v_reim_emp_col,
      CASE WHEN v_reim_has_mgr THEN 'ma.nama' ELSE 'NULL::text' END,
      CASE WHEN v_reim_has_hr THEN 'ha.nama' ELSE 'NULL::text' END,
      v_tbl,
      v_reim_emp_col,
      CASE WHEN v_reim_has_mgr THEN 'LEFT JOIN public.karyawan ma ON upper(btrim(coalesce(ma.employee_id, ''''))) = upper(btrim(coalesce(r.manager_approval_by, '''')))' ELSE '' END,
      CASE WHEN v_reim_has_hr THEN 'LEFT JOIN public.karyawan ha ON upper(btrim(coalesce(ha.employee_id, ''''))) = upper(btrim(coalesce(r.hr_approval_by, '''')))' ELSE '' END
    )
    INTO v_reim USING v_is_super, v_actor, v_delegators;
  END IF;

  RETURN jsonb_build_object(
    'ok', true,
    'cuti', coalesce(v_cuti, '[]'::jsonb),
    'reimbursement', coalesce(v_reim, '[]'::jsonb)
  );
END;
$function$;


CREATE OR REPLACE FUNCTION public.hr_get_reimbursement_recap(p_token text, p_start_date date, p_end_date date, p_employee_id text DEFAULT NULL::text, p_status text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_app_rules jsonb := '{}'::jsonb;
  v_actor text;
  v_role text;
  v_today date := (timezone('Asia/Jakarta', now()))::date;
  v_delegators text[] := '{}'::text[];
  v_is_full boolean := false;
  v_is_approver boolean := false;
  v_status_filter text := upper(btrim(coalesce(p_status, '')));
  v_emp_filter text := upper(btrim(coalesce(p_employee_id, '')));
  v_rows jsonb;
  v_entertain_limit numeric(14,2);
  v_transport_limit numeric(14,2);
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
  v_role := upper(btrim(coalesce(v_emp.role, '')));
  v_delegators := public.rh_delegators_for_actor(v_actor, v_today);
  v_is_full := v_role IN ('HR', 'ADMIN', 'SUPERADMIN')
    OR public.rh_actor_has_superadmin_delegation(v_actor, v_today);
  v_is_approver := public.rh_is_active_approver(v_emp.employee_id);

  IF NOT v_is_full AND NOT v_is_approver THEN
    RAISE EXCEPTION 'Akses rekap reimbursement tidak diizinkan.' USING ERRCODE = '42501';
  END IF;

  IF p_start_date IS NULL OR p_end_date IS NULL OR p_start_date > p_end_date OR (p_end_date - p_start_date) > 400 THEN
    RAISE EXCEPTION 'Rentang reimbursement tidak valid.' USING ERRCODE = '22023';
  END IF;

  IF to_regclass('public.rh_app_rules') IS NOT NULL THEN
    SELECT COALESCE(rules, '{}'::jsonb) INTO v_app_rules FROM public.rh_app_rules WHERE id = 'default' LIMIT 1;
  END IF;

  SELECT COALESCE(entertain_limit, 1800000), COALESCE(transport_limit, 1200000)
  INTO v_entertain_limit, v_transport_limit
  FROM public.incentive_reimbursement_limits
  WHERE id = 1;

  WITH base_rows AS (
    SELECT
      r.*,
      COALESCE(k.employee_id, r.employee_id) AS resolved_nik,
      COALESCE(NULLIF(btrim(k.nama), ''), r.employee_id) AS nama,
      k.job_code,
      k.branch,
      k.approval_line_id,
      COALESCE(k.face_photo_ver, 0) AS face_photo_ver,
      al.nama AS approval_line_name,
      ma.nama AS manager_approver_name,
      ha.nama AS hr_approver_name,
      CASE
        WHEN r.status IN ('DITOLAK_ATASAN', 'DITOLAK_HR', 'DIBATALKAN')
          OR upper(coalesce(r.cancel_status, '')) = 'DISETUJUI'
        THEN 0
        ELSE sum(
          CASE
            WHEN r.status IN ('DITOLAK_ATASAN', 'DITOLAK_HR', 'DIBATALKAN')
              OR upper(coalesce(r.cancel_status, '')) = 'DISETUJUI'
            THEN 0 ELSE r.amount
          END
        ) OVER (
          PARTITION BY r.employee_id, r.category, r.period_start
          ORDER BY r.created_at, r.id
          ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        )
      END AS running_active_total,
      CASE
        WHEN r.status = 'DISETUJUI'
        THEN sum(CASE WHEN r.status = 'DISETUJUI' THEN r.amount ELSE 0 END) OVER (
          PARTITION BY r.employee_id, r.category, r.period_start
          ORDER BY r.created_at, r.id
          ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        )
        ELSE 0
      END AS running_approved_total
    FROM public.hr_reimbursement_requests r
    JOIN public.karyawan k ON upper(btrim(coalesce(k.employee_id, ''))) = upper(btrim(coalesce(r.employee_id, '')))
    LEFT JOIN public.karyawan al ON upper(btrim(coalesce(al.employee_id, ''))) = upper(btrim(coalesce(k.approval_line_id, '')))
    LEFT JOIN public.karyawan ma ON upper(btrim(coalesce(ma.employee_id, ''))) = upper(btrim(coalesce(r.manager_approval_by, '')))
    LEFT JOIN public.karyawan ha ON upper(btrim(coalesce(ha.employee_id, ''))) = upper(btrim(coalesce(r.hr_approval_by, '')))
    WHERE r.request_date BETWEEN p_start_date AND p_end_date
      AND (v_emp_filter = '' OR upper(btrim(coalesce(r.employee_id, ''))) = v_emp_filter)
      AND (
        v_is_full
        OR upper(btrim(coalesce(k.approval_line_id, ''))) = v_actor
        OR upper(btrim(coalesce(k.approval_line_id, ''))) = ANY(v_delegators)
        OR upper(btrim(coalesce(r.employee_id, ''))) = v_actor
      )
      AND (
        (v_status_filter = '' AND r.status = 'DISETUJUI' AND public.rh_inc_component_eligible(v_app_rules, 'REIMBURSEMENT', k.employee_id, k.job_code, k.branch, k.role))
        OR (v_status_filter = 'ALL')
        OR (v_status_filter = 'PENDING' AND r.status IN ('PENDING_ATASAN', 'PENDING_HR'))
        OR (v_status_filter = 'DISETUJUI' AND r.status = 'DISETUJUI')
        OR (v_status_filter = 'DITOLAK' AND r.status IN ('DITOLAK_ATASAN', 'DITOLAK_HR'))
        OR (v_status_filter = 'DIBATALKAN' AND (r.status = 'DIBATALKAN' OR upper(coalesce(r.cancel_status, '')) = 'DISETUJUI'))
        OR (v_status_filter NOT IN ('', 'ALL', 'PENDING', 'DISETUJUI', 'DITOLAK', 'DIBATALKAN') AND upper(coalesce(r.status, '')) = v_status_filter)
      )
  ), rows_calc AS (
    SELECT
      b.*,
      CASE
        WHEN b.category = 'ENTERTAIN' THEN coalesce(v_entertain_limit, 1800000)
        ELSE coalesce(v_transport_limit, 1200000)
      END AS category_limit
    FROM base_rows b
  ), rows_json AS (
    SELECT
      jsonb_build_object(
        'id', c.id,
        'request_id', c.id,
        'employee_id', c.resolved_nik,
        'nik', c.resolved_nik,
        'employee_name', c.nama,
        'nama', c.nama,
        'job_code', c.job_code,
        'branch', c.branch,
        'approval_line_id', c.approval_line_id,
        'approval_line_name', c.approval_line_name,
        'category', c.category,
        'request_date', c.request_date,
        'amount', c.amount,
        'note', c.note,
        'attachment_path', c.attachment_path,
        'period_start', c.period_start,
        'period_end', c.period_end,
        'within_budget_amount', CASE
          WHEN c.status = 'DISETUJUI' THEN
            GREATEST(0, c.amount - (GREATEST(0, c.running_approved_total - c.category_limit) - GREATEST(0, c.running_approved_total - c.amount - c.category_limit)))
          ELSE
            GREATEST(0, c.amount - COALESCE(c.over_budget_at_submission, 0))
        END,
        'over_budget_amount', CASE
          WHEN c.status = 'DISETUJUI' THEN
            GREATEST(0, c.running_approved_total - c.category_limit) - GREATEST(0, c.running_approved_total - c.amount - c.category_limit)
          ELSE
            LEAST(c.amount, GREATEST(0, COALESCE(c.over_budget_at_submission,
              CASE WHEN c.running_active_total > c.category_limit
                THEN GREATEST(0, c.running_active_total - c.category_limit) - GREATEST(0, c.running_active_total - c.amount - c.category_limit)
                ELSE 0 END
            )))
        END,
        'over_budget_at_submission', COALESCE(c.over_budget_at_submission, 0),
        'status', c.status,
        'pending_stage', CASE
          WHEN c.status = 'PENDING_ATASAN' THEN 'ATASAN'
          WHEN c.status = 'PENDING_HR' THEN 'HR'
          ELSE NULL
        END,
        'cancel_status', c.cancel_status,
        'cancel_reason', c.cancel_reason,
        'cancel_requested_at', c.cancel_requested_at,
        'cancelled_at', c.cancelled_at,
        'cancel_atasan_by', c.cancel_atasan_by,
        'cancel_atasan_note', c.cancel_atasan_note,
        'cancel_hr_by', c.cancel_hr_by,
        'cancel_hr_note', c.cancel_hr_note,
        'manager_approval_at', c.manager_approval_at,
        'manager_approval_by', c.manager_approval_by,
        'manager_approver_name', c.manager_approver_name,
        'manager_note', c.manager_note,
        'hr_approval_at', c.hr_approval_at,
        'hr_approval_by', c.hr_approval_by,
        'hr_approver_name', c.hr_approver_name,
        'hr_note', c.hr_note,
        'face_photo_ver', c.face_photo_ver,
        'facePhotoVer', c.face_photo_ver,
        'created_at', c.created_at
      ) AS item,
      c.request_date,
      c.created_at
    FROM rows_calc c
  )
  SELECT coalesce(jsonb_agg(item ORDER BY request_date DESC, created_at DESC), '[]'::jsonb)
  INTO v_rows
  FROM rows_json;

  RETURN jsonb_build_object(
    'ok', true,
    'requests', v_rows,
    'limits', jsonb_build_object('entertain_limit', coalesce(v_entertain_limit, 1800000), 'transport_limit', coalesce(v_transport_limit, 1200000)),
    'period', jsonb_build_object('start_date', p_start_date, 'end_date', p_end_date)
  );
END;
$function$;


CREATE OR REPLACE FUNCTION public.hr_get_pending_reimbursement_tracking(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_app_rules jsonb := '{}'::jsonb;
  v_rows jsonb;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF upper(coalesce(v_emp.role, '')) NOT IN ('HR', 'ADMIN', 'SUPERADMIN') THEN
    RAISE EXCEPTION 'Akses monitoring pending reimbursement hanya untuk HR, ADMIN, dan SUPERADMIN.' USING ERRCODE = '42501';
  END IF;
  IF to_regclass('public.rh_app_rules') IS NOT NULL THEN
    SELECT COALESCE(rules, '{}'::jsonb) INTO v_app_rules FROM public.rh_app_rules WHERE id = 'default' LIMIT 1;
  END IF;

  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'id', r.id,
    'request_id', r.id,
    'employee_id', coalesce(k.employee_id, r.employee_id),
    'nik', coalesce(k.employee_id, r.employee_id),
    'employee_name', coalesce(nullif(btrim(k.nama), ''), r.employee_id),
    'nama', coalesce(nullif(btrim(k.nama), ''), r.employee_id),
    'job_code', k.job_code,
    'branch', k.branch,
    'approval_line_id', k.approval_line_id,
    'approval_line_name', m.nama,
    'category', r.category,
    'request_date', r.request_date,
    'amount', r.amount,
    'note', r.note,
    'attachment_path', r.attachment_path,
    'period_start', r.period_start,
    'period_end', r.period_end,
    'over_budget_at_submission', COALESCE(r.over_budget_at_submission, 0),
    'over_budget_amount', COALESCE(r.over_budget_at_submission, 0),
    'status', r.status,
    'pending_stage', CASE WHEN r.status = 'PENDING_ATASAN' THEN 'ATASAN' ELSE 'HR' END,
    'pending_with', CASE WHEN r.status = 'PENDING_ATASAN' THEN coalesce(m.nama, k.approval_line_id, 'Atasan belum dipetakan') ELSE 'Superadmin' END,
    'manager_approval_at', r.manager_approval_at,
    'manager_approval_by', r.manager_approval_by,
    'manager_approver_name', ma.nama,
    'manager_note', r.manager_note,
    'hr_approval_at', r.hr_approval_at,
    'hr_approval_by', r.hr_approval_by,
    'hr_approver_name', ha.nama,
    'hr_note', r.hr_note,
    'cancel_status', r.cancel_status,
    'cancel_reason', r.cancel_reason,
    'face_photo_ver', COALESCE(k.face_photo_ver, 0),
    'facePhotoVer', COALESCE(k.face_photo_ver, 0),
    'created_at', r.created_at,
    'submitted_at', to_char(r.created_at AT TIME ZONE 'Asia/Jakarta', 'DD/MM/YYYY HH24:MI')
  ) ORDER BY r.created_at DESC), '[]'::jsonb)
  INTO v_rows
  FROM public.hr_reimbursement_requests r
  JOIN public.karyawan k ON upper(btrim(coalesce(k.employee_id, ''))) = upper(btrim(coalesce(r.employee_id, '')))
  LEFT JOIN public.karyawan m ON upper(btrim(coalesce(m.employee_id, ''))) = upper(btrim(coalesce(k.approval_line_id, '')))
  LEFT JOIN public.karyawan ma ON upper(btrim(coalesce(ma.employee_id, ''))) = upper(btrim(coalesce(r.manager_approval_by, '')))
  LEFT JOIN public.karyawan ha ON upper(btrim(coalesce(ha.employee_id, ''))) = upper(btrim(coalesce(r.hr_approval_by, '')))
  WHERE r.status IN ('PENDING_ATASAN', 'PENDING_HR')
    AND public.rh_inc_component_eligible(v_app_rules, 'REIMBURSEMENT', k.employee_id, k.job_code, k.branch, k.role);

  RETURN jsonb_build_object('ok', true, 'records', v_rows, 'total', jsonb_array_length(v_rows));
END;
$function$;


GRANT EXECUTE ON FUNCTION public.hr_get_my_reimbursement_requests(text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_get_reimbursement_records(text, text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.hr_get_pending_reimbursement_approvals(text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.rh_get_pending_cancellation_approvals(text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.hr_get_reimbursement_recap(text, date, date, text, text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.hr_get_pending_reimbursement_tracking(text) TO anon, authenticated, service_role;

INSERT INTO public.hris_feature_migrations (migration_key, notes)
VALUES (
  '20261220_reimbursement_identity_and_photo_consistency',
  'Memperkaya RPC reimbursement (user, admin records, approvals, cancellations, recap, pending tracking) dengan nik/employee_name/nama, nama approval_line/manager/HR, status batal, dan face_photo_ver/facePhotoVer.'
)
ON CONFLICT (migration_key) DO UPDATE SET
  applied_at = now(),
  notes = EXCLUDED.notes;

NOTIFY pgrst, 'reload schema';

COMMIT;
