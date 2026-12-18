import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import vm from 'node:vm';

const ROOT = process.cwd();
const indexHtml = fs.readFileSync(path.join(ROOT, 'index.html'), 'utf8');
const swJs = fs.readFileSync(path.join(ROOT, 'sw.js'), 'utf8');
const sqlMig = fs.readFileSync(
  path.join(ROOT, 'database/migrations/20261208_dashboard_delegation_reimbursement_incentive_fixes.sql'),
  'utf8'
);
const sqlNotifMig = fs.readFileSync(
  path.join(ROOT, 'database/migrations/20261209_backend_10wib_push_and_realtime_notifications.sql'),
  'utf8'
);
const edgeDigestFn = fs.readFileSync(
  path.join(ROOT, 'database/Schema/edge_functions/functions/approver-digest-push/index.ts'),
  'utf8'
);

function extractScriptBlocks(html) {
  const blocks = [];
  const re = /<script\b([^>]*)>([\s\S]*?)<\/script>/gi;
  let m;
  while ((m = re.exec(html)) !== null) {
    const attrs = m[1] || '';
    if (/\bsrc\s*=/.test(attrs)) continue;
    blocks.push(m[2] || '');
  }
  return blocks;
}

function loadSlice(startMarker, endMarker, sandboxExtra = {}) {
  const start = indexHtml.indexOf(startMarker);
  const end = indexHtml.indexOf(endMarker, start);
  assert.ok(start >= 0, `Missing start marker: ${startMarker}`);
  assert.ok(end > start, `Missing end marker: ${endMarker}`);
  const code = indexHtml.slice(start, end);
  const ctx = {
    window: {},
    console,
    Intl,
    Date,
    Math,
    Number,
    String,
    Array,
    Object,
    Set,
    Map,
    JSON,
    localStorage: { getItem: () => null, setItem: () => {} },
    ...sandboxExtra
  };
  ctx.window = ctx;
  vm.runInNewContext(code, ctx);
  return ctx;
}

test('HTML inline scripts and service worker parse without syntax errors', () => {
  const blocks = extractScriptBlocks(indexHtml);
  assert.ok(blocks.length >= 2, 'Expected inline <script> blocks in index.html');
  blocks.forEach((code, idx) => {
    assert.doesNotThrow(() => {
      new vm.Script(code, { filename: `index-inline-${idx}.js` });
    }, `Inline script #${idx} syntax error`);
  });
  assert.doesNotThrow(() => {
    new vm.Script(swJs, { filename: 'sw.js' });
  }, 'sw.js syntax error');
});

test('PWA Service Worker & index.html release/cache versions match v14.22.0-reim-identity-mobile-superadmin / v101', () => {
  assert.match(swJs, /RH_SW_RELEASE\s*=\s*'v101-reim-identity-mobile-superadmin-pwa'/);
  assert.match(swJs, /RH_SHELL_CACHE\s*=\s*'rehholz-app-shell-v101'/);
  assert.match(swJs, /RH_EXPECTED_HTML_RELEASE\s*=\s*'v14\.22\.0-reim-identity-mobile-superadmin'/);
  assert.match(indexHtml, /<meta\s+name="reholz-release"\s+content="v14\.22\.0-reim-identity-mobile-superadmin">/);
  assert.match(indexHtml, /<meta\s+name="app-release"\s+content="v14\.22\.0-reim-identity-mobile-superadmin">/);
  assert.match(indexHtml, /sw\.js\?v=101/);
});

test('Legacy client-side 10:00 WIB notification timers and Web Audio chime code are completely removed', () => {
  const removedFrontendTokens = [
    'rhComputeApproverNotificationState',
    'RH_NOTIF_SOUND_KEY',
    'rhIsNotifSoundEnabled',
    'rhSetNotifSoundEnabled',
    'rhPlayNotificationChime',
    'rhCheck10WibApproverNotification',
    'rhRenderMobileNotifBar',
    'rhInit10WibApproverTimer',
    'rhMobileNotifBar',
    'rkNotifReminderBar',
    'rkNotifTest10Btn',
    'rkNotifSoundBtn',
    'REHOLZ_PLAY_NOTIF_SOUND',
    'periodicsync',
    'APPROVER_REMINDER_CHECK'
  ];
  for (const token of removedFrontendTokens) {
    assert.equal(indexHtml.includes(token), false, `Legacy notification token still present in index.html: ${token}`);
  }

  const removedSwTokens = [
    'RH_NOTIF_DB_NAME',
    'reholz_pwa_notif_v1',
    'maybeShow10WibApproverNotification',
    'notifyOpenClientsToPlayChime',
    'getWibClock',
    'REHOLZ_PLAY_NOTIF_SOUND',
    'APPROVER_REMINDER_CHECK',
    'periodicsync',
    'reholz-approver-10wib\''
  ];
  for (const token of removedSwTokens) {
    assert.equal(swJs.includes(token), false, `Legacy notification token still present in sw.js: ${token}`);
  }
});

test('Backend 10:00 WIB pg_cron + Web Push + Supabase Realtime pipeline is wired end-to-end', () => {
  // Service worker handles OS push notifications natively (silent: false)
  assert.match(swJs, /self\.addEventListener\('push'/);
  assert.match(swJs, /silent:\s*false/);
  assert.match(swJs, /renotify:\s*true/);
  assert.match(swJs, /vibrate:\s*\[220,\s*100,\s*220,\s*100,\s*280\]/);
  assert.match(swJs, /REHOLZ_OPEN_APPROVALS/);

  // Frontend subscribes to PushManager & Supabase Realtime digest table
  assert.match(indexHtml, /rh_get_push_public_config/);
  assert.match(indexHtml, /rh_upsert_push_subscription/);
  assert.match(indexHtml, /rh_remove_push_subscription/);
  assert.match(indexHtml, /hris_approval_digest_logs/);
  assert.match(indexHtml, /approver-digest-push\?action=public_key/);
  assert.match(indexHtml, /rhInitBackendNotifications/);
  assert.match(indexHtml, /rhCleanupBackendNotifications/);

  // SQL migration schedules 10:00 WIB ('0 3 * * *' UTC) & collects digests including delegations
  assert.match(sqlNotifMig, /hris_push_subscriptions/);
  assert.match(sqlNotifMig, /hris_approval_digest_logs/);
  assert.match(sqlNotifMig, /supabase_realtime/);
  assert.match(sqlNotifMig, /rh_collect_daily_approver_digests/);
  assert.match(sqlNotifMig, /rh_delegators_for_actor/);
  assert.match(sqlNotifMig, /rh_actor_has_superadmin_delegation/);
  assert.match(sqlNotifMig, /'0 3 \* \* \*'/);
  assert.match(sqlNotifMig, /rh_trigger_10wib_digest_job/);

  // Edge function sends encrypted Web Push notifications
  assert.match(edgeDigestFn, /webpush\.sendNotification/);
  assert.match(edgeDigestFn, /rh_collect_daily_approver_digests/);
  assert.match(edgeDigestFn, /rh_mark_digest_push_result/);
  assert.match(edgeDigestFn, /rh_deactivate_push_endpoint/);
});

test('rhComputeIncentiveRowTotals honors flexible excluded_components (partial and ALL)', () => {
  const ctx = loadSlice(
    'function rhComputeIncentiveRowTotals(row, formula)',
    'function rhComputeIncentiveBkkBreakdown('
  );
  const baseRow = {
    job_code: 'STAFF',
    meal_amount: 100000,
    meal_days: 5,
    transport_amount: 76925,
    transport_days: 5,
    phone_amount: 19230,
    phone_days: 5,
    outside_amount: 150000,
    area_1_amount: 150000,
    picket_amount: 60000,
    picket_hours: 4
  };
  const partial = ctx.rhComputeIncentiveRowTotals({
    ...baseRow,
    excluded_components: ['MEAL', 'TRANSPORT']
  }, {});
  assert.equal(partial.meal, 0);
  assert.equal(partial.mealDays, 0);
  assert.equal(partial.transport, 0);
  assert.equal(partial.transportDays, 0);
  assert.equal(partial.phone, 19230);
  assert.equal(partial.outside, 150000);
  assert.equal(partial.picket, 60000);
  assert.equal(partial.total, 19230 + 150000 + 60000);

  const full = ctx.rhComputeIncentiveRowTotals({
    ...baseRow,
    excluded_components: ['ALL']
  }, {});
  assert.equal(full.total, 0);
  assert.equal(full.meal, 0);
  assert.equal(full.phone, 0);
  assert.equal(full.outside, 0);
});

test('Delegation helpers normalize legacy keys and grant effective approver & acting rights', () => {
  const ctx = loadSlice(
    'function rhApprovalTodayIso(',
    'function rhDefaultRolePermissions('
  );
  const normalized = ctx.rhNormalizeApprovalDelegations([
    {
      from_nik: 'EMP-MGR',
      to_nik: 'EMP-DEL',
      start_date: '2025-01-01',
      end_date: '2099-12-31',
      active: true
    }
  ]);
  assert.equal(normalized.length, 1);
  assert.equal(normalized[0].delegatorNik, 'EMP-MGR');
  assert.equal(normalized[0].delegateNik, 'EMP-DEL');

  const rules = { approvalDelegations: normalized };
  const user = { nik: 'EMP-DEL', role: 'KARYAWAN', hasSubordinates: false };
  assert.equal(ctx.rhIsEffectiveApproverUser(user, false, rules, [], '2026-12-08'), true);
  assert.equal(
    ctx.rhCanActApprovalWithDelegation(
      'cuti',
      { approvalLineId: 'EMP-MGR', nik: 'EMP-STAFF', statusAtasan: 'PENDING', statusHR: 'PENDING' },
      user,
      rules,
      [],
      '2026-12-08'
    ),
    true
  );
  assert.equal(
    ctx.rhCanActApprovalWithDelegation(
      'reimbursement',
      { approval_line_id: 'EMP-MGR', nik: 'EMP-STAFF', status: 'PENDING_ATASAN', pending_stage: 'ATASAN' },
      user,
      rules,
      [],
      '2026-12-08'
    ),
    true
  );
});

test('Sidebar, Settings hub, Area Lain modal, and Saturday meal controls exist in expected locations', () => {
  // Rekap Reimbursement in sidebar + page container
  assert.match(indexHtml, /<button data-p="reimbursementRecap">[\s\S]*?Rekap Reimbursement<\/button>/);
  assert.match(indexHtml, /<section class="rk-page" id="rkp-reimbursementRecap"><\/section>/);
  assert.match(indexHtml, /function renderReimbursementRecapPage\(\)/);

  // Setting Insentif moved out of Insentif group and into Settings hub
  const insentifGroupMatch = indexHtml.match(/Insentif<span class="rk-chev">[\s\S]*?<\/div>\s*<\/div>/);
  assert.ok(insentifGroupMatch, 'Insentif sidebar group exists');
  assert.doesNotMatch(insentifGroupMatch[0], /data-p="incentive-settings"/);
  assert.match(indexHtml, /SETTINGS_SUBPAGES\s*=\s*\[[^\]]*'incentive-settings'/);

  // Area Lain warning copy & green/red choices
  assert.match(indexHtml, /id="ovAreaLainWarn"/);
  assert.match(indexHtml, /Pilih Area ini jika anda sedang ditugaskan untuk Dinas Luar \(tidak berada di sekitar kota homebase anda bekerja\)/);
  assert.match(indexHtml, /id="btnAreaSekitar"[^>]*>Pilih area sekitar<\/button>/);
  assert.match(indexHtml, /id="btnLanjutkanAreaLain"[^>]*>Lanjutkan Area Lain<\/button>/);

  // Saturday meal & flexible exclusions
  assert.match(indexHtml, /meal_saturday_only_field_leads/);
  assert.match(indexHtml, /INCENTIVE_EXCLUSION_COMPONENTS/);
});

test('SQL migration includes all required RPC updates & fixes', () => {
  assert.match(sqlMig, /rh_is_employee_scheduled_workday/);
  assert.match(sqlMig, /hr_attendance_today/);
  assert.match(sqlMig, /hr_get_dashboard_panels/);
  assert.match(sqlMig, /excluded_components/);
  assert.match(sqlMig, /hr_set_incentive_employee_exclusion/);
  assert.match(sqlMig, /meal_saturday_only_field_leads/);
  assert.match(sqlMig, /rh_cp_is_actor_delegate_or_mgr/);
  assert.match(sqlMig, /hr_get_reimbursement_recap/);
});

test('SQL 20261210 + server.js + index.html cover MO/CI checkpoints, diff-area rules, Pasuruan PM & JSON probe fix', () => {
  const sql20261210 = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261210_checkpoint_mo_ci_audit_sync_and_area_rules.sql'),
    'utf8'
  );
  const serverJs = fs.readFileSync(path.join(ROOT, 'server.js'), 'utf8');

  assert.ok(/checkpoint_type/.test(sql20261210), 'SQL missing checkpoint_type');
  assert.ok(/rh_submit_checkpoint/.test(sql20261210), 'SQL missing rh_submit_checkpoint');
  assert.ok(/rh_get_pending_checkpoint_approvals[\s\S]*?'\[\]'::jsonb/.test(sql20261210), 'rh_get_pending_checkpoint_approvals must return empty []');
  assert.ok(/employeeDiffClockOutArea/.test(sql20261210), 'SQL missing employeeDiffClockOutArea');
  assert.ok(/FROM public\.sales_checkpoints[\s\S]*?pasuruan/i.test(sql20261210), 'SQL pm_pasuruan_daily must include sales_checkpoints for Pasuruan visits');
  assert.ok(/rh_collect_daily_approver_digests/.test(sql20261210), 'SQL missing rh_collect_daily_approver_digests');

  // server.js guarantees JSON responses for /api/* (never HTML '<')
  assert.match(serverJs, /app\.use\('\/api'/);
  assert.match(serverJs, /res\.status\(404\)\.json/);

  // Frontend Test Ringan probe parses text safely, falls back to direct CORS REST/Storage probe, and clarifies Target PAT not needed
  assert.ok(/\.\/api\/migration\/probe/.test(indexHtml), 'Missing relative migration probe path');
  assert.ok(/runDirectBrowserProbe/.test(indexHtml), 'Missing direct browser probe fallback');
  assert.ok(/Service Role Key Target \(Tidak butuh PAT\)/.test(indexHtml), 'Missing Target PAT clarity label');

  // Checkpoint sidebar moved to Checkpoint >> Sales + Checkpoint >> Construction & Instalation (pure tables + XLSX, no embedded maps)
  assert.ok(/Checkpoint<span class="rk-chev">/.test(indexHtml), 'Missing Checkpoint sidebar group');
  assert.ok(/<button data-p="sales">[\s\S]{0,400}Sales<\/button>/.test(indexHtml), 'Missing Sales submenu under Checkpoint');
  assert.ok(/<button data-p="construction">[\s\S]{0,400}Construction &amp; Instalation<\/button>/.test(indexHtml), 'Missing Construction & Instalation submenu');
  assert.equal(indexHtml.includes('id="rkSalesMap"'), false, 'Checkpoint Sales must NOT render embedded map');
  assert.equal(indexHtml.includes('id="rkCiMap"'), false, 'Checkpoint CI must NOT render embedded map');
  assert.equal(indexHtml.includes('paintDedicatedCheckpointMap'), false, 'Dedicated checkpoint page map renderer must be removed');
  assert.ok(/exportSalesCheckpointsXlsx/.test(indexHtml), 'Sales table must support XLSX export');
  assert.ok(/exportConstructionCheckpointsXlsx/.test(indexHtml), 'CI table must support XLSX export');
  assert.ok(/<th>Nomor<\/th><th>Tanggal<\/th><th>Nama Sales<\/th><th>Start dari<\/th><th>Tiba di<\/th><th>Mode Transport<\/th><th>Remarks<\/th><th>Note<\/th><th>Firma<\/th><th>PIC Client<\/th><th>No\. Telepon<\/th>['\s+]*<\/tr>/.test(indexHtml), 'Sales table must omit Status column (11 cols)');
  assert.ok(/<th>Nomor<\/th><th>Tanggal<\/th><th>Nama Karyawan<\/th><th>Start dari<\/th><th>Tiba di<\/th><th>Remarks<\/th>['\s+]*<\/tr>/.test(indexHtml), 'CI table must use concise 6-column layout without Status');
  assert.ok(/id="rkAttLiveMap"[\s\S]{0,500}Checkpoint MO[\s\S]{0,200}Checkpoint CI/.test(indexHtml), 'Unified map must live in Persebaran Karyawan');
  assert.ok(/id="rkAttLiveTypeFilter"/.test(indexHtml), 'Persebaran Karyawan should include map layer filter (Semua / MO / CI / Active)');

  // MO Remarks dropdown has exact 6 options (Office Work removed) & CI has simplified fields
  ['Pilih', 'Presentasi Online', 'Follow Up', 'Nego (Ada Quote)', 'Koordinasi (Ada Kontrak)', 'Problem!'].forEach((opt) => {
    assert.ok(indexHtml.includes(opt), `Missing MO Remarks option: ${opt}`);
  });
  assert.equal(indexHtml.includes('Office Work (tidak ada kegiatan presentasi)'), false, 'Office Work option must be removed from Checkpoint dropdown');
  assert.ok(/id="cpFieldRemarksText"/.test(indexHtml), 'Missing CI Remarks container');
  assert.ok(/id="cpRemarksText"/.test(indexHtml), 'Missing CI Remarks text input');
});

test('Settings helpers resolve per-employee Checkpoint MO/CI mode and Diff Clock-In/Out Area permissions', () => {
  const ctx = loadSlice(
    'function rhFindMapEntryByNik(',
    'function rhEvaluateMultiOfficeCheck('
  );
  const rules = {
    attendancePolicy: { lockClockOutAreaToClockIn: true },
    employeeCheckpointModes: { 'RH002': 'CI', 'RH003': 'NONE' },
    employeeDiffClockOutArea: { 'RH002': true, 'RH004': false }
  };
  assert.equal(ctx.rhResolveEmployeeCheckpointMode(rules, { nik: 'RH001' }), 'MO');
  assert.equal(ctx.rhResolveEmployeeCheckpointMode(rules, { nik: 'rh002' }), 'CI');
  assert.equal(ctx.rhResolveEmployeeCheckpointMode(rules, { nik: 'RH003' }), 'NONE');

  assert.equal(ctx.rhResolveEmployeeDiffClockOutArea(rules, 'RH001').allowed, false);
  assert.equal(ctx.rhResolveEmployeeDiffClockOutArea(rules, 'rh002').allowed, true);
  assert.equal(ctx.rhResolveEmployeeDiffClockOutArea(rules, 'rh002').source, 'custom');
  assert.equal(ctx.rhResolveEmployeeDiffClockOutArea(rules, 'RH004').allowed, false);
});

test('Checkpoints require ZERO approval and route polylines start from Clockin with Red (MO) / Yellow (CI) teardrops', () => {
  const apprCtx = loadSlice('function rhApprovalTodayIso(', 'function rhDefaultRolePermissions(');
  const superUser = { nik: 'SA01', role: 'SUPERADMIN', hasSubordinates: true };
  assert.equal(
    apprCtx.rhCanActApprovalWithDelegation('checkpoint', { approval_line_id: 'SA01', nik: 'RH01', status: 'PENDING_ATASAN' }, superUser, {}, [], '2026-12-08'),
    false
  );
  assert.equal(apprCtx.rhCanDirectCancelCheckpoint({ employee_id: 'RH01', status: 'DISETUJUI' }, 'RH01'), true);
  assert.equal(apprCtx.rhCanRequestCancelCheckpoint({ employee_id: 'RH01', status: 'DISETUJUI' }, 'RH01'), false);

  const mapCtx = loadSlice('var RH_STANDARD_AREAS = [', 'function rhFormatTime24(');
  const moPin = mapCtx.rhCheckpointMapPinHtml('MO');
  const ciPin = mapCtx.rhCheckpointMapPinHtml('CI');
  assert.match(moPin, /#D92D20/);
  assert.match(moPin, /viewBox="0 0 25 41"/);
  assert.match(ciPin, /#EAB308/);
  assert.match(ciPin, /viewBox="0 0 25 41"/);

  const cpRows = [
    { id: 'c1', employee_id: 'RH01', employee_name: 'Andi', checkpoint_type: 'MO', tanggal: '2026-12-08', timestamp: '2026-12-08T09:00:00+07:00', latitude: -7.26, longitude: 112.75, start_from: 'Kantor', arrived_coord: '-7.26, 112.75', remarks: 'Follow Up' },
    { id: 'c2', employee_id: 'RH01', employee_name: 'Andi', checkpoint_type: 'MO', tanggal: '2026-12-08', timestamp: '2026-12-08T11:00:00+07:00', latitude: -7.29, longitude: 112.73, start_from: '-7.26, 112.75', arrived_coord: '-7.29, 112.73', remarks: 'Nego (Ada Quote)' },
    { id: 'c3', employee_id: 'RH02', employee_name: 'Budi', checkpoint_type: 'CI', tanggal: '2026-12-08', timestamp: '2026-12-08T10:00:00+07:00', latitude: -7.64, longitude: 112.90, start_from: 'Kantor Surabaya', arrived_coord: '-7.64, 112.90', remarks: 'Pemasangan lemari' }
  ];
  const attRows = [
    { employee_id: 'RH01', date: '2026-12-08', tipe: 'MASUK', time: '08:00', latitude: -7.25, longitude: 112.74, location_address: 'Kantor Pusat' },
    { employee_id: 'RH02', date: '2026-12-08', tipe: 'MASUK', time: '08:05', latitude: -7.25, longitude: 112.74, location_address: 'Kantor Pusat' }
  ];
  const groups = mapCtx.rhGroupCheckpointRoutesByEmployee(cpRows, attRows, { checkpointType: 'ALL' });
  assert.equal(groups.length, 2);
  const moGroup = groups.find((g) => g.checkpointType === 'MO');
  assert.ok(moGroup.clockInPoint, 'Clock-in starting point included');
  assert.equal(moGroup.polyline.length, 3, 'Route connects ClockIn -> CP1 -> CP2');
  assert.deepEqual(Array.from(moGroup.polyline[0]), [-7.25, 112.74]);
});

test('Audit Insentif reconciles 100% (Selisih = Rp 0) with Rekap Insentif across exclusions, caps, diff-area & Pasuruan PM checkpoint', () => {
  const ctx = loadSlice('var RH_STANDARD_AREAS = [', 'window.rhBuildIncentiveAuditView = rhBuildIncentiveAuditView;');
  const formula = {
    meal_other: 20000,
    meal_ob: 15000,
    transport_daily: 15385,
    transport_cap: 400000,
    transport_threshold: 25,
    phone_daily: 3846,
    phone_cap: 100000,
    phone_threshold: 25,
    piket_hourly_rate: 15000,
    extra_transport_pm_pasuruan: 100000
  };
  const recapRows = [
    {
      employee_id: 'RH10',
      nama: 'Sari PM',
      job_code: 'PM',
      branch: 'Surabaya',
      attendance_days: 2,
      punctual_days: 2,
      meal_amount: 20000,
      transport_amount: 15385,
      phone_amount: 7692,
      area_1_amount: 150000,
      outside_amount: 150000,
      picket_amount: 0,
      extra_transport_amount: 100000,
      family_trip_amount: 50000,
      reimburse_entertain_amount: 200000,
      reimburse_transport_amount: 75000,
      underpayment_amount: 10000,
      excluded_components: ['MEAL'],
      details: [
        {
          date: '2026-12-07',
          attendance_code: 'H',
          area: 'Kantor',
          clock_in: '08:00',
          clock_out: '17:00',
          punctuality_status: 'ON_TIME',
          meal_amount: 20000,
          transport_eligible: true,
          phone_eligible: true,
          pasuruan_checkpoint: true,
          extra_transport_eligible: true
        },
        {
          date: '2026-12-08',
          attendance_code: 'DL1',
          area: 'Area 1',
          clock_in: '08:00',
          clock_out: '17:00',
          punctuality_status: 'ON_TIME',
          meal_amount: 0,
          transport_eligible: false,
          phone_eligible: true,
          outside_amount: 150000,
          diff_clock_area_replaced: true,
          clock_in_area: 'Kantor',
          clock_out_area: 'Area 1'
        }
      ]
    }
  ];

  const auditAll = ctx.rhBuildIncentiveAuditView(recapRows, 'ALL', '', formula);
  assert.equal(auditAll.kpis.diffAmount, 0, 'Total checked-all Audit must equal Rekap with Rp 0 diff');
  assert.equal(auditAll.summaryRows.length, 1);
  assert.equal(auditAll.summaryRows[0].compValues.MEAL, 0, 'Excluded MEAL must remain 0 in Audit');
  assert.equal(auditAll.summaryRows[0].compValues.EXTRA_TRANSPORT, 100000, 'PM Pasuruan visit via checkpoint included');
  assert.equal(auditAll.summaryRows[0].compValues.OUTSIDE_1, 150000);
  assert.equal(auditAll.summaryRows[0].diff, 0);

  // Multi-component checkbox subset
  const auditSubset = ctx.rhBuildIncentiveAuditView(recapRows, ['OUTSIDE_1', 'EXTRA_TRANSPORT'], '', formula);
  assert.equal(auditSubset.activeComponents.length, 2);
  assert.equal(auditSubset.kpis.totalAmount, 250000);
});

test('Excel column header filter & smart value comparison helpers sort Rp currency and filter unique values', () => {
  const ctx = loadSlice('function rhNormalizeExcelFilterValue(', 'window.rhExcelFilterValueMatches = rhExcelFilterValueMatches;');
  assert.equal(ctx.rhCompareExcelCellValues('Rp 15.000', 'Rp 1.200.000', 'asc') < 0, true);
  assert.equal(ctx.rhCompareExcelCellValues('08/12/2026', '01/12/2026', 'desc') < 0, true);

  const opts = ctx.rhExcelFilterCollectOptions(['Area 1', 'Area 2', 'Area 1', '', 'Area Lain'], 'area 1');
  assert.equal(opts.length, 1);
  assert.equal(opts[0].value, 'Area 1');
  assert.equal(opts[0].count, 2);

  assert.equal(ctx.rhExcelFilterValueMatches('  Area 1 ', new Set(['Area 1'])), true);
  assert.equal(ctx.rhExcelFilterValueMatches('Area 2', new Set(['Area 1'])), false);
  assert.ok(/function rhInitExcelColumnFilters\(\)/.test(indexHtml), 'Missing rhInitExcelColumnFilters');
  assert.ok(/rhExcelFilterPop/.test(indexHtml), 'Missing rhExcelFilterPop');
});

test('SQL 20261211 fixes incentive recap RPC timeout, Pasuruan boundary, schema guards & hris_feature_migrations columns', () => {
  const sql20261210 = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261210_checkpoint_mo_ci_audit_sync_and_area_rules.sql'),
    'utf8'
  );
  const sql20261211 = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261211_fix_incentive_recap_rpc_timeout_and_guards.sql'),
    'utf8'
  );

  [sql20261210, sql20261211].forEach((sql) => {
    const sqlNoComments = sql.replace(/--[^\n]*/g, '');
    assert.equal(/\\bpasuruan\\b/i.test(sqlNoComments), false, 'SQL must NOT use POSIX backspace \\bpasuruan\\b');
    assert.match(sqlNoComments, /\\ypasuruan\\y/i);
    assert.equal(/hris_feature_migrations\s*\(\s*migration_key\s*,\s*note\s*\)/i.test(sqlNoComments), false, 'SQL must NOT insert into nonexistent note column');
  });

  assert.match(sql20261211, /excluded_components/);
  assert.match(sql20261211, /sales_checkpoints/);
  assert.match(sql20261211, /SET\s+statement_timeout\s+TO\s+'60s'/i);
  assert.match(sql20261211, /GRANT\s+EXECUTE\s+ON\s+FUNCTION\s+public\.hr_get_incentive_employee_recap/i);
  assert.match(sql20261211, /NOTIFY\s+pgrst\s*,\s*'reload schema'/i);
  assert.match(sql20261211, /notes/i);
});

test('Pure date helpers format dates, timestamps, periods, and Personal File XLSX exports in dd-mm-yyyy', () => {
  const dateCtx = loadSlice('function rhFormatDateDmy(', 'function rhUpdateManageSelection(');
  assert.equal(dateCtx.rhFormatDateDmy('2026-12-08'), '08-12-2026');
  assert.equal(dateCtx.rhFormatDateDmy('8/12/2026'), '08-12-2026');
  assert.equal(dateCtx.rhFormatDateDmy('2026-12-08T03:05:00Z'), '08-12-2026');
  assert.equal(dateCtx.rhFormatDateDmy(''), '—');
  assert.equal(dateCtx.rhFormatDateDmy(null, ''), '');

  assert.equal(dateCtx.rhFormatDateTimeDmy('2026-12-08T03:05:00Z'), '08-12-2026 10:05');
  assert.equal(
    dateCtx.rhFormatDateTimeDmy('2026-12-08 09:15:30', { seconds: true, wib: true }),
    '08-12-2026 09:15:30 WIB'
  );
  assert.equal(dateCtx.rhFormatPeriodRangeDmy('2026-11-06', '2026-12-05'), '06-11-2026 s.d. 05-12-2026');

  const bounds = dateCtx.rhMonthBoundsDmy('2026-12');
  assert.deepEqual(
    {
      from: bounds.from,
      to: bounds.to,
      fromDmy: bounds.fromDmy,
      toDmy: bounds.toDmy,
      label: bounds.label
    },
    {
      from: '2026-11-06',
      to: '2026-12-05',
      fromDmy: '06-11-2026',
      toDmy: '05-12-2026',
      label: '06-11-2026 s.d. 05-12-2026'
    }
  );

  const exportCtx = loadSlice('function rhBuildPersonalFileExportRows(', 'function rhBranchKeyPure(');
  const rows = exportCtx.rhBuildPersonalFileExportRows(
    [
      {
        nik: 'RH-100',
        nama: 'Budi Santoso',
        birth_date: '1992-04-15',
        join_date: '2022-01-10',
        contract_end_date: '2027-01-10'
      }
    ],
    {},
    {}
  );
  assert.equal(rows.length, 2);
  const hdr = rows[0];
  const row = rows[1];
  assert.equal(row[hdr.indexOf('Tanggal Lahir')], '15-04-1992');
  assert.equal(row[hdr.indexOf('Tanggal Bergabung')], '10-01-2022');
  assert.equal(row[hdr.indexOf('Akhir Kontrak')], '10-01-2027');
  assert.match(row[hdr.indexOf('Masa Kerja')], /\d+ tahun \d+ bulan \d+ hari/);
});

test('Incentive RPC fallback, period chips, filter Apply button contrast, and Clean UI markers hold', () => {
  // Frontend RPC fallback helper & both callers
  assert.match(indexHtml, /function rhFetchIncentiveEmployeeRecap\(params,\s*opts\)/);
  assert.match(indexHtml, /hr_get_incentive_employee_recap__base/);
  assert.match(indexHtml, /function loadIncentiveEmployeeRecap\(force\)[\s\S]{0,1400}rhFetchIncentiveEmployeeRecap\(/);
  assert.match(indexHtml, /function loadIncentiveAuditRecap\(force\)[\s\S]{0,1400}rhFetchIncentiveEmployeeRecap\(/);

  // Period chips on period-bound tables
  [
    'rkAttMonitorPeriod',
    'rkSalesPeriod',
    'rkCiPeriod',
    'rkCalPeriod',
    'rkCutiPeriod',
    'rkSummaryPeriod',
    'rkLogPeriod',
    'rkReimRecapRange',
    'Kontrak Berakhir (60 Hari)</h3><span class="rk-period-chip">',
    'Rekap Insentif Karyawan</h3><span class="rk-period-chip">'
  ].forEach((token) => {
    assert.ok(indexHtml.includes(token), `Missing period chip token: ${token}`);
  });

  // Explicit high-contrast CSS for Terapkan button inside document.body popover
  assert.match(indexHtml, /\.rh-xl-pop \.rk-mini\.primary\s*\{[\s\S]*?#007850\s*!important[\s\S]*?#FFFFFF\s*!important/);

  // Clean UI: helper/guide DOM blocks removed from render templates
  assert.equal(indexHtml.includes('class="rk-pin-intro"'), false, 'Pin intro guide copy should be removed');
  assert.equal(indexHtml.includes('class="rk-pin-help"'), false, 'Pin help guide box should be removed');
  assert.equal(indexHtml.includes('class="rk-mitra-subordinate-note"'), false, 'Mitra subordinate guide copy should be removed');
  assert.equal(indexHtml.includes('id="rkCalSyncNote"'), false, 'Idle calendar sync note element should be removed');
});

test('Checkpoint CP2, CP3+ locks Start dari strictly to previous checkpoint coordinate in frontend & SQL', () => {
  const ctx = loadSlice('var RH_STANDARD_AREAS = [', 'function rhUpdateManageSelection(');
  const today = '2026-12-08';

  // CP1 (no prior active checkpoint) -> empty (editable)
  assert.equal(ctx.rhResolveNextCheckpointStartFrom([], today, 'MO', 'RH01'), '');
  assert.equal(
    ctx.rhResolveNextCheckpointStartFrom(
      [{ id: 'cp0', employee_id: 'RH01', checkpoint_type: 'MO', checkpoint_date: today, status: 'DIBATALKAN', latitude: -7.2, longitude: 112.7 }],
      today,
      'MO',
      'RH01'
    ),
    ''
  );

  // CP2 -> must return CP1 coordinate even if company_firm is present (never company_firm)
  const cp1 = {
    id: 'cp1',
    employee_id: 'RH01',
    checkpoint_type: 'MO',
    checkpoint_date: today,
    checkpoint_at: '2026-12-08T09:00:00+07:00',
    sequence_no: 1,
    company_firm: 'PT Maju Jaya',
    latitude: -7.250000,
    longitude: 112.740000,
    arrived_coord: '-7.250000, 112.740000',
    status: 'DISETUJUI'
  };
  assert.equal(
    ctx.rhResolveNextCheckpointStartFrom([cp1], today, 'MO', 'RH01'),
    '-7.250000, 112.740000'
  );
  // Different checkpoint type or employee remains CP1 -> ''
  assert.equal(ctx.rhResolveNextCheckpointStartFrom([cp1], today, 'CI', 'RH01'), '');
  assert.equal(ctx.rhResolveNextCheckpointStartFrom([cp1], today, 'MO', 'RH02'), '');

  // CP3 -> must return CP2 coordinate even if CP2 only has lat/lon
  const cp2 = {
    id: 'cp2',
    employee_id: 'RH01',
    checkpoint_type: 'MO',
    checkpoint_date: today,
    checkpoint_at: '2026-12-08T11:30:00+07:00',
    sequence_no: 2,
    company_firm: 'CV Klien Dua',
    latitude: -7.289123,
    longitude: 112.734567,
    status: 'DISETUJUI'
  };
  assert.equal(
    ctx.rhResolveNextCheckpointStartFrom([cp1, cp2], today, 'MO', 'RH01'),
    '-7.289123, 112.734567'
  );

  // If CP2 is cancelled, CP2 next start falls back to CP1 coordinate
  const cp2Cancelled = Object.assign({}, cp2, { status: 'DIBATALKAN' });
  assert.equal(
    ctx.rhResolveNextCheckpointStartFrom([cp1, cp2Cancelled], today, 'MO', 'RH01'),
    '-7.250000, 112.740000'
  );

  // Frontend locks #cpStartFrom readonly & enforces lockedPrevStart on submitCheckpoint
  assert.match(indexHtml, /#s-checkpoint \.cp-field input\[readonly\],#s-checkpoint \.cp-field input\.cp-input-locked/);
  assert.match(indexHtml, /function applyCheckpointAutoStartFrom\(rows, force\)[\s\S]{0,800}startEl\.readOnly\s*=\s*true[\s\S]{0,300}cp-input-locked/);
  assert.match(indexHtml, /function submitCheckpoint\(\)[\s\S]{0,1600}lockedPrevStart\s*=\s*rhResolveNextCheckpointStartFrom/);

  // Both SQL migrations enforce v_prev_coord on rh_submit_checkpoint
  const sql20261210 = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261210_checkpoint_mo_ci_audit_sync_and_area_rules.sql'),
    'utf8'
  );
  const sql20261211 = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261211_fix_incentive_recap_rpc_timeout_and_guards.sql'),
    'utf8'
  );
  [sql20261210, sql20261211].forEach((sql) => {
    assert.match(sql, /INTO\s+v_prev_coord[\s\S]{0,600}IF\s+NULLIF\(btrim\(coalesce\(v_prev_coord,\s*''\)\),\s*''\)\s+IS\s+NOT\s+NULL\s+THEN\s+v_start\s*:=\s*btrim\(v_prev_coord\)/i);
  });
});

test('SQL 42804 UNION fix, DB indexes, read-only period date range fields, and recap/audit optimizations hold', () => {
  const sql20261210 = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261210_checkpoint_mo_ci_audit_sync_and_area_rules.sql'),
    'utf8'
  );
  const sql20261211 = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261211_fix_incentive_recap_rpc_timeout_and_guards.sql'),
    'utf8'
  );

  // 1. SQL 42804 UNION alignment & CTE optimizations in both 20261210 and 20261211
  [sql20261210, sql20261211].forEach((sql) => {
    const dailySeedMatch = sql.match(/,\s*daily_seed AS \([\s\S]*?\)\s*,\s*day0 AS \(/);
    assert.ok(dailySeedMatch, 'Missing daily_seed CTE');
    assert.equal(/SELECT\s+d\.\*/i.test(dailySeedMatch[0]), false, 'daily_seed must not use bare SELECT d.*');
    assert.match(dailySeedMatch[0], /d\.area_count::bigint AS area_count/);
    assert.match(dailySeedMatch[0], /d\.attendance_marker::text AS attendance_marker/);
    assert.match(dailySeedMatch[0], /sd\.area_count::bigint AS area_count/);
    assert.match(dailySeedMatch[0], /sd\.attendance_marker::text AS attendance_marker/);
    assert.match(sql, /approved_period_leave AS \(/);
    assert.match(sql, /raw_rhatt_tag/);
    assert.match(sql, /norm_area/);
  });

  // 2. Composite DB indexes in 20261211
  [
    'idx_absensi_emp_tgl',
    'idx_sales_cp_date_emp',
    'idx_pengajuan_cuti_approved_dates',
    'idx_reim_req_period_emp'
  ].forEach((idxName) => {
    assert.ok(sql20261211.includes(idxName), `Missing index ${idxName} in 20261211`);
  });

  // 3. Read-only Rentang Tanggal inputs on Rekap Insentif, Audit Insentif, and Rekap Reimbursement
  ['rkIncEmpPeriodRange', 'rkIncAuditPeriodRange', 'rkReimRecapPeriodRange'].forEach((id) => {
    assert.match(indexHtml, new RegExp(`id="${id}"[^>]*readonly\\s+aria-readonly="true"`));
  });
  assert.match(indexHtml, /\.rk-in\.rk-period-readonly/);

  // 4. Optimization helpers, race guards, cache slicing & deterministic SQL error classification
  assert.match(indexHtml, /function rhInvalidateIncentiveRecapCache\(\)/);
  assert.match(indexHtml, /window\.__RH_INC_ALL_RECAP_CACHE/);
  assert.match(indexHtml, /window\.__RH_INC_INFLIGHT/);
  assert.match(indexHtml, /reqSeq\s*!==\s*incentiveUI\._reqSeq/);
  assert.match(indexHtml, /reqSeq\s*!==\s*incentiveAuditUI\._reqSeq/);
  assert.match(indexHtml, /reqSeq\s*!==\s*reimRecapUI\._reqSeq/);

  const optCtx = loadSlice(
    'function rhSliceAllEmployeeRecapPack(',
    'function rhFetchIncentiveEmployeeRecap('
  );
  assert.equal(optCtx.rhIsRetryableIncentiveRpcError({ code: '42804', message: 'UNION types text and bigint cannot be matched' }), false);
  assert.equal(optCtx.rhIsRetryableIncentiveRpcError({ code: 'PGRST202', message: 'Could not find function' }), true);
  assert.equal(optCtx.rhIsRetryableIncentiveRpcError({ code: '57014', message: 'statement timeout' }), true);

  const sliced = optCtx.rhSliceAllEmployeeRecapPack(
    { ok: true, records: [{ employee_id: 'RH01', total: 10 }, { employee_id: 'RH02', total: 20 }] },
    'RH02'
  );
  assert.equal(sliced.records.length, 1);
  assert.equal(sliced.records[0].employee_id, 'RH02');

  // 5. Incentive PDF slip distinguishes Hybrid/WFA per-category overbudget labels cleanly
  assert.equal(indexHtml.includes('Overbudget (bagian Entertain/Transport · non-payable)'), false);
  assert.match(indexHtml, /var isFlexReimJob=\(job==='HYBRID'\|\|job==='WFA'\);/);
  assert.match(indexHtml, /rowHtml\('- Entertain Over Budget'/);
  assert.match(indexHtml, /rowHtml\('- Transport Over Budget'/);
});

test('Migrasi DB Colab & Apps Script vault embedding, token error guards, and UI modal hold', async () => {
  const migCtx = loadSlice(
    'var RH_MIGRATION_VAULT_STORAGE_KEY =',
    'window.rhNormalizeCancelState = rhNormalizeCancelState;',
    {
      crypto: globalThis.crypto,
      btoa: (str) => Buffer.from(str, 'binary').toString('base64'),
      atob: (b64) => Buffer.from(b64, 'base64').toString('binary'),
      TextEncoder,
      TextDecoder
    }
  );

  // 1. Live AES-256-GCM vault round-trip & embedded Colab notebook skips token prompt
  const sampleCfg = {
    sourceUrl: 'https://srcproj123.supabase.co',
    sourceServiceKey: 'srv_key_1',
    sourcePooler: 'postgres://postgres.srcproj123:pw@aws-0-ap-southeast-1.pooler.supabase.com:5432/postgres',
    targetUrl: 'https://tgtproj456.supabase.co',
    targetServiceKey: 'tgt_key_2'
  };
  const vault = await migCtx.rhEncryptMigrationVault(sampleCfg, 'rahasia99');
  const token = migCtx.rhEncodeVaultToken(vault);
  assert.match(token, /^REHOLZ_VAULT_V1:/);
  const decodedVault = migCtx.rhDecodeVaultToken(token);
  const decrypted = await migCtx.rhDecryptMigrationVault(decodedVault, 'rahasia99');
  assert.equal(decrypted.sourceRef, 'srcproj123');
  assert.equal(decrypted.targetRef, 'tgtproj456');

  const nbWithVault = JSON.parse(migCtx.rhBuildColabMigrationNotebook({ encryptedVault: vault }));
  const cell2Src = nbWithVault.cells[2].source.join('');
  assert.match(cell2Src, new RegExp(`EMBEDDED_VAULT_TOKEN = "${token.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}"`));
  assert.match(cell2Src, /if embedded:/);
  assert.doesNotMatch(cell2Src, /getpass\.getpass\("Tempel Token Konfigurasi/);

  // 2. Static GitHub Colab notebook & generated empty notebook match safe input() + validation guards
  const staticNb = JSON.parse(
    fs.readFileSync(path.join(ROOT, 'colab/ReHolz_Full_Supabase_Migration.ipynb'), 'utf8')
  );
  const emptyGeneratedNb = JSON.parse(migCtx.rhBuildColabMigrationNotebook({}));
  assert.deepEqual(staticNb, emptyGeneratedNb);
  const staticCell2 = staticNb.cells[2].source.join('');
  assert.match(staticCell2, /token = input\("Tempel Token Konfigurasi \(REHOLZ_VAULT_V1:\.\.\.\): "\)\.strip\(\)/);
  assert.match(staticCell2, /Format Token Konfigurasi tidak valid \(jangan masukkan password pada kolom Token\)/);
  assert.match(staticNb.cells[3].source.join(''), /SRC_POOLER_URI/);
  assert.match(staticNb.cells[4].source.join(''), /has_target = bool\(tgt_url and tgt_key\)/);
  assert.match(staticNb.cells[5].source.join(''), /PAT Supabase kosong/);

  // 3. Apps Script embeds encrypted JSON directly (no token needed) & uses valid table names
  const gsVault = await migCtx.rhEncryptGsVault(sampleCfg, 'rahasia99');
  const decryptedGs = await migCtx.rhDecryptGsVault(gsVault, 'rahasia99');
  assert.equal(decryptedGs.sourceServiceKey, 'srv_key_1');
  const gsCode = migCtx.rhBuildAppsScriptBackupCode({ encryptedGsVault: gsVault });
  assert.match(gsCode, /var ENCRYPTED_CONFIG_JSON = "/);
  assert.match(gsCode, /'hr_reimbursement_requests'/);
  assert.match(gsCode, /'activity_log'/);
  assert.match(gsCode, /REHOLZ_CONFIG_PASSWORD/);
  assert.equal(gsCode.includes('REHOLZ_VAULT_V1'), false);

  // 4. UI makes password-only .ipynb download primary, provides explicit token modal for GitHub Colab, and has execCommand clipboard fallback
  assert.match(indexHtml, /id="rkMigDownloadColabBtn">Unduh Colab \(\.ipynb · Cukup Password\)<\/button>/);
  assert.match(indexHtml, /id="rkMigOpenColabBtn">Buka Colab GitHub \(Pakai Token\)<\/button>/);
  assert.match(indexHtml, /function openColabTokenModal\(token,\s*copiedOk,\s*targetColabUrl\)/);
  assert.match(indexHtml, /id="rkMigTokenInput"/);
  assert.match(indexHtml, /document\.execCommand\('copy'\)/);
});

test('Incentive PDF slip displays piket/extra-transport unit rate & qty, 2-Dec date format, and locked 9.13pt auto-fit keterangan', () => {
  const incCtx = loadSlice(
    'function rhComputeIncentiveRowTotals(',
    'function rhComputeIncentiveBkkBreakdown('
  );
  const dateCtx = loadSlice(
    'function rhFormatDateDmy(',
    'window.rhFormatSlipShortDate = rhFormatSlipShortDate;'
  );
  const fitCtx = loadSlice(
    'function rhMeasureSlipTextPt(',
    'function incentiveEmployeePrintPages(',
    { escH: (s) => String(s ?? '') }
  );

  // 1. Piket & Ekstra Transport always compute unit rate and qty cleanly
  const row = {
    job_code: 'PM',
    picket_amount: 45000,
    extra_transport_amount: 100000,
    extra_transport_dates: ['2025-12-02', '2025-12-10']
  };
  const totals = incCtx.rhComputeIncentiveRowTotals(row, {
    piket_hourly_rate: 15000,
    extra_transport_pm_pasuruan: 50000
  });
  assert.equal(totals.picket, 45000);
  assert.equal(totals.picketHours, 3);
  assert.equal(totals.picketRate, 15000);
  assert.equal(totals.extraTransport, 100000);
  assert.equal(totals.extraTransportDays, 2);
  assert.equal(totals.extraTransportRate, 50000);

  // Also derives rate cleanly when only amount and count/days exist
  const derivedTotals = incCtx.rhComputeIncentiveRowTotals({
    job_code: 'PM',
    picket_amount: 60000,
    picket_hours: 4,
    extra_transport_amount: 75000,
    extra_transport_days: 3
  }, { piket_hourly_rate: 0 });
  assert.equal(derivedTotals.picketRate, 15000);
  assert.equal(derivedTotals.extraTransportDays, 3);
  assert.equal(derivedTotals.extraTransportRate, 25000);

  // 2. "2-Dec" short date format strictly for slip Keterangan while rhFormatDateDmy stays dd-mm-yyyy
  assert.equal(dateCtx.rhFormatSlipShortDate('2025-12-02'), '2-Dec');
  assert.equal(dateCtx.rhFormatSlipShortDate('2026-01-15'), '15-Jan');
  assert.equal(dateCtx.rhFormatDateDmy('2025-12-02'), '02-12-2025');

  // 3. Auto-fit layout prioritizes standard 7.186pt when text fits, shrinks/wraps on long date lists inside 9.13pt
  const shortFit = fitCtx.rhFitSlipNoteLayout('2-Dec, 5-Dec');
  assert.equal(shortFit.fontPt, 7.186);
  assert.equal(shortFit.nowrap, true);
  assert.equal(shortFit.lines, 1);

  const medFit = fitCtx.rhFitSlipNoteLayout('2-Dec, 3-Dec, 4-Dec, 5-Dec, 6-Dec, 7-Dec, 8-Dec, 9-Dec');
  assert.ok(medFit.fontPt < 7.186 && medFit.fontPt >= 3.5);

  const manyDates = Array.from({ length: 22 }, (_, i) => `${i + 1}-Dec`).join(', ');
  const longFit = fitCtx.rhFitSlipNoteLayout(manyDates);
  assert.ok(longFit.fontPt <= 4.35);
  assert.equal(longFit.nowrap, false);
  assert.ok(longFit.lines >= 2 && longFit.lines <= 4);

  // 4. Print HTML & CSS lock 9.13pt row height and wire .rk-ket-fit & rate/qty on Piket + Ekstra Transport
  assert.match(indexHtml, /\.rk-incentive-exact-table td\s*\{[^\n]*height:9\.13pt!important;\s*min-height:9\.13pt!important;\s*max-height:9\.13pt!important;[^\n]*overflow:hidden!important/);
  assert.match(indexHtml, /\.rk-ket-fit\s*\{[^\n]*max-height:9\.0pt!important;\s*overflow:hidden!important/);
  assert.match(indexHtml, /rowHtml\('- Uang piket',\s*picketRate,\s*picketHours,\s*picketAmount,\s*incentiveFitKeteranganTag\(picketDetailDates\)/);
  assert.match(indexHtml, /rowHtml\('- Subsidi ekstra transport',\s*extraRate,\s*extraDays,\s*extraAmount,\s*incentiveFitKeteranganTag\(extraDetailDates\)/);
  assert.match(indexHtml, /incentiveFitKeteranganTag\(note\)|incentiveFitKeteranganTag\(picketDetailDates\)/);
});

test('Colab modern PG compatibility & mirror-sync populated target DB/Storage work across notebook and server.js', () => {
  const staticNb = JSON.parse(
    fs.readFileSync(path.join(ROOT, 'colab/ReHolz_Full_Supabase_Migration.ipynb'), 'utf8')
  );
  const serverJs = fs.readFileSync(path.join(ROOT, 'server.js'), 'utf8');

  // 1. Modern PGDG keyring (no apt-key), dynamic PG version resolution, --schema=public & populated target wipe
  const cell1 = staticNb.cells[1].source.join('');
  const cell3 = staticNb.cells[3].source.join('');
  const cell4 = staticNb.cells[4].source.join('');
  const cell5 = staticNb.cells[5].source.join('');

  assert.equal(cell1.includes('apt-key'), false);
  assert.match(cell1, /postgresql-archive-keyring\.gpg/);
  assert.equal(cell3.includes('apt-key'), false);
  assert.match(cell3, /resolve_pg_bin\(\)/);
  assert.match(cell3, /--schema=public/);
  assert.match(cell4, /DEFAULT_BUCKETS = \["absensi-foto","fotoreholz","evidence","allowance-attachments","timeoff-attachments","profile-photos","employee-documents"\]/);
  assert.match(cell4, /usang dihapus/);
  assert.match(cell5, /resolve_pg_bin\(\)/);
  assert.match(cell5, /deptype = 'e'/);
  assert.match(cell5, /--schema=public --no-owner --no-privileges --disable-triggers/);
  assert.match(cell5, /--no-verify-jwt=false/);

  // 2. Server mirror-sync supports populated Target deletion (children->parents) & upsert (parents->children) + UI sync button
  assert.match(serverJs, /function extractOpenApiSchemaMeta\(/);
  assert.match(serverJs, /function sortTablesByFkOrder\(/);
  assert.match(serverJs, /function buildRowPkKey\(/);
  assert.match(serverJs, /rowsDeleted/);
  assert.match(serverJs, /filesDeleted/);
  assert.match(serverJs, /Target Terisi \(Siap Mirror-Sync\)/);
  assert.match(indexHtml, /id="rkMigSyncNowBtn"/);
});

test('Time Off private bucket timeoff-attachments, upload/signed-url API, and list query optimizations hold', () => {
  const sqlTimeOff = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261212_timeoff_bucket_and_performance.sql'),
    'utf8'
  );
  const edgeApi = fs.readFileSync(
    path.join(ROOT, 'database/Schema/edge_functions/functions/api/index.ts'),
    'utf8'
  );
  const edgeApiCli = fs.readFileSync(
    path.join(ROOT, 'database/Schema/logs/supabase_cli_workspace/supabase/functions/api/index.ts'),
    'utf8'
  );
  assert.equal(edgeApi, edgeApiCli);

  // 1. SQL migration defines private timeoff-attachments bucket, auth RPCs, indexes, and __INLINE__ list marker
  assert.match(sqlTimeOff, /INSERT INTO storage\.buckets[\s\S]{0,200}'timeoff-attachments'[\s\S]{0,120}false/);
  assert.match(sqlTimeOff, /CREATE TABLE IF NOT EXISTS public\.hr_timeoff_attachment_uploads/);
  assert.match(sqlTimeOff, /CREATE OR REPLACE FUNCTION public\.authorize_timeoff_attachment_upload/);
  assert.match(sqlTimeOff, /CREATE OR REPLACE FUNCTION public\.confirm_timeoff_attachment_upload/);
  assert.match(sqlTimeOff, /CREATE OR REPLACE FUNCTION public\.authorize_timeoff_attachment_access/);
  assert.match(sqlTimeOff, /CREATE OR REPLACE FUNCTION public\.hr_get_timeoff_attachment/);
  assert.match(sqlTimeOff, /CREATE OR REPLACE FUNCTION public\.rh_timeoff_list_doc_ref/);
  assert.match(sqlTimeOff, /'__INLINE__'/);
  assert.match(sqlTimeOff, /idx_pengajuan_cuti_dates_ts/);
  assert.match(sqlTimeOff, /idx_pengajuan_cuti_upper_emp_ts/);

  // SARGable hr_get_leave_list_v2: no EXTRACT(YEAR FROM COALESCE(...))
  const leaveListMatch = sqlTimeOff.match(/CREATE OR REPLACE FUNCTION public\.hr_get_leave_list_v2[\s\S]*?\$\$;/);
  assert.ok(leaveListMatch);
  assert.equal(/EXTRACT\(YEAR FROM/i.test(leaveListMatch[0]), false);
  assert.match(leaveListMatch[0], /v_year_start/);
  assert.match(leaveListMatch[0], /rh_timeoff_list_doc_ref\(p\.dokumen_path\)/);

  // 2. Edge Function & frontend support uploadTimeOffAttachment, getTimeOffAttachmentSignedUrl, compression & lazy __INLINE__
  assert.match(edgeApi, /async function uploadTimeOffAttachment\(/);
  assert.match(edgeApi, /async function getTimeOffAttachmentSignedUrl\(/);
  assert.match(edgeApi, /\.from\('timeoff-attachments'\)/);
  assert.match(indexHtml, /function timeOffAttachmentStoragePath\(/);
  assert.match(indexHtml, /async function rhPrepareAndUploadTimeOffAttachment\(/);
  assert.match(indexHtml, /async function rhResolveTimeOffAttachmentSource\(/);
  assert.match(indexHtml, /function rhCompressTimeOffImageDataUrl\(/);
  assert.match(indexHtml, /hrGetTimeOffAttachment/);
});

test('Private profile-photos & employee-documents buckets, legacy backfill, signed URL batching, and non-blocking HTML boot hold', () => {
  const sql20261213 = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261213_profile_photos_and_employee_docs_buckets.sql'),
    'utf8'
  );
  const edgeApi = fs.readFileSync(
    path.join(ROOT, 'database/Schema/edge_functions/functions/api/index.ts'),
    'utf8'
  );
  const edgeApiCli = fs.readFileSync(
    path.join(ROOT, 'database/Schema/logs/supabase_cli_workspace/supabase/functions/api/index.ts'),
    'utf8'
  );
  assert.equal(edgeApi, edgeApiCli);

  // 1. SQL migration defines both private buckets (public = false), audit tables, auth RPCs, backward-compatible RPCs, and backfill helpers
  assert.match(sql20261213, /'profile-photos',\s*'profile-photos',\s*false,\s*5242880/i);
  assert.match(sql20261213, /'employee-documents',\s*'employee-documents',\s*false,\s*10485760/i);
  assert.match(sql20261213, /ALTER TABLE public\.employee_documents[\s\S]{0,120}ADD COLUMN IF NOT EXISTS storage_path text/i);
  assert.match(sql20261213, /CREATE TABLE IF NOT EXISTS public\.hr_profile_photo_uploads/i);
  assert.match(sql20261213, /CREATE TABLE IF NOT EXISTS public\.hr_employee_document_uploads/i);
  [
    'authorize_profile_photo_upload',
    'confirm_profile_photo_upload',
    'authorize_profile_photo_access',
    'authorize_profile_photo_access_batch',
    'authorize_employee_document_upload',
    'confirm_employee_document_upload',
    'authorize_employee_document_access',
    'save_my_face',
    'hr_save_face_reference',
    'hr_list_employee_docs',
    'hr_save_employee_doc',
    'hr_get_employee_doc',
    'hr_delete_employee_doc',
    'rh_admin_list_legacy_base64_blobs',
    'rh_admin_mark_blob_migrated'
  ].forEach((fnName) => {
    assert.ok(sql20261213.includes(`public.${fnName}`), `Missing SQL RPC ${fnName}`);
  });

  // Legacy Base64 compatibility remains intact in save_my_face, hr_save_face_reference, hr_save_employee_doc, hr_get_employee_doc
  assert.match(sql20261213, /\^\(profile-photos\|fotoreholz\)\//);
  assert.match(sql20261213, /ELSIF length\(v_photo\) <= 1000000 AND v_photo ~\* '\^data:image\/\(jpeg\|jpg\|png\|webp\);base64,'/);
  assert.match(sql20261213, /ELSE v_d\.file_data END/);

  // 2. Edge Function api registers & implements all handlers safely
  [
    'uploadProfilePhoto',
    'getProfilePhotoSignedUrl',
    'getProfilePhotoSignedUrls',
    'uploadEmployeeDocument',
    'getEmployeeDocumentSignedUrl',
    'deleteEmployeeDocument',
    'migrateLegacyBlobsToBuckets'
  ].forEach((handlerName) => {
    assert.match(edgeApi, new RegExp(`\\b${handlerName}\\b`));
    assert.match(edgeApi, new RegExp(`async function ${handlerName}\\(`));
  });
  assert.match(edgeApi, /\.from\('profile-photos'\)/);
  assert.match(edgeApi, /\.from\('employee-documents'\)/);
  assert.match(edgeApi, /\.from\('timeoff-attachments'\)/);

  // 3. Frontend removes blocking face-api.js parse tag, keeps on-demand loadFaceApiScript, prewarms only self on boot, and wires signed URL batching + uploads
  assert.equal(
    /<script\s+src="https:\/\/cdn\.jsdelivr\.net\/npm\/@vladmandic\/face-api@1\.7\.12\/dist\/face-api\.js"><\/script>/i.test(indexHtml),
    false,
    'Synchronous face-api.js script tag should be removed so initial HTML parse is non-blocking'
  );
  assert.match(indexHtml, /function loadFaceApiScript\(\)/);
  assert.match(indexHtml, /function rhExtractProfilePhotoStoragePath\(/);
  assert.match(indexHtml, /async function rhResolveProfilePhotoUrls\(/);
  assert.match(indexHtml, /async function rhHydrateProfilePhotoRows\(/);
  assert.match(indexHtml, /async function rhPrepareAndUploadProfilePhoto\(/);
  assert.match(indexHtml, /var bootPhotoRows = \(!options\.force && directoryRole\)/);
  assert.match(indexHtml, /fn === 'hrSaveEmployeeDoc'/);
  assert.match(indexHtml, /fn === 'hrGetEmployeeDoc'/);
  assert.match(indexHtml, /fn === 'hrDeleteEmployeeDoc'/);
  assert.match(indexHtml, /fn === 'migrateLegacyBlobsToBuckets'/);
});

test('Incentive PDF slip shows Subsidi ekstra transport rate only for eligible staff (PM non-Pasuruan & not excluded), matching Area', () => {
  const incCtx = loadSlice(
    'function rhComputeIncentiveRowTotals(',
    'function rhComputeIncentiveBkkBreakdown('
  );
  const formulaCfg = {
    extra_transport_pm_pasuruan: 50000,
    outside_rates: {
      'AREA 1': { PM: 100000, ST: 0 }
    }
  };

  // 1. PM Surabaya with 0 Pasuruan visits: eligible -> rate 50,000 shown (0 days, 0 total), just like Area
  const pmSbyZero = incCtx.rhComputeIncentiveRowTotals({
    job_code: 'PM',
    branch: 'SURABAYA',
    extra_transport_amount: 0
  }, formulaCfg);
  assert.equal(pmSbyZero.extraTransportEligible, true);
  assert.equal(pmSbyZero.extraTransportRate, 50000);
  assert.equal(pmSbyZero.extraTransportDays, 0);
  assert.equal(pmSbyZero.extraTransport, 0);

  // 2. PM Surabaya with 2 Pasuruan visits: eligible -> rate 50,000, 2 days, 100,000
  const pmSbyVisit = incCtx.rhComputeIncentiveRowTotals({
    job_code: 'PM',
    home_branch: 'Surabaya',
    extra_transport_amount: 100000,
    extra_transport_dates: ['2026-12-02', '2026-12-10']
  }, formulaCfg);
  assert.equal(pmSbyVisit.extraTransportEligible, true);
  assert.equal(pmSbyVisit.extraTransportRate, 50000);
  assert.equal(pmSbyVisit.extraTransportDays, 2);
  assert.equal(pmSbyVisit.extraTransport, 100000);

  // 3. PM home base Pasuruan: NOT eligible -> rate 0, days 0, total 0 (no 50,000 rate shown)
  const pmPasuruan = incCtx.rhComputeIncentiveRowTotals({
    job_code: 'PM',
    branch: 'PASURUAN',
    extra_transport_amount: 0,
    details: [{ date: '2026-12-03', pasuruan_visit: true }]
  }, formulaCfg);
  assert.equal(pmPasuruan.extraTransportEligible, false);
  assert.equal(pmPasuruan.extraTransportRate, 0);
  assert.equal(pmPasuruan.extraTransportDays, 0);
  assert.equal(pmPasuruan.extraTransport, 0);

  // 4. Non-PM (e.g. ST / SM / OB): NOT eligible even with pasuruan_visit detail -> rate 0, days 0
  ['ST', 'SM', 'OB', 'WFA'].forEach((jobCode) => {
    const res = incCtx.rhComputeIncentiveRowTotals({
      job_code: jobCode,
      branch: 'SURABAYA',
      extra_transport_amount: 0,
      details: [{ date: '2026-12-04', pasuruan_visit: true }]
    }, formulaCfg);
    assert.equal(res.extraTransportEligible, false, `${jobCode} must not be eligible`);
    assert.equal(res.extraTransportRate, 0, `${jobCode} extraTransportRate must be 0`);
    assert.equal(res.extraTransportDays, 0, `${jobCode} extraTransportDays must be 0`);
  });

  // 5. Excluded PM Surabaya -> NOT eligible -> rate 0, days 0
  const pmExcluded = incCtx.rhComputeIncentiveRowTotals({
    job_code: 'PM',
    branch: 'SURABAYA',
    excluded_components: ['EXTRA_TRANSPORT'],
    extra_transport_amount: 100000,
    extra_transport_dates: ['2026-12-02']
  }, formulaCfg);
  assert.equal(pmExcluded.extraTransportEligible, false);
  assert.equal(pmExcluded.extraTransportRate, 0);
  assert.equal(pmExcluded.extraTransportDays, 0);
  assert.equal(pmExcluded.extraTransport, 0);

  // 6. Rendered print HTML matches Area behavior: PM Surabaya shows 50,000; ST & PM Pasuruan show 0
  const slipCtx = loadSlice(
    'function rhFormatDateDmy(',
    'window.rhFormatSlipShortDate = rhFormatSlipShortDate;'
  );
  const printSlice = loadSlice(
    '  function incentiveFitSlipNoteLayout(',
    '  var INCENTIVE_EXCLUSION_COMPONENTS =',
    {
      window: {
        rhComputeIncentiveRowTotals: incCtx.rhComputeIncentiveRowTotals,
        rhFormatSlipShortDate: slipCtx.rhFormatSlipShortDate,
        rhFormatPeriodRangeDmy: () => '21-11-2026 - 20-12-2026',
        rhNormalizeAreaDisplay: (a) => String(a || '')
      },
      incentiveUI: { formula: formulaCfg },
      INCENTIVE_DEFAULTS: formulaCfg,
      incentiveLogoHtml: () => '',
      incentiveSignatureNameTag: (n) => String(n || ''),
      incentiveLedgerLongDate: () => '21 Desember 2026',
      incentiveLedgerNextDate: () => '2026-12-21',
      escH: (s) => String(s ?? ''),
      rhFormatSlipShortDate: slipCtx.rhFormatSlipShortDate,
      rhFormatPeriodRangeDmy: () => '21-11-2026 - 20-12-2026',
      rhMeasureSlipTextPt: () => 20,
      rhSlipWrappedLinesCount: () => 1
    }
  );
  const period = { from: '2026-11-21', to: '2026-12-20' };
  const pmHtml = printSlice.incentiveEmployeePrintPages({ nama: 'Budi', employee_id: 'RH01', job_code: 'PM', branch: 'SURABAYA', extra_transport_amount: 0 }, period, formulaCfg, {}).slip;
  const stHtml = printSlice.incentiveEmployeePrintPages({ nama: 'Ani', employee_id: 'RH02', job_code: 'ST', branch: 'SURABAYA', extra_transport_amount: 0, details: [{ date: '2026-12-02', pasuruan_visit: true }] }, period, formulaCfg, {}).slip;
  const pasHtml = printSlice.incentiveEmployeePrintPages({ nama: 'Cici', employee_id: 'RH03', job_code: 'PM', branch: 'PASURUAN', extra_transport_amount: 0, details: [{ date: '2026-12-02', pasuruan_visit: true }] }, period, formulaCfg, {}).slip;

  assert.match(pmHtml, /<tr class=""><td>- Subsidi ekstra transport<\/td><td class="num">50,000<\/td><td class="num">0<\/td><td class="num">0<\/td><td><\/td><\/tr>/);
  assert.match(stHtml, /<tr class=""><td>- Subsidi ekstra transport<\/td><td class="num">0<\/td><td class="num">0<\/td><td class="num">0<\/td><td><\/td><\/tr>/);
  assert.match(pasHtml, /<tr class=""><td>- Subsidi ekstra transport<\/td><td class="num">0<\/td><td class="num">0<\/td><td class="num">0<\/td><td><\/td><\/tr>/);
});

test('All Checkpoint MO & CI form fields display (*) and enforce required validation in frontend & SQL', () => {
  const cpScreenMatch = indexHtml.match(/<section id="s-checkpoint"[\s\S]*?<\/section>/);
  assert.ok(cpScreenMatch, 'Missing #s-checkpoint screen');
  const cpHtml = cpScreenMatch[0];

  [
    /for="cpStartFrom">Start dari <b style="color:#B42318">\*<\/b>/,
    /for="cpArrivedCoord">Tiba di <b style="color:#B42318">\*<\/b>/,
    /for="cpTransportMode">Mode Transport <b style="color:#B42318">\*<\/b>/,
    /for="cpRemarks">Remarks <b style="color:#B42318">\*<\/b>/,
    /for="cpRemarksText">Remarks <b style="color:#B42318">\*<\/b>/,
    /for="cpNote">Note <b style="color:#B42318">\*<\/b>/,
    /for="cpFirma">Firma <b style="color:#B42318">\*<\/b>/,
    /for="cpPicClient">PIC Client <b style="color:#B42318">\*<\/b>/,
    /for="cpPhone">No\. Telepon <b style="color:#B42318">\*<\/b>/
  ].forEach((re) => {
    assert.match(cpHtml, re);
  });

  const ctx = loadSlice('var RH_STANDARD_AREAS = [', 'function rhUpdateManageSelection(');
  const validMo = {
    checkpointType: 'MO',
    startFrom: 'Kantor Pusat',
    arrivedCoord: '-7.250000, 112.740000',
    lat: -7.25,
    lon: 112.74,
    transportMode: 'Mobil',
    remarks: 'Follow Up',
    note: 'Diskusi penawaran proyek A',
    companyFirm: 'PT Maju Jaya',
    picClient: 'Bapak Andi',
    phone: '08123456789'
  };
  assert.equal(ctx.rhValidateCheckpointSubmission(validMo).ok, true);

  [
    ['startFrom', ''],
    ['arrivedCoord', ''],
    ['transportMode', ''],
    ['remarks', 'Pilih'],
    ['note', ''],
    ['companyFirm', ''],
    ['picClient', ''],
    ['phone', ''],
    ['phone', 'abc']
  ].forEach(([key, val]) => {
    const res = ctx.rhValidateCheckpointSubmission({ ...validMo, [key]: val });
    assert.equal(res.ok, false, `Expected MO validation failure when ${key}=${JSON.stringify(val)}`);
  });

  const validCi = {
    checkpointType: 'CI',
    startFrom: 'Kantor Surabaya',
    arrivedCoord: '-7.640000, 112.900000',
    lat: -7.64,
    lon: 112.9,
    remarks: 'Pemasangan panel lantai 2'
  };
  assert.equal(ctx.rhValidateCheckpointSubmission(validCi).ok, true);
  assert.equal(ctx.rhValidateCheckpointSubmission({ ...validCi, remarks: '' }).ok, false);

  const sql20261214 = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261214_require_all_checkpoint_fields.sql'),
    'utf8'
  );
  assert.match(sql20261214, /Kolom Note wajib diisi/);
  assert.match(sql20261214, /Kolom Firma wajib diisi/);
  assert.match(sql20261214, /Kolom PIC Client wajib diisi/);
  assert.match(sql20261214, /Kolom No\. Telepon wajib diisi/);
});

test('Area Sekitar keeps H code and office allowances while acting as flexible field hours (Ontime, never Late)', () => {
  const ctx = loadSlice('var RH_STANDARD_AREAS = [', 'function rhUpdateManageSelection(');

  // 1. Direct Area Sekitar Clock In with stale backend punctuality_status='LATE' resolves to Ket='Ontime' & code='H'
  const sekitarSummaryRow = {
    employee_id: 'RH010',
    full_name: 'Rina',
    job_code: 'ST',
    date: '2026-12-10',
    check_in: '09:42',
    check_out: '17:10',
    attendance_code: 'H',
    area: 'Area Sekitar',
    outside_location: false,
    punctuality_status: 'LATE'
  };
  assert.equal(ctx.rhResolveStandardAttendanceCode(sekitarSummaryRow, true, true), 'H');
  assert.equal(ctx.rhIsFlexibleFieldAttendance(sekitarSummaryRow), true);
  assert.equal(ctx.rhResolveAttendanceSummaryKet(sekitarSummaryRow, true), 'Ontime');

  // Legacy catatan marker [[RHAREA=SBY]] without explicit area column also resolves as flexible Area Sekitar
  const markerSekitarRow = {
    employee_id: 'RH011',
    full_name: 'Bima',
    date: '2026-12-10',
    check_in: '09:15',
    check_out: '17:05',
    catatan: 'Visit proyek terdekat [[RHAREA=SBY]]',
    punctuality_status: 'LATE'
  };
  assert.equal(ctx.rhIsFlexibleFieldAttendance(markerSekitarRow), true);
  assert.equal(ctx.rhResolveAttendanceSummaryKet(markerSekitarRow, true), 'Ontime');

  // Missing Clock In must remain '-' even for Area Sekitar
  assert.equal(ctx.rhResolveAttendanceSummaryKet({ ...sekitarSummaryRow, check_in: '' }, false), '-');

  // Clock In late at Kantor + Clock Out at Area Sekitar must still count as Late
  const officeInSekitarOut = {
    employee_id: 'RH012',
    full_name: 'Dian',
    date: '2026-12-10',
    check_in: '09:20',
    check_out: '17:05',
    attendance_code: 'H',
    clock_in_area: 'Kantor',
    clock_out_area: 'Area Sekitar',
    area: 'Area Sekitar',
    punctuality_status: 'Late'
  };
  assert.equal(ctx.rhIsFlexibleFieldAttendance(officeInSekitarOut), false);
  assert.equal(ctx.rhResolveAttendanceSummaryKet(officeInSekitarOut, true), 'Late');

  // Piket at Area Sekitar does not bypass regular Piket rules
  assert.equal(
    ctx.rhIsFlexibleFieldAttendance({
      attendance_mode: 'PIKET',
      attendance_code: 'P',
      area: 'Area Sekitar',
      check_in: '09:30'
    }),
    false
  );

  // 2. Enrichment copies Area Sekitar & fixes stale punctuality_status even when both ranks are H (0 === 0)
  const enriched = ctx.rhEnrichAttendanceSummaryRows(
    [
      {
        employee_id: 'RH010',
        full_name: 'Rina',
        date: '2026-12-10',
        check_in: '09:42',
        check_out: '17:10',
        attendance_code: 'H',
        punctuality_status: 'Late'
      }
    ],
    [
      {
        employee_id: 'RH010',
        employee_name: 'Rina',
        date: '2026-12-10',
        type: 'MASUK',
        area: 'Area Sekitar',
        outside_location: false,
        catatan: '[[RHAREA=SBY]]',
        status_approval: 'DISETUJUI'
      }
    ]
  );
  assert.equal(enriched[0].area, 'Area Sekitar');
  assert.equal(enriched[0].clock_in_area, 'Area Sekitar');
  assert.equal(enriched[0].punctuality_status, 'Ontime');

  // 3. Excel workbook Sheet 1 exports Ket = 'Ontime', Kode = 'H', Area = 'Area Sekitar'
  const wb = ctx.rhBuildSynchronizedAttendanceWorkbook([sekitarSummaryRow], {});
  assert.equal(wb[0].rows[1][11], 'H');
  assert.equal(wb[0].rows[1][16], 'Ontime');
  assert.equal(wb[0].rows[1][18], 'Area Sekitar');

  // 4. Attendance Monitoring counts Area Sekitar Clock-In as Ontime (late=0, earlyOut=0) even with outside_location=false
  const metrics = ctx.rhComputeAttendanceMonitorMetrics(
    {},
    [
      {
        employee_id: 'RH010',
        date: '2026-12-10',
        type: 'MASUK',
        area: 'Area Sekitar',
        outside_location: false,
        punctuality_status: 'LATE',
        status_approval: 'DISETUJUI'
      },
      {
        employee_id: 'RH010',
        date: '2026-12-10',
        type: 'PULANG',
        area: 'Area Sekitar',
        outside_location: false,
        is_early_clock_out: true,
        status_approval: 'DISETUJUI'
      }
    ],
    '2026-12-10'
  );
  assert.equal(metrics.ontime, 1);
  assert.equal(metrics.late, 0);
  assert.equal(metrics.earlyOut, 0);

  // 5. Audit reason never emits late-meal penalty message for Area Sekitar & SQL migration covers trigger, backfill, summary, monitoring, and incentive RPC
  const reason = ctx.rhFormatAuditReason(
    {
      date: '2026-12-10',
      attendance_code: 'H',
      area: 'Area Sekitar',
      punctuality_status: 'LATE',
      meal_amount: 0
    },
    { job_code: 'ST' },
    {}
  );
  assert.equal(/Terlambat: uang makan tidak dihitung/i.test(reason), false);

  const sql20261215 = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261215_area_sekitar_flexible_punctuality.sql'),
    'utf8'
  );
  assert.match(sql20261215, /CREATE OR REPLACE FUNCTION public\.attendance_capture_schedule_snapshot\(/);
  assert.match(sql20261215, /CREATE OR REPLACE FUNCTION public\.hr_get_attendance_summary\(/);
  assert.match(sql20261215, /CREATE OR REPLACE FUNCTION public\.hr_get_attendance_monitoring\(/);
  assert.match(sql20261215, /CREATE OR REPLACE FUNCTION public\.hris_incentive_calculate\(/);
  assert.match(sql20261215, /UPDATE public\.absensi a[\s\S]{0,280}punctuality_status\s*=\s*'ON_TIME'/i);
  assert.match(sql20261215, /'Area Sekitar'/);
  assert.match(sql20261215, /effective_punctuality_status/);
});

test('Spaced employee IDs save profile photos, log FACE ID successes and failures, detect on scaled canvas, and keep UI clean', () => {
  const sql20261216 = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261216_fix_profile_photo_spaces_and_activity_logging.sql'),
    'utf8'
  );
  const edgeApi = fs.readFileSync(
    path.join(ROOT, 'database/Schema/edge_functions/functions/api/index.ts'),
    'utf8'
  );
  const edgeApiCli = fs.readFileSync(
    path.join(ROOT, 'database/Schema/logs/supabase_cli_workspace/supabase/functions/api/index.ts'),
    'utf8'
  );
  assert.equal(edgeApi, edgeApiCli);

  // 1. SQL 20261216 drops [^\s] blocker, allows spaces in profile-photos & employee-documents paths, and logs FACE ID success
  const sql20261216NoComments = sql20261216.replace(/--[^\n]*/g, '');
  assert.equal(sql20261216NoComments.includes('[^\\s]+$'), false);
  assert.match(sql20261216, /CREATE OR REPLACE FUNCTION public\.save_my_face\(/);
  assert.match(sql20261216, /CREATE OR REPLACE FUNCTION public\.hr_save_face_reference\(/);
  assert.match(sql20261216, /CREATE OR REPLACE FUNCTION public\.hr_save_employee_doc\(/);
  assert.match(sql20261216, /CREATE OR REPLACE FUNCTION public\.reset_face_registration\(/);
  assert.match(sql20261216, /\^\(profile-photos\|fotoreholz\)\/\[\^\\r\\n\\t\]\+\$/);
  assert.match(sql20261216, /\^employee-documents\/\[\^\\r\\n\\t\]\+\$/);
  assert.match(sql20261216, /'UPDATE_PROFILE_PHOTO',\s*'FACE ID'/);
  assert.match(sql20261216, /'UPDATE_FACE_REFERENCE',\s*'FACE ID'/);
  assert.match(sql20261216, /'RESET_FACE_ID',\s*'FACE ID'/);
  assert.match(sql20261216, /20261216_fix_profile_photo_spaces_and_activity_logging/);

  // 2. Edge Function logs uploadProfilePhoto failures to activity_log and normalizes decoded signed URL paths
  const uploadFnMatch = edgeApi.match(/async function uploadProfilePhoto\([\s\S]*?^async function getProfilePhotoSignedUrl\(/m);
  assert.ok(uploadFnMatch);
  assert.match(uploadFnMatch[0], /p_action:\s*'PROFILE_PHOTO_UPLOAD_FAILED'/);
  assert.match(uploadFnMatch[0], /p_module:\s*'FACE ID'/);
  assert.match(uploadFnMatch[0], /p_status:\s*'FAILED'/);
  assert.match(edgeApi, /byObjectPath\[decodeURIComponent\(rawKey\)\]\s*=\s*urlVal/);

  // 3. Frontend extracts spaced storage paths & signed URLs accurately, uses scaled canvas detection, logs failures, and strips intrusive guides
  const photoCtx = loadSlice('function rhExtractProfilePhotoStoragePath(', 'async function rhResolveProfilePhotoUrls(');
  assert.equal(
    photoCtx.rhExtractProfilePhotoStoragePath('profile-photos/ST 261201/abc-123'),
    'profile-photos/ST 261201/abc-123'
  );
  assert.equal(
    photoCtx.rhExtractProfilePhotoStoragePath('https://qfnlnaaamgbdfpapalvc.supabase.co/storage/v1/object/sign/profile-photos/ST%20261201/abc-123?token=xyz'),
    'profile-photos/ST 261201/abc-123'
  );

  const selfUploadSlice = indexHtml.slice(
    indexHtml.indexOf('async function changeProfileFaceByUpload('),
    indexHtml.indexOf('var RH_MANAGED_PHOTO_TARGET =')
  );
  assert.match(selfUploadSlice, /detCanvas/);
  assert.match(selfUploadSlice, /faceapi\.detectSingleFace\(detCanvas/);
  assert.match(selfUploadSlice, /rhLogActivity\('FAILED',\s*'FACE ID'/);

  const mgrUploadSlice = indexHtml.slice(
    indexHtml.indexOf('async function faceMgrHandleUpload('),
    indexHtml.indexOf('window.faceMgrPickPhoto =')
  );
  assert.match(mgrUploadSlice, /image\\\/\(jpeg\|jpg\|png\|webp\)/);
  assert.match(mgrUploadSlice, /8\s*\*\s*1024\s*\*\s*1024/);
  assert.match(mgrUploadSlice, /detCanvas/);
  assert.match(mgrUploadSlice, /rhLogActivity\('FAILED',\s*'FACE ID'/);

  const managedSlice = indexHtml.slice(
    indexHtml.indexOf('async function saveManagedEmployeePhoto('),
    indexHtml.indexOf('window.pickManagedEmployeePhoto =')
  );
  assert.match(managedSlice, /detCanvas/);
  assert.match(managedSlice, /faceapi\.detectAllFaces\(detCanvas/);
  assert.match(managedSlice, /rhLogActivity\('FAILED',\s*'FACE ID'/);

  const selfCamSlice = indexHtml.slice(
    indexHtml.indexOf('async function saveSelfFace('),
    indexHtml.indexOf('function loadMyRequests(')
  );
  assert.match(selfCamSlice, /snapFacePhoto\(\$\('faceVideo'\),\s*360,\s*0\.78\)/);
  assert.match(selfCamSlice, /rhLogActivity\('FAILED',\s*'FACE ID'/);

  const homeSlice = indexHtml.slice(
    indexHtml.indexOf('function renderHome('),
    indexHtml.indexOf('function renderHomeAnnouncement(')
  );
  assert.match(homeSlice, /homeAvaEl\.setAttribute\('data-facenik'/);
  assert.match(homeSlice, /homeAvaEl\.setAttribute\('data-facever'/);

  assert.equal(indexHtml.includes('Approver aktif otomatis jika memiliki minimal satu bawahan langsung aktif'), false);
  assert.equal(indexHtml.includes('Upload foto baru atau ganti foto saat ini. Gunakan satu wajah yang terlihat jelas.'), false);
});

test('Segmen 25: Flexible Time Off & Reimbursement adjustment SQL + UI + mobile status pill placement', () => {
  const sql20261217 = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261217_manage_timeoff_reimbursement_adjustment.sql'),
    'utf8'
  );

  // 1. Backend SQL migration checks
  assert.match(sql20261217, /current_setting\('app\.reholz_admin_adjustment',\s*true\).*=\s*'1'/);
  assert.match(sql20261217, /IF v_requires_h7 AND NEW\.tanggal_mulai < \(v_today \+ 7\)/);
  assert.match(sql20261217, /CREATE OR REPLACE FUNCTION public\.hr_save_timeoff_adjustment\(/);
  assert.match(sql20261217, /CREATE OR REPLACE FUNCTION public\.hr_save_reimbursement_adjustment\(/);
  assert.match(sql20261217, /UPDATE public\.sisa_cuti[\s\S]*?\(v_new_ct_days - v_old_ct_days\)/);
  assert.match(sql20261217, /'PENYESUAIAN_TIME_OFF'/);
  assert.match(sql20261217, /hr_reimbursement_period_bounds\(v_date\)/);
  assert.match(sql20261217, /hr_reimbursement_period_locks/);
  assert.match(sql20261217, /incentive_reimbursement_limits/);
  assert.match(sql20261217, /budget_available_at_submission/);
  assert.match(sql20261217, /over_budget_at_submission/);
  assert.match(sql20261217, /'PENYESUAIAN_REIMBURSEMENT'/);
  assert.match(sql20261217, /p\.cancel_status,\s*p\.cancel_reason,\s*p\.cancelled_at/);
  assert.match(sql20261217, /r\.budget_available_at_submission,\s*r\.over_budget_at_submission/);
  assert.match(sql20261217, /GRANT EXECUTE ON FUNCTION public\.hr_save_timeoff_adjustment/);
  assert.match(sql20261217, /GRANT EXECUTE ON FUNCTION public\.hr_save_reimbursement_adjustment/);
  assert.match(sql20261217, /20261217_manage_timeoff_reimbursement_adjustment/);

  // 2. Frontend pure helpers for Time Off & Reimbursement adjustments
  const toHelperCtx = loadSlice('function rhFormatManageTimeOffRow(', 'function rhNormalizeAttendanceEventType(');
  const formattedTo = toHelperCtx.rhFormatManageTimeOffRow({
    id: 'CT-100',
    requested_at: '2026-12-10T02:15:00Z',
    kode_cuti: 'SDR',
    keterangan_cuti: 'Sakit Dengan Resep',
    tanggal_mulai: '2026-12-10',
    tanggal_selesai: '2026-12-11',
    total_hari: 2,
    alasan: 'Demam tinggi',
    status_atasan: 'DISETUJUI',
    status_hr: 'PENDING',
    alasan_atasan: 'Acc atasan',
    alasan_hr: 'Proses HR',
    delegate_to: 'ST002',
    delegate_name: 'Budi Santoso',
    dinas_luar_sakit: true,
    area_sakit: 'Area 2',
    dokumen_path: 'timeoff-attachments/ST001/sdr.jpg',
    cancel_status: 'PENDING_HR',
    cancel_reason: 'Jadwal berubah'
  });
  assert.equal(formattedTo.managerNote, 'Acc atasan');
  assert.equal(formattedTo.hrNote, 'Proses HR');
  assert.equal(formattedTo.delegateLabel, 'Budi Santoso');
  assert.equal(formattedTo.outsideSickLabel, 'Ya · Area 2');
  assert.equal(formattedTo.attachment, 'timeoff-attachments/ST001/sdr.jpg');
  assert.equal(formattedTo.statusLabel, 'PEMBATALAN MENUNGGU HR');
  assert.equal(formattedTo.cancelReason, 'Jadwal berubah');

  assert.equal(toHelperCtx.rhComputeTimeOffDaysInclusive('2026-12-01', '2026-12-01'), 1);
  assert.equal(toHelperCtx.rhComputeTimeOffDaysInclusive('2026-12-01', '2026-12-03'), 3);
  assert.equal(toHelperCtx.rhComputeTimeOffDaysInclusive('2026-12-05', '2026-12-01'), 0);

  const nonSdrPayload = toHelperCtx.rhBuildTimeOffAdjustPayload({
    action: 'INSERT',
    requestId: 'IGNORED-ON-INSERT',
    employeeId: 'ST001',
    kodeCuti: 'ct',
    startDate: '2026-12-20',
    endDate: '2026-12-22',
    statusAtasan: 'DISETUJUI',
    statusHr: 'DIBATALKAN',
    dinasLuarSakit: true,
    areaSakit: 'Area 1',
    reason: 'Penyesuaian test unit'
  });
  assert.equal(nonSdrPayload.requestId, null);
  assert.equal(nonSdrPayload.kodeCuti, 'CT');
  assert.equal(nonSdrPayload.totalHari, 3);
  assert.equal(nonSdrPayload.dinasLuarSakit, false);
  assert.equal(nonSdrPayload.areaSakit, null);
  assert.equal(nonSdrPayload.statusAtasan, 'DIBATALKAN');
  assert.equal(nonSdrPayload.statusHr, 'DIBATALKAN');

  const sdrPayload = toHelperCtx.rhBuildTimeOffAdjustPayload({
    action: 'UPDATE',
    requestId: 'CT-55',
    employeeId: 'ST001',
    kodeCuti: 'SDR',
    startDate: '2026-12-20',
    endDate: '2026-12-20',
    totalHari: 1,
    dinasLuarSakit: 'YA',
    areaSakit: 'Area 3',
    reason: 'Koreksi area dinas luar'
  });
  assert.equal(sdrPayload.requestId, 'CT-55');
  assert.equal(sdrPayload.dinasLuarSakit, true);
  assert.equal(sdrPayload.areaSakit, 'Area 3');

  const reimPayload = toHelperCtx.rhBuildReimbursementAdjustPayload({
    action: 'UPDATE',
    requestId: 'RMB-99',
    employeeId: 'ST002',
    category: 'transport',
    requestDate: '2026-12-10',
    amount: '175000',
    note: 'BBM kunjungan proyek',
    status: 'disetujui',
    reason: 'Koreksi nominal nota'
  });
  assert.equal(reimPayload.requestId, 'RMB-99');
  assert.equal(reimPayload.category, 'TRANSPORT');
  assert.equal(reimPayload.amount, 175000);
  assert.equal(reimPayload.status, 'DISETUJUI');

  // 3. Frontend API bridge, read-only guard, and Manajemen Data flexible edit UI + iframe-safe confirmation
  assert.match(indexHtml, /adminSaveTimeOffAdjustment\|adminSaveReimbursementAdjustment/);
  assert.match(indexHtml, /rpcUncached\('hr_save_timeoff_adjustment'/);
  assert.match(indexHtml, /rpcUncached\('hr_save_reimbursement_adjustment'/);
  assert.match(indexHtml, /id="rkTimeOffAdjustForm"/);
  assert.match(indexHtml, /id="rkReimAdjustForm"/);
  assert.match(indexHtml, /data-rk-to-pick="1"/);
  assert.match(indexHtml, /data-rk-reim-pick="1"/);
  assert.match(indexHtml, /data-rk-manage-modal-edit=/);
  assert.match(indexHtml, /function ensureManageSelectOption\(/);
  assert.match(indexHtml, /function rhManageConfirm\(/);
  assert.match(indexHtml, /function setManageFormFeedback\(/);
  assert.match(indexHtml, /function applyManageSavedDateRange\(/);
  assert.match(indexHtml, /root\.addEventListener\('submit',/);
  assert.match(indexHtml, /\.rk-toast\{[^}]*z-index:\s*10120/);

  const manageFormsSlice = indexHtml.slice(
    indexHtml.indexOf('id="rkAttendanceAdjustForm"'),
    indexHtml.indexOf("else if (adminManageUI.tab === 'attendance')")
  );
  assert.equal((manageFormsSlice.match(/data-rk-form-msg="1"/g) || []).length, 3);

  const manageActionsSlice = indexHtml.slice(
    indexHtml.indexOf('async function adminSaveAttendanceAdjustment('),
    indexHtml.indexOf('/* ---------------- Data helpers')
  );
  assert.equal(/\bconfirm\(/.test(manageActionsSlice), false);
  assert.match(manageActionsSlice, /await rhManageConfirm\(/);
  assert.match(manageActionsSlice, /applyManageSavedDateRange\(/);

  // 4. Mobile approval detail status pills sit outside media/photo/map hero boxes
  assert.match(indexHtml, /\.det-pill\s*\{\s*position:\s*static;/);
  assert.match(indexHtml, /\.det-body\s*\{[\s\S]*?margin-top:\s*0;/);
  assert.match(indexHtml, /\.rh-reim-status-pill\{position:static!important;/);

  const cutiDetailSlice = indexHtml.slice(
    indexHtml.indexOf('function openCutiDetail('),
    indexHtml.indexOf('function tlItem(')
  );
  assert.equal(cutiDetailSlice.includes('det-hero'), false);
  assert.match(cutiDetailSlice, /<div class="det-body"><div class="det-status-bar"><div class="det-pill">/);

  const reimDetailSlice = indexHtml.slice(
    indexHtml.indexOf('function buildReimbursementApprovalDetail('),
    indexHtml.indexOf('function renderReimbursementAttachmentPreview(')
  );
  const reimHeroPart = reimDetailSlice.slice(
    reimDetailSlice.indexOf('rh-reim-evidence-hero'),
    reimDetailSlice.indexOf('rh-reim-detail-body')
  );
  assert.equal(reimHeroPart.includes('rh-reim-status-pill'), false);
  assert.match(reimDetailSlice, /'<div class="rh-reim-detail-body">'\+\s*'<div class="rh-reim-status-bar"><span class="pill '/);

  const absenDetailSlice = indexHtml.slice(
    indexHtml.indexOf('function renderAbsenDetail('),
    indexHtml.indexOf('function actAbsen(')
  );
  const absenHeroPart = absenDetailSlice.slice(
    absenDetailSlice.indexOf('var hero;'),
    absenDetailSlice.indexOf("$('adetBody').innerHTML")
  );
  assert.equal(absenHeroPart.includes('det-pill'), false);
  assert.match(absenDetailSlice, /<div class="det-body"><div class="det-status-bar"><div class="det-pill">/);
});

test('Segmen 26: Inline PDF canvas viewer and content-signature PWA auto-update hold', () => {
  // 1. SW caches PDF.js CDN & notifies open clients on activation
  assert.match(swJs, /pdfjs-dist@3\.11\.174\//);
  assert.match(swJs, /REHOLZ_SW_UPDATED/);

  // 2. PDF pure detection & CDN config
  assert.match(indexHtml, /pdfjs-dist@3\.11\.174\/build\/pdf\.min\.js/);
  assert.match(indexHtml, /pdfjs-dist@3\.11\.174\/build\/pdf\.worker\.min\.js/);
  assert.match(indexHtml, /function ensurePdfJs\(/);
  assert.match(indexHtml, /async function rhRenderPdfInline\(/);
  assert.match(indexHtml, /async function rhRenderAttachmentSmart\(/);
  assert.match(indexHtml, /\.rh-pdf-viewer\s*\{/);
  assert.match(indexHtml, /\.rh-reim-evidence-hero\.is-pdf/);

  const pdfHelperCtx = loadSlice(
    'function rhDataUrlToUint8Array(',
    'async function rhFetchAttachmentProbe('
  );
  assert.equal(pdfHelperCtx.rhIsPdfBytes(new Uint8Array([0x25, 0x50, 0x44, 0x46, 0x2d, 0x31, 0x2e, 0x37])), true);
  assert.equal(pdfHelperCtx.rhIsPdfBytes(new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])), false);

  // 3. All Time Off & Reimbursement attachment viewers route through rhRenderAttachmentSmart
  const mobToSlice = indexHtml.slice(
    indexHtml.indexOf('async function paintMobileTimeOffAttachment('),
    indexHtml.indexOf('function openCutiDetail(')
  );
  assert.match(mobToSlice, /rhRenderAttachmentSmart\(/);

  const reimSlice = indexHtml.slice(
    indexHtml.indexOf('async function paintReimbursementAttachmentPreview('),
    indexHtml.indexOf('function openMobileReimbursementDetail(')
  );
  assert.match(reimSlice, /rhRenderAttachmentSmart\(/);

  const deskToSlice = indexHtml.slice(
    indexHtml.indexOf('function renderDesktopCutiAttachment('),
    indexHtml.indexOf('function submitDesktopCutiAction(')
  );
  assert.match(deskToSlice, /window\.rhRenderAttachmentSmart\(/);

  const manageModalSlice = indexHtml.slice(
    indexHtml.indexOf('function openManageTimeOffModal('),
    indexHtml.indexOf('/* ---------------- Delegasi Approval')
  );
  assert.match(manageModalSlice, /rkManageToAttPreview/);
  assert.match(manageModalSlice, /rhRenderAttachmentSmart/);

  // 4. HTML content signature prevents reload loops on matching live HTML & detects updates even when reholz-release is unchanged
  const matchedBlocks = [];
  const blockRe = /<(script|style)\b(?=[^>]*\bdata-rh-app=["']1["'])[^>]*>([\s\S]*?)<\/\1>/gi;
  let bm;
  while ((bm = blockRe.exec(indexHtml)) !== null) {
    matchedBlocks.push(bm[2] || '');
  }
  assert.ok(matchedBlocks.length >= 65, 'Expected all inline <script> and <style> blocks to carry data-rh-app="1" for content fingerprinting');

  const untaggedHtmlStyles = indexHtml.split('\n').filter((line) => /^<style\b(?![^>]*\bdata-rh-app=["']1["'])/i.test(line));
  assert.equal(untaggedHtmlStyles.length, 0, 'Every top-level HTML <style> tag must carry data-rh-app="1"');
  const untaggedInlineScripts = indexHtml.split('\n').filter((line) => /^<script\b(?![^>]*\bsrc=)(?![^>]*\bdata-rh-app=["']1["'])/i.test(line));
  assert.equal(untaggedInlineScripts.length, 0, 'Every inline <script> tag must carry data-rh-app="1"');

  const sigCtx = loadSlice(
    'function rhHashBlockListSignature(',
    'function rhParseAttendanceAdjustmentMeta(',
    {
      RH_HTML_RELEASE: 'v14.22.0-reim-identity-mobile-superadmin',
      document: {
        readyState: 'complete',
        querySelectorAll: () => matchedBlocks.map((textContent) => ({ textContent }))
      }
    }
  );
  const remoteSig = sigCtx.rhExtractHtmlAppSignature(indexHtml);
  const liveSig = sigCtx.rhGetCurrentDocumentAppSignature();
  assert.ok(remoteSig.startsWith('v14.22.0-reim-identity-mobile-superadmin~'));
  assert.equal(liveSig, remoteSig, 'Live document signature must match raw index.html signature byte-for-byte');
  assert.equal(
    sigCtx.rhShouldAutoReloadUpdate('v14.22.0-reim-identity-mobile-superadmin', 'v14.22.0-reim-identity-mobile-superadmin', '', false, liveSig, remoteSig),
    false
  );

  const modifiedHtml = indexHtml.replace('Memuat lampiran…', 'Memuat lampiran PDF terbaru…');
  const modifiedSig = sigCtx.rhExtractHtmlAppSignature(modifiedHtml);
  assert.notEqual(modifiedSig, liveSig);
  assert.equal(
    sigCtx.rhShouldAutoReloadUpdate('v14.22.0-reim-identity-mobile-superadmin', 'v14.22.0-reim-identity-mobile-superadmin', '', false, liveSig, modifiedSig),
    true
  );
  // Even a 1-character CSS tweak inside any style block changes the signature & triggers auto-update
  const cssTweakedHtml = indexHtml.replace('min-height: 40px;', 'min-height: 41px;');
  const cssTweakedSig = sigCtx.rhExtractHtmlAppSignature(cssTweakedHtml);
  assert.notEqual(cssTweakedSig, liveSig);
  assert.equal(
    sigCtx.rhShouldAutoReloadUpdate('v14.22.0-reim-identity-mobile-superadmin', 'v14.22.0-reim-identity-mobile-superadmin', '', false, liveSig, cssTweakedSig),
    true
  );
  assert.equal(
    sigCtx.rhShouldAutoReloadUpdate('v14.22.0-reim-identity-mobile-superadmin', 'v14.22.0-reim-identity-mobile-superadmin', '', true, liveSig, modifiedSig),
    false
  );
  assert.equal(
    sigCtx.rhShouldAutoReloadUpdate('v14.22.0-reim-identity-mobile-superadmin', 'v14.22.0-reim-identity-mobile-superadmin', modifiedSig, false, liveSig, modifiedSig),
    false
  );

  assert.match(indexHtml, /function rhFlushPendingAppUpdate\(/);
  assert.match(indexHtml, /REHOLZ_SW_UPDATED/);
});

test('Segmen 27: Reimbursement 9-col print, Hybrid/WFA vs non-Hybrid/WFA PDF slips, desktop photos, and mobile top attachments hold', () => {
  // 1. Live DB migration 20261218 covers WFA + HYBRID sync, category overbudget, & facePhotoVer
  const migSql = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261218_reimburse_print_wfa_and_profile_photos_sync.sql'),
    'utf8'
  );
  assert.match(migSql, /reimbursement_entertain_over_budget_amount/);
  assert.match(migSql, /reimbursement_transport_over_budget_amount/);
  assert.match(migSql, /IN\s*\('HYBRID',\s*'WFA'\)/);
  assert.match(migSql, /'facePhotoVer'/);
  assert.match(migSql, /20261218_reimburse_print_wfa_and_profile_photos_sync/);

  // 2. Reimbursement print model & 9-column 3-row grouped A4 landscape table
  const reimbCtx = loadSlice(
    'function rhBuildReimbursementPrintModel(',
    'function saveIncentiveUnderpayment('
  );
  const sampleReqs = [
    { employee_id: 'RH02', employee_name: 'Siti Aminah', status: 'DISETUJUI', category: 'ENTERTAIN', request_date: '2026-12-05', note: 'Jamuan Klien B', amount: 2200000, over_budget_amount: 400000 },
    { employee_id: 'RH02', employee_name: 'Siti Aminah', status: 'DISETUJUI', category: 'ENTERTAIN', request_date: '2026-12-01', note: 'Jamuan Klien A', amount: 500000, over_budget_amount: 0 },
    { employee_id: 'RH02', employee_name: 'Siti Aminah', status: 'DISETUJUI', category: 'TRANSPORT', request_date: '2026-12-03', note: 'Tol Surabaya', amount: 300000, over_budget_amount: 50000 },
    { employee_id: 'RH01', employee_name: 'Andi Wijaya', status: 'DISETUJUI', category: 'TRANSPORT', request_date: '2026-12-02', note: 'Bensin', amount: 250000, over_budget_amount: 0 },
    { employee_id: 'RH01', employee_name: 'Andi Wijaya', status: 'DITOLAK', category: 'ENTERTAIN', request_date: '2026-12-04', note: 'Ditolak', amount: 900000, over_budget_amount: 0 }
  ];
  const reimbModel = reimbCtx.rhBuildReimbursementPrintModel(sampleReqs);
  assert.equal(reimbModel.groups.length, 2);
  assert.equal(reimbModel.groups[0].nik, 'RH01');
  assert.equal(reimbModel.groups[0].rowSpan, 1);
  assert.equal(reimbModel.groups[1].nik, 'RH02');
  assert.equal(reimbModel.groups[1].rowSpan, 2);
  assert.equal(reimbModel.groups[1].entertain[0].dateIso, '2026-12-01');
  assert.equal(reimbModel.groups[1].entertain[1].dateIso, '2026-12-05');
  assert.deepEqual(JSON.parse(JSON.stringify(reimbModel.totals)), {
    entWithin: 2300000,
    entOver: 400000,
    trWithin: 500000,
    trOver: 50000,
    withinGrand: 2800000,
    overGrand: 450000,
    totalGrand: 3250000
  });
  assert.match(indexHtml, /<tr><th rowspan="3">Nama \/ NIK<\/th><th colspan="4">Entertain<\/th><th colspan="4">Transport<\/th><\/tr>/);
  assert.match(indexHtml, /<tr><th rowspan="2">Tanggal<\/th><th rowspan="2">Deskripsi<\/th><th colspan="2">Jumlah<\/th><th rowspan="2">Tanggal<\/th><th rowspan="2">Deskripsi<\/th><th colspan="2">Jumlah<\/th><\/tr>/);
  assert.match(indexHtml, /<tr><th>On Budget<\/th><th>Over Budget<\/th><th>On Budget<\/th><th>Over Budget<\/th><\/tr>/);

  // 3. Per-employee Incentive PDF slips & connected formulas (Non-Hybrid/WFA vs Hybrid/WFA, Rp 0 diff)
  const calcCtx = loadSlice(
    'function rhComputeIncentiveRowTotals(',
    'function rhComputeIncentiveBkkBreakdown('
  );
  const auditCtx = loadSlice(
    'function rhDiscoverIncentiveAuditSegments(',
    'function rhFormatAuditReason(',
    { RH_AUDIT_BASE_COMPONENTS: [] }
  );
  const slipCtx = loadSlice(
    'function incentiveEmployeePrintPages(',
    'var INCENTIVE_EXCLUSION_COMPONENTS =',
    {
      INCENTIVE_EXCLUSION_COMPONENTS: [],
      INCENTIVE_DEFAULTS: {
        meal_ob: 15000, meal_other: 25000, transport_daily: 20000, phone_daily: 5000,
        piket_hourly_rate: 15000, extra_transport_pm_pasuruan: 15000,
        outside_rates: {
          'AREA 1': { PM: 10000, HYBRID: 10000, WFA: 10000 },
          'AREA 2': { PM: 20000, HYBRID: 20000, WFA: 20000 },
          'AREA 3': { PM: 30000, HYBRID: 30000, WFA: 30000 },
          'AREA 4': { PM: 40000, HYBRID: 40000, WFA: 40000 },
          'AREA LAIN': { PM: 50000, HYBRID: 50000, WFA: 50000 }
        }
      },
      incentiveUI: {},
      escH: (s) => String(s == null ? '' : s),
      rhComputeIncentiveRowTotals: calcCtx.rhComputeIncentiveRowTotals,
      rhNormalizeAreaDisplay: (v) => String(v || ''),
      rhResolveStandardAttendanceCode: (d) => String((d && d.attendance_code) || ''),
      rhFormatSlipShortDate: (iso) => String(iso || ''),
      rhFormatPeriodRangeDmy: (f, t) => f + ' - ' + t,
      incentiveLogoHtml: () => '<img alt="logo">',
      incentiveFitKeteranganTag: (s) => String(s || ''),
      incentiveLedgerLongDate: (d) => String(d || ''),
      incentiveLedgerNextDate: (d) => String(d || ''),
      incentiveSignatureNameTag: (n) => '<b>' + String(n || '') + '</b>'
    }
  );
  slipCtx.window.rhComputeIncentiveRowTotals = calcCtx.rhComputeIncentiveRowTotals;

  const hybridRow = {
    employee_id: 'RH10', nama: 'Budi Hybrid', job_code: 'HYBRID',
    meal_days: 0, transport_days: 0, phone_days: 10,
    meal_amount: 0, transport_amount: 0, phone_amount: 50000,
    area_lain_amount: 50000, family_trip_amount: 0, picket_amount: 30000, picket_hours: 2,
    extra_transport_amount: 0,
    reimbursement_entertain_amount: 1800000, reimbursement_entertain_over_budget_amount: 250000,
    reimbursement_transport_amount: 1200000, reimbursement_transport_over_budget_amount: 150000,
    reimbursement_over_budget_amount: 400000,
    underpayment_last_month_amount: 10000,
    total_amount: 3140000,
    details: [{ date: '2026-12-03', area: 'Area Lain', outside_eligible: true, outside_amount: 50000 }]
  };
  const wfaRow = Object.assign({}, hybridRow, { employee_id: 'RH11', nama: 'Citra WFA', job_code: 'WFA' });
  const pmRow = {
    employee_id: 'RH12', nama: 'Dedi PM', job_code: 'PM',
    meal_days: 10, transport_days: 10, phone_days: 10,
    meal_amount: 250000, transport_amount: 200000, phone_amount: 50000,
    area_1_amount: 10000, area_2_amount: 0, area_3_amount: 0, area_4_amount: 0, area_lain_amount: 50000,
    family_trip_amount: 0, picket_amount: 0, extra_transport_amount: 15000, extra_transport_days: 1,
    reimbursement_entertain_amount: 0, reimbursement_transport_amount: 0, reimbursement_over_budget_amount: 0,
    underpayment_last_month_amount: 0, total_amount: 575000,
    details: []
  };

  // Totals keep payable sum exact (non-payable overbudget is excluded from total_amount)
  const hybTotals = calcCtx.rhComputeIncentiveRowTotals(hybridRow, {});
  assert.equal(hybTotals.reimEntertainOverbudget, 250000);
  assert.equal(hybTotals.reimTransportOverbudget, 150000);
  assert.equal(hybTotals.reimOverbudget, 400000);
  assert.equal(hybTotals.total, 3140000);
  assert.equal(hybTotals.rawTotal, 3140000);
  assert.equal(hybTotals.total - hybTotals.rawTotal, 0);

  // Audit does not treat category overbudget keys as unknown DYN:* payable columns
  const auditCols = auditCtx.rhDiscoverIncentiveAuditSegments([hybridRow, wfaRow, pmRow]);
  assert.equal(auditCols.some((c) => String(c.key || '').startsWith('DYN:')), false);

  const period = { from: '2026-11-21', to: '2026-12-20' };
  const sign = { prepared_by: 'Admin', approved_by: 'Direktur' };
  const pmSlip = slipCtx.incentiveEmployeePrintPages(pmRow, period, null, sign).slip;
  assert.equal(pmSlip.includes('Reimbursement'), false);
  assert.equal(pmSlip.includes('- Area 1'), true);
  assert.equal(pmSlip.includes('- Area 2'), true);
  assert.equal(pmSlip.includes('- Area 3'), true);
  assert.equal(pmSlip.includes('- Area 4'), true);
  assert.equal(pmSlip.includes('- Area Lain'), true);
  assert.equal(pmSlip.includes('- Subsidi ekstra transport'), true);

  for (const flexRow of [hybridRow, wfaRow]) {
    const flexSlip = slipCtx.incentiveEmployeePrintPages(flexRow, period, null, sign).slip;
    assert.equal(flexSlip.includes('- Area 1'), false);
    assert.equal(flexSlip.includes('- Area 2'), false);
    assert.equal(flexSlip.includes('- Area 3'), false);
    assert.equal(flexSlip.includes('- Area 4'), false);
    assert.equal(flexSlip.includes('- Subsidi ekstra transport'), false);
    assert.equal(flexSlip.includes('- Area Lain'), true);
    assert.equal(flexSlip.includes('Reimbursement'), true);
    assert.equal(flexSlip.includes('- Entertain'), true);
    assert.equal(flexSlip.includes('- Entertain Over Budget'), true);
    assert.equal(flexSlip.includes('- Transport'), true);
    assert.equal(flexSlip.includes('- Transport Over Budget'), true);
    assert.equal(flexSlip.includes('3,140,000'), true);
  }

  // 4. Desktop approval & notification profile photos hydrate consistently
  const deskAttSlice = indexHtml.slice(
    indexHtml.indexOf('function openDesktopAttendanceDetail('),
    indexHtml.indexOf('function submitDesktopAttendanceAction(')
  );
  assert.match(deskAttSlice, /requesterObj\s*=\s*requester/);
  assert.match(deskAttSlice, /empAvatarMarkup\(requesterObj,\s*false\)/);
  assert.match(deskAttSlice, /hydrateDesktopEmployeeFaces\(shade\)/);

  const deskNotifSlice = indexHtml.slice(
    indexHtml.indexOf('function deskBuildApprovalItems('),
    indexHtml.indexOf('function renderDeskNotifications(')
  );
  assert.match(deskNotifSlice, /nik:\s*aNik/);
  assert.match(deskNotifSlice, /nik:\s*cNik/);
  assert.match(deskNotifSlice, /nik:\s*rNik/);
  assert.match(deskNotifSlice, /rk-ava rk-notif-ava/);
  assert.match(deskNotifSlice, /hydrateDesktopEmployeeFaces\(list\)/);

  const aprSlice = indexHtml.slice(
    indexHtml.indexOf('function renderAprPage('),
    indexHtml.indexOf('function desktopCanActAsDirectManager(')
  );
  assert.match(aprSlice, /hydrateDesktopEmployeeFaces\(el\)/);

  const usersSlice = indexHtml.slice(
    indexHtml.indexOf('function paintUsers('),
    indexHtml.indexOf('function userSetRole(')
  );
  assert.match(usersSlice, /hydrateDesktopEmployeeFaces\(body\)/);

  // 5. Mobile details place attachment at top & hide cleanly when empty
  assert.match(indexHtml, /\.det-hero\.is-single-map\s*\{/);
  assert.match(indexHtml, /body:not\(\.rh-desk-on\)\s*\.rh-reim-evidence-hero\.is-compact\s*\{\s*display:\s*none\s*!important;\s*\}/);

  const cutiDetSlice = indexHtml.slice(
    indexHtml.indexOf('function openCutiDetail('),
    indexHtml.indexOf('function tlItem(')
  );
  assert.match(cutiDetSlice, /var attachmentMarkup = timeOffAttachment \? '<div class="rh-cuti-evidence-hero has-attachment">/);
  assert.match(cutiDetSlice, /var html = attachmentMarkup \+ '<div class="det-body">/);
  assert.equal(cutiDetSlice.includes('det-hero'), false);

  const mobCutiPaintSlice = indexHtml.slice(
    indexHtml.indexOf('async function paintMobileTimeOffAttachment('),
    indexHtml.indexOf('function openCutiDetail(')
  );
  assert.equal(mobCutiPaintSlice.includes('Tidak ada lampiran pada pengajuan ini.'), false);
  assert.match(mobCutiPaintSlice, /if \(heroEl\) heroEl\.style\.display = 'none';/);

  const absenDetSlice = indexHtml.slice(
    indexHtml.indexOf('function renderAbsenDetail('),
    indexHtml.indexOf('function actAbsen(')
  );
  assert.match(absenDetSlice, /is-single-map/);
  assert.match(absenDetSlice, /else\s*\{\s*hero = '';\s*\}/);
  assert.equal(absenDetSlice.includes('Foto bukti tidak tersedia.'), false);
});

test('Segmen 28: Flexible PDF slip components, global searchable employee dropdowns, decoupled incentive rules, active KPI, & PWA no-store sync hold', () => {
  // 1. Backend SQL migration 20261219 & server no-store headers
  const migSql = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261219_flexible_incentive_rules_and_pdf_settings.sql'),
    'utf8'
  );
  assert.match(migSql, /rh_inc_component_eligible/);
  assert.match(migSql, /hris_incentive_calculate/);
  assert.match(migSql, /hr_get_my_reimbursement_balance/);
  assert.match(migSql, /hr_submit_reimbursement_request/);
  assert.match(migSql, /hr_get_reimbursement_recap/);
  assert.match(migSql, /process_reimbursement_approval/);
  assert.match(migSql, /20261219_flexible_incentive_rules_and_pdf_settings/);

  const serverJs = fs.readFileSync(path.join(ROOT, 'server.js'), 'utf8');
  assert.match(serverJs, /no-cache, no-store, must-revalidate/);

  // 2. Pure helpers: Active Employee filter, Searchable Select filter, Component Eligibility, & PDF Slip resolution
  const pureCtx = loadSlice(
    'var RH_STANDARD_AREAS = [',
    'window.rhFilterSearchSelectOptions = rhFilterSearchSelectOptions;'
  );

  const sampleStaff = [
    { nik: 'RH01', nama: 'Andi Aktif', status_akun: 'AKTIF' },
    { nik: 'RH02', nama: 'Budi Resign', status_akun: 'NONAKTIF' },
    { nik: 'RH03', nama: 'Cici Keluar', status_akun: 'AKTIF', deactivated_at: '2026-12-01' },
    { nik: 'RH04', nama: 'Dina Aktif', statusAkun: 'AKTIF' }
  ];
  const activeOnly = sampleStaff.filter(pureCtx.rhIsActiveEmployee);
  assert.deepEqual(activeOnly.map((e) => e.nik), ['RH01', 'RH04']);
  assert.match(indexHtml, /statCard\('g',\s*'Total Karyawan Aktif',\s*activeList\.length/);

  const sOpts = [
    { value: '', label: 'Pilih karyawan…' },
    { value: 'RH01', label: 'Andi Wijaya (RH01 · STAFF)' },
    { value: 'RH02', label: 'Budi Santoso (RH02 · PM)' }
  ];
  assert.deepEqual(pureCtx.rhFilterSearchSelectOptions(sOpts, 'budi').map((o) => o.value), ['RH02']);
  assert.deepEqual(pureCtx.rhFilterSearchSelectOptions(sOpts, 'rh01').map((o) => o.value), ['RH01']);
  assert.deepEqual(pureCtx.rhFilterSearchSelectOptions(sOpts, '').map((o) => o.value), ['', 'RH01', 'RH02']);

  for (const selId of [
    'ctDelegate', 'admKaryawan', 'kAtasan', 'rkDelDelegator', 'rkDelDelegate',
    'rkManageEmployee', 'rkAdjustEmployee', 'rkToAdjustEmployee', 'rkToAdjustDelegate',
    'rkReimAdjustEmployee', 'edManager', 'rkAttLiveEmpFilter', 'rkTorDelegate', 'rkPfNik',
    'rkSigScope', 'rkSigPreparedBy', 'rkSigApprovedBy', 'rkSigRecapPreparedBy',
    'rkSigRecapApprovedBy', 'rkIncExclusionEmployee', 'rkIncEmpNik', 'rkUnderpaymentNik',
    'rkIncAuditNik', 'rkPdfCompEmployee'
  ]) {
    assert.ok(indexHtml.includes("'" + selId + "'"), `Expected searchable employee select ID ${selId}`);
  }

  // 3. Decoupled Aturan Baku vs Recipient Eligibility + Audit/Reimbursement parity
  const defaultRules = pureCtx.rhDefaultIncentiveComponentRules();
  assert.equal(pureCtx.rhResolveIncentiveComponentEligible('MEAL', { job_code: 'HYBRID' }, defaultRules).eligible, false);
  assert.equal(pureCtx.rhResolveIncentiveComponentEligible('MEAL', { job_code: 'STAFF' }, defaultRules).eligible, true);
  assert.equal(pureCtx.rhResolveIncentiveComponentEligible('REIMBURSEMENT', { job_code: 'HYBRID' }, defaultRules).eligible, true);
  assert.equal(pureCtx.rhResolveIncentiveComponentEligible('REIMBURSEMENT', { job_code: 'STAFF' }, defaultRules).eligible, false);

  const customRules = pureCtx.rhNormalizeIncentiveComponentRules({
    MEAL: {
      mode: 'ALL_EXCEPT',
      jobCodes: ['WFA'],
      includeEmployees: ['RH10'],
      excludeEmployees: ['RH20'],
      saturdayJobCodes: ['SS', 'SM', 'PM', 'STAFF']
    },
    REIMBURSEMENT: {
      mode: 'ONLY_SELECTED',
      jobCodes: ['HYBRID', 'WFA', 'STAFF'],
      includeEmployees: ['RH30']
    }
  });
  assert.equal(pureCtx.rhResolveIncentiveComponentEligible('MEAL', { employee_id: 'RH10', job_code: 'HYBRID' }, customRules).eligible, true);
  assert.equal(pureCtx.rhResolveIncentiveComponentEligible('MEAL', { employee_id: 'RH20', job_code: 'STAFF' }, customRules).eligible, false);
  assert.equal(pureCtx.rhResolveIncentiveComponentEligible('REIMBURSEMENT', { employee_id: 'RH25', job_code: 'STAFF' }, customRules).eligible, true);
  assert.equal(pureCtx.rhResolveIncentiveComponentEligible('REIMBURSEMENT', { employee_id: 'RH30', job_code: 'PM' }, customRules).eligible, true);
  assert.equal(pureCtx.rhReimbursementCanSubmitUser({ nik: 'RH25', role: 'KARYAWAN', employee: { jobCode: 'STAFF' } }, { incentiveComponentRules: customRules }), true);

  // Synced calculation & audit under custom Saturday rule
  const satStaffRow = {
    employee_id: 'RH40', nama: 'Eko Staff', job_code: 'STAFF',
    meal_days: 1, meal_amount: 25000, transport_days: 1, transport_amount: 20000,
    phone_days: 1, phone_amount: 5000, total_amount: 50000,
    details: [{ date: '2026-12-12', attendance_code: 'H', area: 'Kantor', clock_in: '08:00', punctuality_status: 'ON_TIME', meal_eligible: true, transport_eligible: true, phone_eligible: true, meal_amount: 25000, transport_amount: 20000, phone_amount: 5000 }]
  };
  const customCalc = pureCtx.rhComputeIncentiveRowTotals(satStaffRow, {
    meal_other: 25000, transport_daily: 20000, phone_daily: 5000,
    eligibility: { meal_saturday_only_field_leads: true }
  }, customRules);
  assert.equal(customCalc.meal, 25000);
  assert.equal(customCalc.total, 50000);
  const customAudit = pureCtx.rhBuildIncentiveAuditView([satStaffRow], 'ALL', '', {
    meal_other: 25000, transport_daily: 20000, phone_daily: 5000,
    eligibility: { meal_saturday_only_field_leads: true },
    component_rules: customRules
  });
  assert.equal(customAudit.summaryRows[0].compValues.MEAL, 25000);
  assert.equal(customAudit.kpis.diffAmount, 0);

  // 4. Per-Employee PDF Slip Component Settings (hides disabled items & empty headers, keeps payable Total exact)
  const pdfCfg = pureCtx.rhNormalizeIncentivePdfComponents({
    overrides: {
      RH12: {
        meal: true, transport: true, phone: false,
        area1: false, area2: false, area3: false, area4: false, areaLain: false,
        familyTrip: false, picket: false, extraTransport: false,
        reimEntertain: true, reimEntertainOverbudget: false, reimTransport: false, reimTransportOverbudget: false,
        underpayment: false
      }
    }
  });
  const resPdf = pureCtx.rhResolveEmployeePdfComponents('RH12', 'PM', pdfCfg);
  assert.equal(resPdf.customized, true);
  assert.equal(resPdf.visibilityMap.reimEntertain, true);
  assert.equal(resPdf.visibilityMap.area1, false);

  const slipCtx = loadSlice(
    'function incentiveEmployeePrintPages(',
    'var INCENTIVE_EXCLUSION_COMPONENTS =',
    {
      INCENTIVE_EXCLUSION_COMPONENTS: [],
      INCENTIVE_DEFAULTS: {
        meal_ob: 15000, meal_other: 25000, transport_daily: 20000, phone_daily: 5000,
        piket_hourly_rate: 15000, extra_transport_pm_pasuruan: 15000,
        outside_rates: {
          'AREA 1': { PM: 10000, HYBRID: 10000, WFA: 10000 },
          'AREA 2': { PM: 20000, HYBRID: 20000, WFA: 20000 },
          'AREA 3': { PM: 30000, HYBRID: 30000, WFA: 30000 },
          'AREA 4': { PM: 40000, HYBRID: 40000, WFA: 40000 },
          'AREA LAIN': { PM: 50000, HYBRID: 50000, WFA: 50000 }
        }
      },
      incentiveUI: {},
      escH: (s) => String(s == null ? '' : s),
      rhComputeIncentiveRowTotals: pureCtx.rhComputeIncentiveRowTotals,
      rhNormalizeIncentivePdfComponents: pureCtx.rhNormalizeIncentivePdfComponents,
      rhResolveEmployeePdfComponents: pureCtx.rhResolveEmployeePdfComponents,
      rhNormalizeAreaDisplay: (v) => String(v || ''),
      rhResolveStandardAttendanceCode: (d) => String((d && d.attendance_code) || ''),
      rhFormatSlipShortDate: (iso) => String(iso || ''),
      rhFormatPeriodRangeDmy: (f, t) => f + ' - ' + t,
      incentiveLogoHtml: () => '<img alt="logo">',
      incentiveFitKeteranganTag: (s) => String(s || ''),
      incentiveLedgerLongDate: (d) => String(d || ''),
      incentiveLedgerNextDate: (d) => String(d || ''),
      incentiveSignatureNameTag: (n) => '<b>' + String(n || '') + '</b>'
    }
  );
  const customPmSlip = slipCtx.incentiveEmployeePrintPages(
    {
      employee_id: 'RH12', nama: 'Dedi PM', job_code: 'PM',
      meal_days: 10, transport_days: 10, phone_days: 10,
      meal_amount: 250000, transport_amount: 200000, phone_amount: 50000,
      area_1_amount: 10000, area_lain_amount: 50000, extra_transport_amount: 15000,
      reimbursement_entertain_amount: 125000, total_amount: 700000, details: []
    },
    { from: '2026-11-21', to: '2026-12-20' },
    { component_rules: pureCtx.rhNormalizeIncentiveComponentRules({ REIMBURSEMENT: { mode: 'ONLY_SELECTED', jobCodes: ['HYBRID', 'WFA'], includeEmployees: ['RH12'] } }) },
    { prepared_by: 'Admin', approved_by: 'Direktur' },
    pdfCfg
  ).slip;
  assert.equal(customPmSlip.includes('Uang makan'), true);
  assert.equal(customPmSlip.includes('Subsidi Transport'), true);
  assert.equal(customPmSlip.includes('Subsidi Pulsa'), false);
  assert.equal(customPmSlip.includes('Insentif dinas luar'), false);
  assert.equal(customPmSlip.includes('Lain - lain'), false);
  assert.equal(customPmSlip.includes('Reimbursement'), true);
  assert.equal(customPmSlip.includes('- Entertain'), true);
  assert.equal(customPmSlip.includes('- Transport'), false);
  assert.equal(customPmSlip.includes('700,000'), true);
});

test('Segmen 29: Searchable select MutationObserver and rhSyncSearchableSelect never loop infinitely during boot', () => {
  const fStart = indexHtml.indexOf('function rhFilterSearchSelectOptions(');
  const fEnd = indexHtml.indexOf('function rhDefaultWorkRules(');
  const sStart = indexHtml.indexOf('var RH_EMPLOYEE_SELECT_IDS =');
  const sEnd = indexHtml.indexOf('function rhNormalizeExcelFilterValue(');
  assert.ok(fStart >= 0 && fEnd > fStart, 'Missing rhFilterSearchSelectOptions slice');
  assert.ok(sStart >= 0 && sEnd > sStart, 'Missing searchable select runtime slice');
  const ssCode = indexHtml.slice(fStart, fEnd) + '\n' + indexHtml.slice(sStart, sEnd);

  let textSetCount = 0;
  let observerCb = null;
  let queuedRecords = [];
  class FakeTextNode {
    constructor(t) { this.nodeType = 3; this.textContent = t; }
  }
  class FakeClassList {
    constructor(init = []) { this.set = new Set(init); }
    add(...c) { c.forEach((x) => this.set.add(x)); }
    remove(...c) { c.forEach((x) => this.set.delete(x)); }
    contains(c) { return this.set.has(c); }
    toggle(c, force) {
      const next = force === undefined ? !this.set.has(c) : !!force;
      if (next) this.set.add(c);
      else this.set.delete(c);
      return next;
    }
  }
  class FakeEl {
    constructor(tag, id = '') {
      this.nodeType = 1;
      this.nodeName = tag.toUpperCase();
      this.id = id;
      this.classList = new FakeClassList();
      this.children = [];
      this.parentNode = null;
      this.attrs = {};
      this._text = '';
      this.disabled = false;
      this.value = '';
      this.selectedIndex = 0;
      this.options = [];
    }
    get className() { return Array.from(this.classList.set).join(' '); }
    set className(v) { this.classList = new FakeClassList(String(v || '').split(/\s+/).filter(Boolean)); }
    get textContent() { return this._text; }
    set textContent(v) {
      textSetCount++;
      this._text = String(v);
      if (observerCb) queuedRecords.push({ addedNodes: [new FakeTextNode(this._text)] });
    }
    setAttribute(k, v) { this.attrs[k] = String(v); }
    getAttribute(k) { return Object.prototype.hasOwnProperty.call(this.attrs, k) ? this.attrs[k] : null; }
    addEventListener() {}
    appendChild(c) {
      c.parentNode = this;
      this.children.push(c);
      if (observerCb) queuedRecords.push({ addedNodes: [c] });
      return c;
    }
    insertBefore(n, r) {
      n.parentNode = this;
      const idx = this.children.indexOf(r);
      if (idx >= 0) this.children.splice(idx, 0, n);
      else this.children.push(n);
      if (observerCb) queuedRecords.push({ addedNodes: [n] });
      return n;
    }
    getElementsByTagName(t) {
      const out = [];
      const walk = (node) => {
        for (const c of (node.children || [])) {
          if (c.nodeName === t.toUpperCase()) out.push(c);
          walk(c);
        }
      };
      walk(this);
      return out;
    }
  }

  const bodyEl = new FakeEl('BODY');
  const splashTxt = new FakeEl('DIV', 'splashTxt');
  bodyEl.appendChild(splashTxt);
  const ctDelegate = new FakeEl('SELECT', 'ctDelegate');
  const opt0 = { value: '', textContent: 'Pilih...', disabled: false };
  const opt1 = { value: 'RH01', textContent: 'Andi (RH01)', disabled: false };
  ctDelegate.options = [opt0, opt1];
  ctDelegate.value = '';
  bodyEl.appendChild(ctDelegate);

  const elementsById = { splashTxt, ctDelegate };
  const timers = [];
  let timerSeq = 0;
  class FakeMO {
    constructor(cb) { this.cb = cb; }
    observe(t) { if (t === bodyEl) observerCb = this.cb; }
    takeRecords() {
      if (observerCb) {
        const recs = queuedRecords.slice();
        queuedRecords = [];
        return recs;
      }
      return [];
    }
  }
  const ctx = {
    window: {},
    document: {
      readyState: 'complete',
      body: bodyEl,
      createElement: (tag) => new FakeEl(tag),
      getElementById: (id) => elementsById[id] || null,
      querySelectorAll: () => [],
      addEventListener: () => {}
    },
    MutationObserver: FakeMO,
    HTMLSelectElement: { prototype: {} },
    setTimeout: (fn) => { timerSeq++; timers.push(fn); return timerSeq; },
    clearTimeout: () => {},
    addEventListener: () => {}
  };
  ctx.window = ctx;
  ctx.window.addEventListener = () => {};
  vm.runInNewContext(ssCode, ctx);

  assert.ok(ctDelegate.__rhSearchUI, 'Existing employee select should be enhanced');
  assert.equal(queuedRecords.length, 0, 'takeRecords must drain initial enhancement mutations');

  // 1. Idempotency: calling rhSyncSearchableSelect again without changes must not rewrite textContent
  const beforeSyncWrites = textSetCount;
  ctx.rhSyncSearchableSelect(ctDelegate);
  ctx.rhSyncSearchableSelect(ctDelegate);
  assert.equal(textSetCount, beforeSyncWrites, 'rhSyncSearchableSelect must skip redundant textContent writes');

  // 2. Updating #splashTxt during boot must NOT schedule searchable select refresh
  for (let i = 0; i < 10; i++) {
    splashTxt.textContent = 'Mempersiapkan sistem absensi ReHolz... ' + i;
    observerCb(queuedRecords.splice(0));
  }
  assert.equal(timers.length, 0, 'Text node mutations on #splashTxt must not trigger bodyMo refresh');
  assert.equal(textSetCount, beforeSyncWrites + 10);

  // 3. Adding a new searchable select later triggers exactly one deferred enhancement
  const dynSel = new FakeEl('SELECT', 'rkPdfCompEmployee');
  dynSel.options = [opt0, opt1];
  elementsById.rkPdfCompEmployee = dynSel;
  const host = new FakeEl('DIV');
  host.appendChild(dynSel);
  bodyEl.appendChild(host);
  observerCb(queuedRecords.splice(0));
  assert.equal(timers.length, 1, 'Adding unenhanced searchable select schedules deferred refresh');
  timers.shift()();
  assert.ok(dynSel.__rhSearchUI, 'Dynamic searchable select should be enhanced on deferred tick');
  assert.equal(queuedRecords.length, 0, 'takeRecords drains DOM wrap mutations after enhancement');
});

test('Setting Insentif > Formula checkboxes, component eligibility rules, and reload guard update flexibly without reverting', async () => {
  const pureSlice = loadSlice('var RH_WORK_RULES_STORAGE_KEY =', 'var RH_PDF_SLIP_COMPONENTS =', {
    RH_STANDARD_AREAS: [],
    rhNormTextTokenList: (list, opts) => {
      const upper = !!(opts && opts.upper);
      const seen = new Set();
      const out = [];
      (Array.isArray(list) ? list : []).forEach((v) => {
        const s = String(v == null ? '' : v).trim().replace(/\s+/g, ' ');
        const val = upper ? s.toUpperCase() : s;
        if (val && !seen.has(val)) { seen.add(val); out.push(val); }
      });
      return out;
    }
  });

  const formulaStart = indexHtml.indexOf('  var incentiveUI = {');
  const formulaEnd = indexHtml.indexOf('  function incentiveEmployeeDetailTable(');
  assert.ok(formulaStart >= 0 && formulaEnd > formulaStart, 'Missing Formula UI slice');

  // Lightweight DOM mock supporting attribute parsing on innerHTML fragments
  class MiniEl {
    constructor(tag = 'DIV', attrs = {}) {
      this.nodeName = tag.toUpperCase();
      this.attributes = { ...attrs };
      this.id = attrs.id || '';
      this.type = attrs.type || '';
      this.value = attrs.value != null ? String(attrs.value) : '';
      this.checked = Object.prototype.hasOwnProperty.call(attrs, 'checked');
      this.disabled = Object.prototype.hasOwnProperty.call(attrs, 'disabled');
      this.classList = {
        _set: new Set(String(attrs.class || '').split(/\s+/).filter(Boolean)),
        contains: (c) => this.classList._set.has(c),
        toggle: (c, f) => {
          const on = f === undefined ? !this.classList._set.has(c) : !!f;
          if (on) this.classList._set.add(c);
          else this.classList._set.delete(c);
          return on;
        },
        add: (c) => this.classList._set.add(c),
        remove: (c) => this.classList._set.delete(c)
      };
      this.children = [];
      this.parentNode = null;
      this.listeners = {};
      this.textContent = '';
      this._html = '';
    }
    setAttribute(k, v) { this.attributes[k] = String(v); if (k === 'id') this.id = String(v); }
    getAttribute(k) { return Object.prototype.hasOwnProperty.call(this.attributes, k) ? this.attributes[k] : null; }
    hasAttribute(k) { return Object.prototype.hasOwnProperty.call(this.attributes, k); }
    addEventListener(type, fn) {
      if (!this.listeners[type]) this.listeners[type] = [];
      this.listeners[type].push(fn);
    }
    dispatchEvent(ev) {
      const event = { target: this, ...ev };
      let cur = this;
      while (cur) {
        (cur.listeners[event.type] || []).forEach((fn) => fn.call(cur, event));
        cur = cur.parentNode;
      }
    }
    closest(sel) {
      const m = sel.match(/^\[([^\]]+)\]$/);
      if (!m) return null;
      let cur = this;
      while (cur) {
        if (cur.hasAttribute(m[1])) return cur;
        cur = cur.parentNode;
      }
      return null;
    }
    set innerHTML(html) {
      this._html = String(html || '');
      this.children = [];
      const stack = [this];
      const tagRe = /<\/?([a-zA-Z0-9-]+)([^>]*)>/g;
      let match;
      while ((match = tagRe.exec(this._html)) !== null) {
        const full = match[0];
        const tag = match[1].toUpperCase();
        const attrRaw = match[2] || '';
        if (full.startsWith('</')) {
          if (stack.length > 1) stack.pop();
          continue;
        }
        const attrs = {};
        const attrRe = /([a-zA-Z0-9_-]+)(?:="([^"]*)")?/g;
        let am;
        while ((am = attrRe.exec(attrRaw)) !== null) {
          attrs[am[1]] = am[2] !== undefined ? am[2] : '';
        }
        const child = new MiniEl(tag, attrs);
        child.parentNode = stack[stack.length - 1];
        stack[stack.length - 1].children.push(child);
        if (!['INPUT', 'BR', 'HR', 'IMG'].includes(tag) && !full.endsWith('/>')) {
          stack.push(child);
        }
      }
    }
    get innerHTML() { return this._html; }
    _walk(out = []) {
      for (const c of this.children) {
        out.push(c);
        c._walk(out);
      }
      return out;
    }
    querySelectorAll(sel) {
      const all = this._walk([]);
      const parts = sel.split(',').map((s) => s.trim()).filter(Boolean);
      return all.filter((el) => parts.some((p) => {
        const attrMatch = p.match(/^(?:[a-zA-Z0-9_-]+)?\[([a-zA-Z0-9_-]+)(?:="([^"]*)")?\]$/);
        if (attrMatch) {
          const [, k, v] = attrMatch;
          if (!el.hasAttribute(k)) return false;
          return v === undefined ? true : el.getAttribute(k) === v;
        }
        const idSpaceInp = p.match(/^#([a-zA-Z0-9_-]+)\s+input$/);
        if (idSpaceInp) {
          if (el.nodeName !== 'INPUT') return false;
          let cur = el.parentNode;
          while (cur) { if (cur.id === idSpaceInp[1]) return true; cur = cur.parentNode; }
          return false;
        }
        return false;
      }));
    }
    querySelector(sel) { return this.querySelectorAll(sel)[0] || null; }
  }

  const rootEl = new MiniEl('DIV', { id: 'rkp-incentive-formula' });
  const invalidatedFns = [];
  let workRulesState = {
    updatedAt: '2026-12-10T00:00:00Z',
    incentiveComponentRules: pureSlice.rhDefaultIncentiveComponentRules()
  };
  let remoteFormulaResponse = {
    ok: true,
    config: {
      meal_other: 20000,
      meal_ob: 10000,
      transport_daily: 15385,
      transport_cap: 400000,
      transport_threshold: 25,
      phone_daily: 3846,
      phone_cap: 100000,
      phone_threshold: 25,
      eligibility: {
        meal_requires_on_time: true,
        meal_exclude_outside: true,
        meal_saturday_only_field_leads: true,
        transport_exclude_outside: true,
        phone_include_outside: true,
        outside_accept_either_event: true,
        outside_requires_clock_in: false,
        outside_ignore_late_early: true,
        standby_as_outside: true,
        piket_paid: true
      },
      outside_rates: { 'AREA 1': { SS: 57692 } },
      component_rules: pureSlice.rhDefaultIncentiveComponentRules()
    }
  };
  let resolveFormulaFetch = null;
  let empList = [{ nik: 'RH01', nama: 'Andi Staff', jobCode: 'STAFF', branch: 'SURABAYA' }];

  const ctx = {
    window: {},
    console,
    Intl,
    Date,
    Math,
    Number,
    String,
    Array,
    Object,
    Set,
    Map,
    JSON,
    Promise,
    confirm: () => true,
    rkToast: () => {},
    canEditMasterData: () => true,
    escH: (s) => String(s == null ? '' : s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c])),
    rhAttachTableSearch: () => {},
    rhRefreshAllSearchableSelects: () => {},
    rhInvalidateIncentiveRecapCache: () => {},
    rhReadInvalidateByFn: (pat) => invalidatedFns.push(String(pat)),
    rhFormatDateDmy: (s) => String(s || ''),
    rhNormalizeAreaDisplay: (s) => String(s || ''),
    rhResolveStandardAttendanceCode: () => 'H',
    rhIsFlexibleFieldAttendance: () => false,
    titleCasePrintName: (s) => String(s || ''),
    RH_INCENTIVE_JOB_CODES: pureSlice.RH_INCENTIVE_JOB_CODES,
    RH_INCENTIVE_COMPONENT_DEFS: pureSlice.RH_INCENTIVE_COMPONENT_DEFS,
    RH_INCENTIVE_COMPONENT_KEYS: pureSlice.RH_INCENTIVE_COMPONENT_KEYS,
    rhDefaultIncentiveComponentRules: pureSlice.rhDefaultIncentiveComponentRules,
    rhNormalizeIncentiveComponentRules: pureSlice.rhNormalizeIncentiveComponentRules,
    rhResolveIncentiveComponentEligible: pureSlice.rhResolveIncentiveComponentEligible,
    RK_DESK_BRANCH_CACHE: ['SURABAYA', 'PASURUAN'],
    empUI: { fullList: empList },
    empCurrentList: () => empList,
    empNormalize: (e) => e,
    empFind: (nik) => empList.find((e) => e.nik === nik) || null,
    syncEmpDirectory: () => Promise.resolve(empList),
    rpcOptional: (fn) => {
      if (fn === 'hr_get_incentive_formula') {
        if (resolveFormulaFetch) return new Promise((res) => { resolveFormulaFetch = () => res(remoteFormulaResponse); });
        return Promise.resolve(remoteFormulaResponse);
      }
      return Promise.resolve({ ok: true });
    },
    rhWorkRules: {
      get: () => workRulesState,
      load: () => Promise.resolve(workRulesState),
      save: (next) => { workRulesState = next; return Promise.resolve({ ok: true, remoteSynced: true, rules: next }); }
    },
    document: {
      activeElement: null,
      getElementById: (id) => {
        if (id === 'rkp-incentive-formula') return rootEl;
        return rootEl._walk([]).find((el) => el.id === id) || null;
      },
      querySelector: () => null,
      querySelectorAll: () => []
    }
  };
  ctx.window = ctx;
  vm.runInNewContext(indexHtml.slice(formulaStart, formulaEnd), ctx);

  // 1. Render and let initial load finish
  ctx.renderIncentiveFormulaPage();
  await new Promise((r) => setTimeout(r, 10));

  const compWrap = rootEl._walk([]).find((el) => el.id === 'rkFormulaCompRulesBody');
  assert.ok(compWrap, 'Expected #rkFormulaCompRulesBody');

  // 2. Toggle MEAL enabled checkbox off -> must persist in state and DOM
  const mealEnable = compWrap.querySelector('input[data-comp-enabled="MEAL"]');
  assert.equal(mealEnable.checked, true);
  mealEnable.checked = false;
  mealEnable.dispatchEvent({ type: 'change' });
  assert.equal(ctx.formulaComponentRulesState().MEAL.enabled, false);
  assert.equal(compWrap.querySelector('input[data-comp-enabled="MEAL"]').checked, false);

  // 3. Re-enable MEAL, switch mode to ONLY_SELECTED, check STAFF jobCode, add & remove employee
  compWrap.querySelector('input[data-comp-enabled="MEAL"]').checked = true;
  compWrap.querySelector('input[data-comp-enabled="MEAL"]').dispatchEvent({ type: 'change' });
  const mealMode = compWrap.querySelector('select[data-comp-mode="MEAL"]');
  mealMode.value = 'ONLY_SELECTED';
  mealMode.dispatchEvent({ type: 'change' });
  assert.equal(ctx.formulaComponentRulesState().MEAL.mode, 'ONLY_SELECTED');

  const staffChk = compWrap.querySelectorAll('input[data-comp-job="MEAL"]').find((c) => c.value === 'STAFF');
  staffChk.checked = true;
  staffChk.dispatchEvent({ type: 'change' });
  assert.ok(ctx.formulaComponentRulesState().MEAL.jobCodes.includes('STAFF'));
  assert.equal(
    compWrap.querySelectorAll('input[data-comp-job="MEAL"]').find((c) => c.value === 'STAFF').checked,
    true
  );

  const addInc = compWrap.querySelector('select[data-comp-add-emp="MEAL"]');
  addInc.value = 'RH01';
  addInc.dispatchEvent({ type: 'change' });
  assert.deepEqual(Array.from(ctx.formulaComponentRulesState().MEAL.includeEmployees), ['RH01']);

  const delBtn = compWrap.querySelector('[data-comp-emp-remove="MEAL"]');
  assert.ok(delBtn);
  delBtn.dispatchEvent({ type: 'click' });
  assert.deepEqual(Array.from(ctx.formulaComponentRulesState().MEAL.includeEmployees), []);

  // 4. Toggle top logic-gate checkboxes (#rkFormulaSecRules) and verify formulaConfigFromForm()
  const mealOnTime = rootEl._walk([]).find((el) => el.id === 'rkFormulaMealOnTime');
  const satFieldLeads = rootEl._walk([]).find((el) => el.id === 'rkFormulaMealSatFieldLeads');
  const eitherEvent = rootEl._walk([]).find((el) => el.id === 'rkFormulaOutsideEitherEvent');
  mealOnTime.checked = false;
  mealOnTime.dispatchEvent({ type: 'change' });
  satFieldLeads.checked = false;
  satFieldLeads.dispatchEvent({ type: 'change' });
  eitherEvent.checked = false;
  eitherEvent.dispatchEvent({ type: 'change' });

  const builtCfg = ctx.formulaConfigFromForm();
  assert.equal(builtCfg.eligibility.meal_requires_on_time, false);
  assert.equal(builtCfg.eligibility.meal_saturday_only_field_leads, false);
  assert.equal(builtCfg.eligibility.outside_accept_either_event, false);
  assert.equal(builtCfg.component_rules.MEAL.mode, 'ONLY_SELECTED');
  assert.ok(builtCfg.component_rules.MEAL.jobCodes.includes('STAFF'));

  // 5. Non-forced background loadIncentiveFormula(false) must NOT overwrite dirty user edits
  await ctx.loadIncentiveFormula(false);
  assert.equal(ctx.incentiveUI.formulaDirty, true);
  assert.equal(ctx.formulaComponentRulesState().MEAL.mode, 'ONLY_SELECTED');
  assert.equal(rootEl._walk([]).find((el) => el.id === 'rkFormulaMealOnTime').checked, false);

  // 6. Forced loadIncentiveFormula(true) invalidates hr_get_incentive_formula cache and restores server state
  await ctx.loadIncentiveFormula(true);
  assert.ok(invalidatedFns.some((s) => s.includes('hr_get_incentive_formula')));
  assert.equal(ctx.incentiveUI.formulaDirty, false);
  assert.equal(ctx.formulaComponentRulesState().MEAL.mode, 'ALL_EXCEPT');
  assert.equal(rootEl._walk([]).find((el) => el.id === 'rkFormulaMealOnTime').checked, true);
});

test('Segmen 30: Reimbursement requester identity/photo consistency, mobile Superadmin /dashboard route, and CSS isolation hold', () => {
  // 1. Live SQL migration contains all 6 updated RPCs with requester identity & photo versions
  const sql30 = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261220_reimbursement_identity_and_photo_consistency.sql'),
    'utf8'
  );
  [
    'hr_get_my_reimbursement_requests',
    'admin_get_reimbursement_records',
    'hr_get_pending_reimbursement_approvals',
    'rh_get_pending_cancellation_approvals',
    'hr_get_reimbursement_recap',
    'hr_get_pending_reimbursement_tracking',
    'rh_inc_component_eligible',
    'face_photo_ver',
    'facePhotoVer',
    'approval_line_name',
    'manager_approver_name',
    'hr_approver_name',
    '20261220_reimbursement_identity_and_photo_consistency'
  ].forEach((token) => {
    assert.ok(sql30.includes(token), `SQL migration missing expected symbol: ${token}`);
  });

  // 2. Dashboard entrypoint, Express routing, SW navigation, and viewport preservation
  const dashHtml = fs.readFileSync(path.join(ROOT, 'dashboard/index.html'), 'utf8');
  const serverJs = fs.readFileSync(path.join(ROOT, 'server.js'), 'utf8');
  const expectedViewport = 'width=device-width, initial-scale=1.0, viewport-fit=cover, interactive-widget=resizes-content';
  assert.ok(indexHtml.includes(expectedViewport), 'index.html viewport meta must stay intact');
  assert.ok(dashHtml.includes(expectedViewport), 'dashboard/index.html viewport meta must match exactly');
  assert.match(dashHtml, /rh_dashboard_route/);
  assert.match(dashHtml, /\.\.\/\?rh_dashboard=1/);
  assert.match(serverJs, /\/dashboard/);
  assert.match(serverJs, /no-cache, no-store, must-revalidate/);
  assert.match(swJs, /function isDashboardNavigation\(/);
  assert.match(swJs, /isDashboardNavigation\(request\.url\)/);

  // 3. Reimbursement identity/photo enrichment helpers (User + Approver, non-bleeding preferSelf guard)
  const faceStart = indexHtml.indexOf('function faceVerOf(nik)');
  const faceEnd = indexHtml.indexOf('function applyUiConfig(', faceStart);
  assert.ok(faceStart > 0 && faceEnd > faceStart);
  const faceVerCode = indexHtml.slice(faceStart, faceEnd);

  const enrichStart = indexHtml.indexOf('function rhLookupEmployeeByNik(nik)');
  const enrichEnd = indexHtml.indexOf('var RH_REIMBURSEMENT_STATE =', enrichStart);
  assert.ok(enrichStart > 0 && enrichEnd > enrichStart);
  const enrichCode = indexHtml.slice(enrichStart, enrichEnd);

  const detailStart = indexHtml.indexOf('function reimbursementStatusPresentation(');
  const detailEnd = indexHtml.indexOf('window.buildReimbursementApprovalDetail=buildReimbursementApprovalDetail;', detailStart);
  assert.ok(detailStart > 0 && detailEnd > detailStart);
  const detailCode = indexHtml.slice(detailStart, detailEnd);

  const ctx = {
    window: null,
    S: {
      user: {
        nik: 'ST 250101',
        nama: 'SUPERADMIN UTAMA',
        role: 'SUPERADMIN',
        employee: { nik: 'ST 250101', job_code: 'SUPERADMIN', branch: 'PUSAT', facePhotoVer: 4 }
      },
      myDescriptorVer: 4
    },
    DATA: {
      empList: [
        { employee_id: 'ST 260803', nama: 'CITRA DEVI AFRINAL', job_code: 'HYBRID', branch: 'PUSAT', approval_line_id: 'SPV01', face_photo_ver: 2 },
        { employee_id: 'SPV01', nama: 'FLORENCIA IRENA', job_code: 'SUPERVISOR', branch: 'PUSAT', face_photo_ver: 3 }
      ],
      karList: [],
      team: [],
      faceVer: { 'ST 260803': 2, 'SPV01': 3 }
    },
    rhFormatDateTimeDmy: (v, opts) => (v ? String(v) : (opts && opts.fallback) || '—'),
    rhNormalizeCancelState: () => ({
      isCancelled: false,
      isCancelPending: false,
      isCancelPendingAtasan: false,
      isCancelPendingHr: false,
      isCancelRequested: false,
      cancelStatus: '',
      cancelReason: '',
      cancelAtasanNote: '',
      cancelHrNote: ''
    }),
    reimbursementAttachmentPath: () => '',
    rhCanDirectCancelReimbursement: () => false,
    rhCanRequestCancelReimbursement: () => false,
    tlItem: (tone, label, sub) => `<div class="tl-item ${tone}"><b>${label}</b><small>${sub || ''}</small></div>`,
    esc: (s) => String(s == null ? '' : s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c])),
    initials: (n) => {
      const p = String(n || '').trim().split(/\s+/).filter(Boolean);
      return p.length >= 2 ? (p[0][0] + p[1][0]).toUpperCase() : (p[0] ? p[0].slice(0, 2).toUpperCase() : 'R');
    },
    faceWrap: (nik, nama, ver) => ` data-facenik="${nik}" data-facename="${nama}" data-facever="${ver || 0}"`,
    avaInner: (nik, nama) => String(nama || '').slice(0, 2).toUpperCase(),
    tglID: (s) => String(s || '—'),
    reimbursementMoney: (v) => 'Rp ' + Number(v || 0).toLocaleString('id-ID'),
    console,
    Math,
    Number,
    String,
    Array,
    Object
  };
  ctx.window = ctx;
  vm.runInNewContext(faceVerCode + '\n' + enrichCode + '\n' + detailCode, ctx);

  // Case-insensitive faceVer lookup
  assert.equal(ctx.faceVerOf('st 260803'), 2);
  assert.equal(ctx.rhResolveFaceVer('st 260803', 0), 2);

  // User own row missing employee metadata (e.g. legacy payload) -> enriched via preferSelf: true
  ctx.S.user = {
    nik: 'ST 260803',
    nama: 'CITRA DEVI AFRINAL',
    role: 'KARYAWAN',
    employee: { nik: 'ST 260803', job_code: 'HYBRID', branch: 'PUSAT', facePhotoVer: 2 }
  };
  ctx.S.myDescriptorVer = 2;
  const enrichedOwn = ctx.rhEnrichReimbursementRow(
    { id: 'RMB-48285CDE1D8B4DF19919', employee_name: 'Karyawan', request_date: '2026-12-11', status: 'DITOLAK_ATASAN' },
    { preferSelf: true }
  );
  assert.equal(enrichedOwn.employee_id, 'ST 260803');
  assert.equal(enrichedOwn.employee_name, 'CITRA DEVI AFRINAL');
  assert.equal(enrichedOwn.face_photo_ver, 2);

  // Approver viewing another employee's row with preferSelf: false -> never bleeds S.user!
  ctx.S.user = {
    nik: 'ST 250101',
    nama: 'SUPERADMIN UTAMA',
    role: 'SUPERADMIN',
    employee: { nik: 'ST 250101', facePhotoVer: 4 }
  };
  ctx.S.myDescriptorVer = 4;
  const enrichedOther = ctx.rhEnrichReimbursementRow(
    { id: 'RMB-48285CDE1D8B4DF19919', employee_id: 'st 260803', status: 'PENDING_HR', manager_approval_by: 'spv01', manager_approval_at: '2026-12-11T10:00:00Z' },
    { preferSelf: false }
  );
  assert.equal(enrichedOther.employee_id, 'ST 260803');
  assert.equal(enrichedOther.employee_name, 'CITRA DEVI AFRINAL');
  assert.equal(enrichedOther.manager_approver_name, 'FLORENCIA IRENA');
  assert.equal(enrichedOther.face_photo_ver, 2);

  // Unknown external row with preferSelf: false -> never bleeds S.user!
  const unknownRow = ctx.rhEnrichReimbursementRow({ id: 'RMB-X', category: 'TRANSPORT', amount: 50000 }, { preferSelf: false });
  assert.equal(unknownRow.employee_id || '', '');
  assert.equal(unknownRow.employee_name || '', '');

  // Rendered detail HTML displays real requester identity, NIK, face avatar attrs, and timeline name (no Karyawan / K fallback)
  const detailHtml = ctx.buildReimbursementApprovalDetail(
    {
      id: 'RMB-48285CDE1D8B4DF19919',
      employee_id: 'ST 260803',
      employee_name: 'Karyawan',
      category: 'TRANSPORT',
      request_date: '2026-12-11',
      amount: 63600,
      over_budget_amount: 0,
      note: 'Meeting dengan client',
      status: 'DITOLAK_ATASAN',
      manager_note: 'Rp. 15.700',
      created_at: '2026-12-11T21:44:00Z'
    },
    'RMB-48285CDE1D8B4DF19919',
    false
  );
  assert.ok(detailHtml.includes('CITRA DEVI AFRINAL'));
  assert.ok(detailHtml.includes('ST 260803'));
  assert.ok(detailHtml.includes('data-facenik="ST 260803"'));
  assert.ok(detailHtml.includes('data-facever="2"'));
  assert.ok(detailHtml.includes('Diajukan oleh CITRA DEVI AFRINAL'));
  assert.ok(!detailHtml.includes('Diajukan oleh Karyawan'));

  // 4. Mobile Superadmin /dashboard controller, drawer DOM, and strict CSS isolation
  assert.match(indexHtml, /id="rkSideBackdrop"/);
  assert.match(indexHtml, /id="rkMenuToggle"/);
  assert.match(indexHtml, /function rhIsDashboardRouteActive\(/);
  assert.match(indexHtml, /function setMobileDeskDrawer\(/);
  assert.match(indexHtml, /Akses dashboard khusus Superadmin\./);
  assert.match(indexHtml, /id="rh-mobile-superadmin-dashboard-css"/);
  assert.ok(indexHtml.includes('body:not(.rh-mobile-desk) #rkDashActionShade'));
  assert.ok(indexHtml.includes('body:not(.rh-mobile-desk) #rkAttPhotoShade'));
  assert.ok(indexHtml.includes('body:not(.rh-mobile-desk) #rkAttApprovalShade'));

  // No un-scoped .rk-pill / .rk-mini rules left without body.rh-desk-on in the main desktop console block
  const deskCssIdx = indexHtml.indexOf('/* ---------- Konsol HR/Admin (desktop saja) ---------- */');
  const deskCssEnd = indexHtml.indexOf('<div id="rhDesk"', deskCssIdx);
  const deskCssSlice = indexHtml.slice(deskCssIdx, deskCssEnd);
  assert.ok(!/^\s*\.rk-(?:pill|mini|btn|top|side|main)\b/m.test(deskCssSlice), 'Console CSS rules must remain scoped under body.rh-desk-on');
});

test('Segmen 31: Cetak Reimbursement per-person 6-5 calendar table & flexible System Settings rules hold', () => {
  // 1. Default & flexible reimbursement print rules + work-rules normalization
  const printRulesCtx = loadSlice(
    'function rhNormTextTokenList(',
    'var RH_PDF_SLIP_COMPONENTS ='
  );
  const reimPrintSliceStart = indexHtml.indexOf('function rhDefaultReimbursementPrintRules(');
  const reimPrintSliceEnd = indexHtml.indexOf('function rhDefaultWorkRules(', reimPrintSliceStart);
  assert.ok(reimPrintSliceStart > 0 && reimPrintSliceEnd > reimPrintSliceStart);
  const rulesCoreStart = indexHtml.indexOf('function rhIsActiveEmployee(');
  const rulesCoreCode = indexHtml.slice(rulesCoreStart, reimPrintSliceEnd);

  const wrCtx = {
    window: null,
    console,
    Math,
    Number,
    String,
    Array,
    Object,
    Set,
    Map,
    JSON,
    Date,
    rhNormTextTokenList: printRulesCtx.rhNormTextTokenList
  };
  wrCtx.window = wrCtx;
  vm.runInNewContext(rulesCoreCode, wrCtx);

  const defRules = wrCtx.rhDefaultReimbursementPrintRules();
  assert.deepEqual(JSON.parse(JSON.stringify(defRules)), {
    jobCodes: ['HYBRID', 'WFA'],
    includeEmployees: [],
    excludeEmployees: []
  });

  // Explicitly clearing jobCodes must remain empty rather than reverting to default
  const emptyJobsNorm = wrCtx.rhNormalizeReimbursementPrintRules({ jobCodes: [], includeEmployees: ['pm01'], excludeEmployees: [] });
  assert.deepEqual(JSON.parse(JSON.stringify(emptyJobsNorm)), {
    jobCodes: [],
    includeEmployees: ['PM01'],
    excludeEmployees: []
  });

  const sampleEmployees = [
    { nik: 'HY01', nama: 'Budi Hybrid', job_code: 'HYBRID', branch: 'SURABAYA', status_akun: 'AKTIF' },
    { nik: 'WF01', nama: 'Sari WFA', job_code: 'WFA', branch: 'JAKARTA', status_akun: 'AKTIF' },
    { nik: 'PM01', nama: 'Andi PM', job_code: 'PM', branch: 'PASURUAN', status_akun: 'AKTIF' },
    { nik: 'ST01', nama: 'Dina Staff', job_code: 'STAFF', branch: 'SURABAYA', status_akun: 'AKTIF' },
    { nik: 'HY99', nama: 'Eks Hybrid', job_code: 'HYBRID', branch: 'SURABAYA', status_akun: 'NONAKTIF', deactivated_at: '2026-10-01' }
  ];

  // Default selects only active HYBRID & WFA
  const selectedDefault = wrCtx.rhSelectReimbursementPrintEmployees(sampleEmployees, defRules, [], 'ALL');
  assert.deepEqual(
    JSON.parse(JSON.stringify(selectedDefault.map((e) => e.nik))),
    ['HY01', 'WF01']
  );

  // Flexible add/remove: exclude WF01, include PM01, and also support adding job code PM
  const customRules = wrCtx.rhNormalizeReimbursementPrintRules({
    jobCodes: ['HYBRID', 'WFA'],
    includeEmployees: ['pm01'],
    excludeEmployees: ['wf01']
  });
  const selectedCustom = wrCtx.rhSelectReimbursementPrintEmployees(sampleEmployees, customRules, [], 'ALL');
  assert.deepEqual(
    JSON.parse(JSON.stringify(selectedCustom.map((e) => e.nik))),
    ['PM01', 'HY01']
  );

  // Single-employee override still returns the chosen employee
  const selectedSingle = wrCtx.rhSelectReimbursementPrintEmployees(sampleEmployees, customRules, [], 'ST01');
  assert.deepEqual(
    JSON.parse(JSON.stringify(selectedSingle.map((e) => e.nik))),
    ['ST01']
  );

  // 2. Per-person 6th-to-5th calendar model fills every day & separates per person
  const reimbCtx = loadSlice(
    'function rhBuildReimbursementPrintModel(',
    'function saveIncentiveUnderpayment('
  );
  const sampleReqs = [
    { employee_id: 'HY01', employee_name: 'Budi Hybrid', status: 'DISETUJUI', category: 'ENTERTAIN', request_date: '2026-11-10', note: 'Lunch Klien 1', amount: 300000, over_budget_amount: 0 },
    { employee_id: 'HY01', employee_name: 'Budi Hybrid', status: 'DISETUJUI', category: 'ENTERTAIN', request_date: '2026-11-10', note: 'Coffee Klien 2', amount: 150000, over_budget_amount: 50000 },
    { employee_id: 'HY01', employee_name: 'Budi Hybrid', status: 'DISETUJUI', category: 'TRANSPORT', request_date: '2026-11-10', note: 'Tol', amount: 80000, over_budget_amount: 0 },
    { employee_id: 'HY01', employee_name: 'Budi Hybrid', status: 'DITOLAK', category: 'TRANSPORT', request_date: '2026-11-12', note: 'Ignored', amount: 50000, over_budget_amount: 0 }
  ];
  const perPersonModel = reimbCtx.rhBuildReimbursementPrintModel(sampleReqs, {
    perPerson: true,
    periodStart: '2026-11-06',
    periodEnd: '2026-12-05',
    employees: selectedDefault
  });
  assert.equal(perPersonModel.mode, 'PER_PERSON');
  assert.equal(perPersonModel.dates.length, 30);
  assert.equal(perPersonModel.dates[0], '2026-11-06');
  assert.equal(perPersonModel.dates[29], '2026-12-05');
  assert.equal(perPersonModel.persons.length, 2);

  // Person 1 (HY01): 29 single days + 1 double-item day (2026-11-10) = 31 rows
  const p1 = perPersonModel.persons[0];
  assert.equal(p1.nik, 'HY01');
  assert.equal(p1.rowSpan, 31);
  assert.equal(p1.rows[0].dateIso, '2026-11-06');
  assert.equal(p1.rows[0].entertain, null);
  assert.equal(p1.rows[0].transport, null);
  const nov10Rows = p1.rows.filter((r) => r.dateIso === '2026-11-10');
  assert.equal(nov10Rows.length, 2);
  assert.equal(nov10Rows[0].isDayFirst, true);
  assert.equal(nov10Rows[0].entertain.note, 'Coffee Klien 2');
  assert.equal(nov10Rows[0].transport.note, 'Tol');
  assert.equal(nov10Rows[1].isDayFirst, false);
  assert.equal(nov10Rows[1].entertain.note, 'Lunch Klien 1');
  assert.equal(nov10Rows[1].transport, null);
  assert.deepEqual(JSON.parse(JSON.stringify(p1.totals)), {
    entWithin: 400000,
    entOver: 50000,
    trWithin: 80000,
    trOver: 0,
    withinGrand: 480000,
    overGrand: 50000,
    totalGrand: 530000
  });

  // Person 2 (WF01): 0 approved requests, still gets full 30-day calendar table with null items
  const p2 = perPersonModel.persons[1];
  assert.equal(p2.nik, 'WF01');
  assert.equal(p2.rowSpan, 30);
  assert.equal(p2.totals.totalGrand, 0);

  // 3. System Settings & print page integration markers
  assert.match(indexHtml, /id="rkp-reimbursementprint"/);
  assert.match(indexHtml, /SETTINGS_SUBPAGES[\s\S]*'reimbursementprint'/);
  assert.match(indexHtml, /title:\s*'Cetak Reimbursement'/);
  assert.match(indexHtml, /\.rh-reimburse\+\.rh-reimburse\{page-break-before:always;break-before:page\}/);
  assert.match(indexHtml, /<td class="note is-empty">-<\/td><td class="money is-empty">-<\/td><td class="money is-empty">-<\/td>/);
});
