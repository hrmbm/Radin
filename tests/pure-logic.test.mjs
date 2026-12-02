import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const html = fs.readFileSync(new URL('../index.html', import.meta.url), 'utf8');
const sw = fs.readFileSync(new URL('../sw.js', import.meta.url), 'utf8');
const manifest = JSON.parse(fs.readFileSync(new URL('../manifest.webmanifest', import.meta.url), 'utf8'));

function extractScripts(sourceHtml) {
  const scripts = [];
  const re = /<script\b([^>]*)>([\s\S]*?)<\/script>/gi;
  let m;
  while ((m = re.exec(sourceHtml)) !== null) {
    const attrs = m[1] || '';
    const body = m[2] || '';
    if (!/\bsrc\s*=/.test(attrs) && body.trim()) {
      scripts.push({ attrs, body });
    }
  }
  return scripts;
}

function loadPureHelpersFromHtml() {
  const workRulesMatch = html.match(
    /function rhNormalizeAnnouncement[\s\S]*?function rhNormalizeWorkRules[\s\S]*?\n\}/
  );
  const fnMatch = html.match(
    /function rhShouldShowRemainingLeave[\s\S]*?function rhApplyWorkRuleRowMutation[\s\S]*?\n\}/
  );
  assert.ok(workRulesMatch, 'Work rules & announcement pure functions should exist in index.html');
  assert.ok(fnMatch, 'Pure helper functions should exist in index.html');
  const ctx = {
    RH_STANDARD_AREAS: [
      { value: 'Area 1', code: 'A1', defaultLabel: 'Area 1', standbyOk: true, sickOk: true },
      { value: 'Area 2', code: 'A2', defaultLabel: 'Area 2', standbyOk: true, sickOk: true },
      { value: 'Area 3', code: 'A3', defaultLabel: 'Area 3', standbyOk: true, sickOk: true },
      { value: 'Area 4', code: 'A4', defaultLabel: 'Area 4', standbyOk: true, sickOk: true },
      { value: 'Area lainnya', code: 'AX', defaultLabel: 'Area Lain', standbyOk: true, sickOk: true },
      { value: 'Area Sekitar', code: 'SBY', defaultLabel: 'Area Sekitar', standbyOk: false, sickOk: false }
    ]
  };
  vm.createContext(ctx);
  vm.runInContext(fnMatch[0] + '\n' + workRulesMatch[0], ctx);
  return ctx;
}

test('inline script blocks in index.html parse cleanly', () => {
  const scripts = extractScripts(html);
  assert.ok(scripts.length >= 2, 'Expected multiple inline script blocks');
  scripts.forEach((s, idx) => {
    const isModule = /type\s*=\s*["']module["']/i.test(s.attrs);
    if (isModule) {
      const stripped = s.body
        .replace(/^\s*import\s+[\s\S]*?from\s+['"][^'"]+['"];?\s*$/gm, '')
        .replace(/^\s*import\s+['"][^'"]+['"];?\s*$/gm, '');
      assert.doesNotThrow(() => new vm.Script(stripped, { filename: `inline-${idx}.mjs` }));
    } else {
      assert.doesNotThrow(() => new vm.Script(s.body, { filename: `inline-${idx}.js` }));
    }
  });
});

test('release markers, manifest, and service worker stay synchronized and standalone', () => {
  const metaReholz = html.match(/<meta name="reholz-release" content="([^"]+)">/);
  const metaApp = html.match(/<meta name="app-release" content="([^"]+)">/);
  const swExpected = sw.match(/RH_EXPECTED_HTML_RELEASE\s*=\s*'([^']+)'/);
  assert.ok(metaReholz && metaApp && swExpected);
  assert.equal(metaReholz[1], metaApp[1]);
  assert.equal(swExpected[1], metaReholz[1]);

  assert.equal(manifest.start_url, './');
  assert.equal(manifest.scope, './');
  assert.ok(!/ai\.studio|aistudio/i.test(html), 'No AI Studio coupling in index.html');
  assert.ok(!/REHOLZ WORKFORCE OVERVIEW/.test(html), 'Removed REHOLZ WORKFORCE OVERVIEW header');
  assert.ok(!/data:image\/svg\+xml/.test(html), 'Removed SVG data URI card patterns');
});

test('rhShouldShowRemainingLeave shows only when remaining leave is 0', () => {
  const { rhShouldShowRemainingLeave } = loadPureHelpersFromHtml();
  assert.equal(rhShouldShowRemainingLeave(0), true);
  assert.equal(rhShouldShowRemainingLeave('0'), true);
  assert.equal(rhShouldShowRemainingLeave(1), false);
  assert.equal(rhShouldShowRemainingLeave(12), false);
  assert.equal(rhShouldShowRemainingLeave(null), false);
  assert.equal(rhShouldShowRemainingLeave(undefined), false);
  assert.equal(rhShouldShowRemainingLeave(''), false);
  assert.equal(rhShouldShowRemainingLeave(NaN), false);
});

test('rhNormalizeDeactivateReason trims whitespace and enforces >= 3 chars', () => {
  const { rhNormalizeDeactivateReason } = loadPureHelpersFromHtml();
  assert.equal(rhNormalizeDeactivateReason('').ok, false);
  assert.equal(rhNormalizeDeactivateReason('  ab  ').ok, false);
  const valid = rhNormalizeDeactivateReason('  Mengundurkan   diri  per  akhir bulan ');
  assert.equal(valid.ok, true);
  assert.equal(valid.reason, 'Mengundurkan diri per akhir bulan');
});

test('rhApplyWorkRuleRowMutation handles area toggles and Izinkan Semua correctly', () => {
  const { rhApplyWorkRuleRowMutation } = loadPureHelpersFromHtml();
  const allAreas = ['Area 1', 'Area 2', 'Area 3', 'Area 4', 'Area lainnya', 'Area Sekitar'];
  const plain = (v) => JSON.parse(JSON.stringify(v));

  let rules = rhApplyWorkRuleRowMutation({}, '1001', 'Area 2', false, false, allAreas);
  assert.deepEqual(plain(rules['1001']), {
    mode: 'RESTRICTED',
    allowedAreas: ['Area 1', 'Area 3', 'Area 4', 'Area lainnya', 'Area Sekitar']
  });

  rules = rhApplyWorkRuleRowMutation(rules, '1001', 'Area 2', true, false, allAreas);
  assert.equal(rules['1001'], undefined);

  rules = rhApplyWorkRuleRowMutation(rules, '1001', '', false, true, allAreas);
  assert.deepEqual(plain(rules['1001']), { mode: 'RESTRICTED', allowedAreas: [] });

  rules = rhApplyWorkRuleRowMutation(rules, '1001', '', true, true, allAreas);
  assert.equal(rules['1001'], undefined);
});

test('rhNormalizeDeactivateReason validates date, category dropdown, and note payload', () => {
  const { rhNormalizeDeactivateReason } = loadPureHelpersFromHtml();
  assert.equal(rhNormalizeDeactivateReason({ date: '', category: 'PHK', note: 'Alasan cukup' }).ok, false);
  assert.equal(rhNormalizeDeactivateReason({ date: '2026-11-29', category: 'InvalidCat', note: 'Alasan cukup' }).ok, false);
  assert.equal(rhNormalizeDeactivateReason({ date: '2026-11-29', category: 'Mengundurkan diri', note: 'ok' }).ok, false);
  const res = rhNormalizeDeactivateReason({ date: '2026-11-29', category: 'Habis Kontrak', note: '  Kontrak   tidak  diperpanjang ' });
  assert.equal(res.ok, true);
  assert.equal(res.date, '2026-11-29');
  assert.equal(res.category, 'Habis Kontrak');
  assert.equal(res.note, 'Kontrak tidak diperpanjang');
  assert.match(res.reason, /Habis Kontrak.*2026-11-29.*Kontrak tidak diperpanjang/);
});

test('rhFormatPendingTrackingDisplay normalizes Area Sekitar and distinguishes Dinas Luar, Standby, and Piket', () => {
  const { rhFormatPendingTrackingDisplay } = loadPureHelpersFromHtml();
  const std = rhFormatPendingTrackingDisplay({
    kind: 'ABSENSI',
    kind_label: 'Presensi',
    detail: '[[RHATT=SDL]] Surabaya dan sekitarnya [[RHAREA=SBY]]',
    branch: 'Surabaya & sekitarnya'
  });
  assert.equal(std.kindLabel, 'Presensi · Standby');
  assert.equal(std.detail, 'Area Sekitar');
  assert.equal(std.branch, 'Area Sekitar');

  const pkt = rhFormatPendingTrackingDisplay({
    kind: 'ABSENSI',
    kind_label: 'Presensi',
    detail: '[[RHATT=PIKET]] Shift Piket Pagi'
  });
  assert.equal(pkt.kindLabel, 'Presensi · Piket');
  assert.equal(pkt.detail, 'Shift Piket Pagi');

  const dl = rhFormatPendingTrackingDisplay({
    kind: 'ABSENSI',
    kind_label: 'Presensi',
    detail: 'Dinas Luar · Surabaya dan sekitarnya',
    outside_location: true
  });
  assert.equal(dl.kindLabel, 'Presensi · Dinas Luar');
  assert.equal(dl.detail, 'Dinas Luar · Area Sekitar');
});

test('legacy placeholder markup, dummy names, and stale functions are completely removed', () => {
  assert.ok(!/id=["']desktopSidebar["']/.test(html), 'No #desktopSidebar in HTML');
  assert.ok(!/id=["']desktopTopbar["']/.test(html), 'No #desktopTopbar in HTML');
  assert.ok(!/Samsul Hariyadi/i.test(html), 'No Samsul Hariyadi dummy account');
  assert.ok(!/DIANA ANITA SARI/i.test(html), 'No DIANA ANITA SARI dummy account');
  assert.ok(!/NATHANIA DEVI K/i.test(html), 'No NATHANIA DEVI K dummy account');
  assert.ok(!/function\s+syncDesktopNav\b/.test(html), 'No syncDesktopNav function');
  assert.ok(!/function\s+showHrPlaceholder\b/.test(html), 'No showHrPlaceholder function');
});

test('Superadmin reimbursement access, desktop notif exports, and iPhone camera/PWA guards are present', () => {
  const hybridStart = html.indexOf('function rhIsHybridUser()');
  assert.ok(hybridStart >= 0, 'rhIsHybridUser function exists');
  const hybridSnippet = html.slice(hybridStart, hybridStart + 200);
  assert.match(hybridSnippet, /rhReimbursementCanSubmitUser/);
  const helperStart = html.indexOf('function rhReimbursementCanSubmitUser(');
  assert.ok(helperStart >= 0, 'rhReimbursementCanSubmitUser function exists');
  const helperSnippet = html.slice(helperStart, helperStart + 500);
  assert.match(helperSnippet, /'SUPERADMIN'/);
  assert.match(helperSnippet, /isSuperadmin/);
  assert.ok(html.includes('reimbursementRequestIsPending: reimbursementRequestIsPending,'));
  assert.ok(html.includes('localNotifs: localNotifs'));
  assert.ok(html.includes('<meta name="apple-mobile-web-app-status-bar-style" content="default">'));
  const camStart = html.indexOf('.cam-wrap video {');
  assert.ok(camStart >= 0, '.cam-wrap video CSS exists');
  const camSnippet = html.slice(camStart, camStart + 300);
  assert.match(camSnippet, /position:\s*absolute/);
  assert.match(camSnippet, /object-fit:\s*cover/);
  assert.ok(html.includes('id="rhDeactivateDate"'));
  assert.ok(html.includes('id="rhDeactivateCategory"'));
  assert.ok(html.includes('id="rhDeactivateReason"'));
  assert.ok(html.includes("if (p === 'reimbursement') p = 'reimbursementRequest';"));
  assert.ok(html.includes("else goPage('reimbursementRequest');"));
  assert.ok(html.includes("RH_LOG_ACTIVITY_DEDUPE"));
  assert.ok(html.includes("hr_get_reimbursement_balance") || html.includes("hr_get_my_reimbursement_balance"));
});

test('rhReimbursementCanSubmitUser allows HYBRID and non-Hybrid SUPERADMIN, blocks ADMIN', () => {
  const { rhReimbursementCanSubmitUser } = loadPureHelpersFromHtml();
  assert.equal(rhReimbursementCanSubmitUser({ role: 'KARYAWAN', job_code: 'HYBRID' }), true);
  assert.equal(rhReimbursementCanSubmitUser({ role: 'SUPERADMIN', job_code: 'DIR' }), true);
  assert.equal(rhReimbursementCanSubmitUser({ role: 'SUPERADMIN', job_code: '' }), true);
  assert.equal(rhReimbursementCanSubmitUser({ role: 'SUPERADMIN', employee: { job_code: 'MGR' } }), true);
  assert.equal(rhReimbursementCanSubmitUser({ role: 'KARYAWAN', job_code: 'STAFF' }), false);
  assert.equal(rhReimbursementCanSubmitUser({ role: 'ADMIN', job_code: 'HYBRID' }), false);
  assert.equal(rhReimbursementCanSubmitUser(null), false);
});

test('rhCanActReimbursementRow supports non-Hybrid Superadmin requests for ATASAN and HR stages without self-approval', () => {
  const { rhCanActReimbursementRow } = loadPureHelpersFromHtml();
  const atasanRow = {
    employee_id: 'DIR01',
    job_code: 'DIR',
    status: 'PENDING_ATASAN',
    pending_stage: 'ATASAN',
    approval_line_id: 'AT01'
  };
  assert.equal(rhCanActReimbursementRow(atasanRow, { nik: 'AT01', role: 'KARYAWAN' }), true);
  assert.equal(rhCanActReimbursementRow(atasanRow, { nik: 'AT01', role: 'SUPERADMIN' }), true);
  assert.equal(rhCanActReimbursementRow(atasanRow, { nik: 'DIR01', role: 'SUPERADMIN' }), false);
  assert.equal(rhCanActReimbursementRow(atasanRow, { nik: 'OTHER', role: 'KARYAWAN' }), false);
  assert.equal(rhCanActReimbursementRow(atasanRow, { nik: 'AT01', role: 'ADMIN' }), false);

  const hrRow = {
    employee_id: 'DIR01',
    job_code: 'DIR',
    status: 'PENDING_HR',
    pending_stage: 'HR',
    approval_line_id: 'AT01'
  };
  assert.equal(rhCanActReimbursementRow(hrRow, { nik: 'HR01', role: 'SUPERADMIN' }), true);
  assert.equal(rhCanActReimbursementRow(hrRow, { nik: 'DIR01', role: 'SUPERADMIN' }), false);
  assert.equal(rhCanActReimbursementRow(hrRow, { nik: 'AT01', role: 'KARYAWAN' }), false);
  assert.equal(rhCanActReimbursementRow(hrRow, { nik: 'HR01', role: 'ADMIN' }), false);
});

test('rhShouldCacheReadRpc and rhReadTtlForFnPure optimize read RPCs while keeping critical status uncached', () => {
  const { rhShouldCacheReadRpc, rhReadTtlForFnPure } = loadPureHelpersFromHtml();
  assert.equal(rhShouldCacheReadRpc('hr_get_my_reimbursement_balance'), true);
  assert.equal(rhShouldCacheReadRpc('admin_get_attendance_history'), true);
  assert.equal(rhShouldCacheReadRpc('get_karyawan_options'), true);
  assert.equal(rhShouldCacheReadRpc('hr_get_reimbursement_approval_status'), false);
  assert.equal(rhShouldCacheReadRpc('log_activity'), false);
  assert.equal(rhShouldCacheReadRpc('hr_submit_reimbursement_request'), false);

  assert.equal(rhReadTtlForFnPure('get_karyawan_options', 4000), 300000);
  assert.equal(rhReadTtlForFnPure('hr_get_app_rules', 4000), 300000);
  assert.equal(rhReadTtlForFnPure('hr_get_personal_file', 4000), 90000);
  assert.equal(rhReadTtlForFnPure('hr_get_my_reimbursement_requests', 4000), 90000);
  assert.equal(rhReadTtlForFnPure('hr_get_attendance_monitoring', 4000), 60000);
  assert.equal(rhReadTtlForFnPure('hr_get_my_reimbursement_balance', 4000), 45000);
  assert.equal(rhReadTtlForFnPure('bootstrap', 4000), 20000);
  assert.equal(rhReadTtlForFnPure('admin_get_timeoff_records', 4000), 20000);
  assert.equal(rhReadTtlForFnPure('unknown_rpc', 4000), 4000);
});

test('rhActivityLogSignature produces deterministic normalized keys for log dedupe', () => {
  const { rhActivityLogSignature } = loadPureHelpersFromHtml();
  assert.equal(
    rhActivityLogSignature('001', 'update', 'settings', 'Aturan', 'Detail', 'ok'),
    '001|UPDATE|SETTINGS|Aturan|Detail|OK'
  );
  assert.equal(
    rhActivityLogSignature('', '', '', '', '', ''),
    '|EVENT|SYSTEM|||SUCCESS'
  );
});

test('rhDefaultAreaRuleForEmployee applies department and jobcode defaults with Purchasing priority', () => {
  const { rhDefaultAreaRuleForEmployee } = loadPureHelpersFromHtml();
  const plain = (v) => JSON.parse(JSON.stringify(v));

  // Purchasing (and user typo Purcashing) closes all areas regardless of jobcode
  const purch1 = plain(rhDefaultAreaRuleForEmployee({ department: 'Purchasing', jobCode: 'STAFF' }));
  assert.equal(purch1.mode, 'RESTRICTED');
  assert.deepEqual(purch1.allowedAreas, []);

  const purch2 = plain(rhDefaultAreaRuleForEmployee({ departemen: 'Purcashing', job_code: 'MGR' }));
  assert.equal(purch2.mode, 'RESTRICTED');
  assert.deepEqual(purch2.allowedAreas, []);

  // Construction Installation SS/SM/PM => Area 1-4 & Area Sekitar
  for (const jc of ['SS', 'SM', 'PM']) {
    const ci = plain(rhDefaultAreaRuleForEmployee({ department: 'Construction Installation', jobCode: jc }));
    assert.equal(ci.mode, 'RESTRICTED');
    assert.deepEqual(ci.allowedAreas, ['Area 1', 'Area 2', 'Area 3', 'Area 4', 'Area Sekitar']);
  }

  // STAFF/MGR/HYBRID/WFA => Area Sekitar & Area lainnya
  for (const jc of ['STAFF', 'Mgr', 'Hybrid', 'WFA']) {
    const gen = plain(rhDefaultAreaRuleForEmployee({ department: 'Operasional', jobCode: jc }));
    assert.equal(gen.mode, 'RESTRICTED');
    assert.deepEqual(gen.allowedAreas, ['Area Sekitar', 'Area lainnya']);
  }

  // Other departments/jobcodes have no default restriction
  assert.equal(rhDefaultAreaRuleForEmployee({ department: 'Construction Installation', jobCode: 'TECH' }), null);
  assert.equal(rhDefaultAreaRuleForEmployee({ department: 'HRGA', jobCode: 'DIR' }), null);
});

test('rhResolveEmployeeAreaRule and rhApplyWorkRuleRowMutation handle custom overrides over defaults', () => {
  const { rhResolveEmployeeAreaRule, rhApplyWorkRuleRowMutation } = loadPureHelpersFromHtml();
  const allAreas = ['Area 1', 'Area 2', 'Area 3', 'Area 4', 'Area lainnya', 'Area Sekitar'];
  const plain = (v) => JSON.parse(JSON.stringify(v));
  const emp = { nik: '2001', department: 'Construction Installation', jobCode: 'SS' };

  const defResolved = plain(rhResolveEmployeeAreaRule({ employeeAreaRules: {} }, emp, allAreas));
  assert.equal(defResolved.mode, 'RESTRICTED');
  assert.equal(defResolved.source, 'default');
  assert.deepEqual(defResolved.allowedAreas, ['Area 1', 'Area 2', 'Area 3', 'Area 4', 'Area Sekitar']);

  // Unchecking Area 1 on a defaulted employee starts from defaultAllowedAreas, not allAreas
  let map = rhApplyWorkRuleRowMutation(
    {},
    '2001',
    'Area 1',
    false,
    false,
    allAreas,
    { hasDefaultRule: true, defaultAllowedAreas: defResolved.allowedAreas }
  );
  assert.deepEqual(plain(map['2001']), {
    mode: 'RESTRICTED',
    allowedAreas: ['Area 2', 'Area 3', 'Area 4', 'Area Sekitar']
  });

  // Toggling "Izinkan Semua" persists explicit mode ALL so default does not re-restrict it
  map = rhApplyWorkRuleRowMutation(
    map,
    '2001',
    '',
    true,
    true,
    allAreas,
    { hasDefaultRule: true, defaultAllowedAreas: defResolved.allowedAreas }
  );
  assert.deepEqual(plain(map['2001']), { mode: 'ALL', allowedAreas: [] });
  const overrideResolved = plain(rhResolveEmployeeAreaRule({ employeeAreaRules: map }, emp, allAreas));
  assert.equal(overrideResolved.mode, 'ALL');
  assert.equal(overrideResolved.source, 'custom');
  assert.deepEqual(overrideResolved.allowedAreas, allAreas);
});

test('rhPayrollPeriodForDate and rhBuildFallbackReimbursementBalance compute 6th-to-5th balance accurately', () => {
  const { rhPayrollPeriodForDate, rhBuildFallbackReimbursementBalance } = loadPureHelpersFromHtml();
  const plain = (v) => JSON.parse(JSON.stringify(v));

  assert.deepEqual(plain(rhPayrollPeriodForDate('2026-11-05')), {
    start_date: '2026-10-06',
    end_date: '2026-11-05'
  });
  assert.deepEqual(plain(rhPayrollPeriodForDate('2026-11-06')), {
    start_date: '2026-11-06',
    end_date: '2026-12-05'
  });

  const period = rhPayrollPeriodForDate('2026-11-29');
  const bal = plain(rhBuildFallbackReimbursementBalance(
    { entertain_limit: 2000000, transport_limit: 1000000 },
    [
      { category: 'ENTERTAIN', request_date: '2026-11-10', amount: 300000, status: 'DISETUJUI' },
      { category: 'ENTERTAIN', request_date: '2026-11-15', amount: 250000, status: 'PENDING_HR' },
      { category: 'ENTERTAIN', request_date: '2026-11-20', amount: 999999, status: 'DITOLAK' },
      { category: 'ENTERTAIN', request_date: '2026-10-20', amount: 500000, status: 'DISETUJUI' },
      { category: 'TRANSPORT', request_date: '2026-11-21', amount: 1500000, status: 'APPROVED' }
    ],
    period
  ));
  assert.equal(bal.ok, true);
  assert.equal(bal._fallbackFromLimits, true);
  assert.deepEqual(bal.entertain, {
    budget: 2000000,
    spent: 300000,
    pending_reserved: 250000,
    available: 1450000
  });
  assert.deepEqual(bal.transport, {
    budget: 1000000,
    spent: 1500000,
    pending_reserved: 0,
    available: 0
  });
});

test('rhBuildPersonalFileExportRows builds full 51-column Personal File export without secrets', () => {
  const { rhBuildPersonalFileExportRows } = loadPureHelpersFromHtml();
  const employees = [
    {
      nik: '1001',
      nama: 'Budi Santoso',
      department: 'Construction Installation',
      job_position: 'Site Supervisor',
      job_level: 'Supervisor',
      jobCode: 'SS',
      branch: 'Surabaya',
      employment_status: 'PERMANENT',
      status_akun: 'AKTIF',
      role: 'KARYAWAN',
      atasanId: '0002',
      face_registered: true
    }
  ];
  const extraByNik = {
    '1001': {
      profile: {
        ktp_number: '35780001',
        npwp: '12.345.678',
        gender: 'MALE',
        join_date: '2024-01-10',
        pin: '999999',
        pin_hash: 'secret-hash',
        password: 'secret-password',
        face_descriptor: '[0.1,0.2]'
      },
      family: [{ name: 'Siti', relationship: 'Istri', phone: '08111' }],
      emergencyContacts: [{ name: 'Andi', relationship: 'Kakak', phone: '08222', address: 'Jl. Melati' }],
      educationHistory: [{ qualification: 'S1', institution: 'ITS', start_date: '2016-08-01', end_date: '2020-07-01' }],
      jobHistory: [{ job_position: 'Junior SS', company: 'ReHolz', start_date: '2024-01-10' }],
      contractHistory: [{ contract_type: 'PKWTT', start_date: '2024-01-10' }]
    }
  };
  const dirByNik = { '0002': { nik: '0002', nama: 'Direktur Utama' } };

  const aoa = rhBuildPersonalFileExportRows(employees, extraByNik, dirByNik);
  assert.equal(aoa.length, 2);
  assert.equal(aoa[0].length, 51);
  assert.equal(aoa[1].length, 51);
  const serialized = JSON.stringify(aoa);
  assert.ok(!/999999|secret-hash|secret-password|0\.1,0\.2/.test(serialized), 'Must exclude sensitive fields');
  assert.equal(aoa[1][0], '1001');
  assert.equal(aoa[1][1], 'Budi Santoso');
  assert.equal(aoa[1][6], 'Laki-laki');
  assert.equal(aoa[1][22], 'SS');
  assert.equal(aoa[1][26], 'Tetap');
  assert.equal(aoa[1][31], '0002 - Direktur Utama');
  assert.equal(aoa[1][32], 'Terdaftar');
  assert.match(aoa[1][46], /Siti · Istri/);
  assert.match(aoa[1][47], /Andi · Kakak/);
  assert.match(aoa[1][48], /S1 · ITS/);
  assert.match(aoa[1][49], /Junior SS · ReHolz/);
  assert.match(aoa[1][50], /PKWTT · 2024-01-10/);
});

test('Work Rules Jobcode merge, green XLSX export button, and Superadmin balance fallback are wired in index.html', () => {
  assert.ok(html.includes('id="rkEmpExportXlsx"'), 'Green XLSX export button id exists');
  assert.ok(html.includes('id="rkRulesResetDefaultsBtn"'), 'Reset Default Area button exists');
  assert.ok(html.includes('mergePool(empUI && empUI.fullList)'), 'Work rules merges directory employees for jobcode');
  assert.ok(html.includes('syncEmpDirectory(false)'), 'renderWorkRulesPage syncs employee directory');
  assert.ok(html.includes('rhBuildFallbackReimbursementBalance(limitsData'), 'Reimbursement page uses limits fallback for Superadmin');
  assert.ok(html.includes('exportEmployeePersonalFilesXlsx'), 'exportEmployeePersonalFilesXlsx helper exists');
});

test('rhDefaultSecondaryOfficesForEmployee and rhResolveEmployeeSecondaryOffices handle PM Pasuruan default vs custom overrides', () => {
  const { rhDefaultSecondaryOfficesForEmployee, rhResolveEmployeeSecondaryOffices } = loadPureHelpersFromHtml();
  const plain = (v) => JSON.parse(JSON.stringify(v));
  const branches = ['Pasuruan', 'Surabaya'];

  // Example: M. Chadaffi (PM, Home Base Surabaya) keeps primary Surabaya and gets Pasuruan default
  const pmSby = { nik: '0021', nama: 'M. Chadaffi', jobCode: 'PM', branch: 'Surabaya' };
  assert.deepEqual(plain(rhDefaultSecondaryOfficesForEmployee(pmSby, branches)), ['Pasuruan']);
  const defRes = plain(rhResolveEmployeeSecondaryOffices({ employeeSecondaryOffices: {} }, pmSby, branches));
  assert.equal(defRes.primaryBranch, 'Surabaya');
  assert.deepEqual(defRes.secondaryBranches, ['Pasuruan']);
  assert.equal(defRes.source, 'default');
  assert.equal(defRes.isCustom, false);

  // PM already based in Pasuruan does not duplicate Pasuruan as secondary
  const pmPas = { nik: '0022', jobCode: 'PM', branch: 'Pasuruan' };
  assert.deepEqual(plain(rhDefaultSecondaryOfficesForEmployee(pmPas, branches)), []);

  // Custom override [] explicitly disables PM default without reverting
  const disabledPm = plain(rhResolveEmployeeSecondaryOffices({ employeeSecondaryOffices: { '0021': [] } }, pmSby, branches));
  assert.equal(disabledPm.primaryBranch, 'Surabaya');
  assert.deepEqual(disabledPm.secondaryBranches, []);
  assert.equal(disabledPm.source, 'custom');
  assert.equal(disabledPm.isCustom, true);

  // Non-PM defaults to none unless configured in Settings
  const staff = { nik: '0030', jobCode: 'STAFF', branch: 'Surabaya' };
  assert.deepEqual(plain(rhDefaultSecondaryOfficesForEmployee(staff, branches)), []);
  const customStaff = plain(rhResolveEmployeeSecondaryOffices({ employeeSecondaryOffices: { '0030': ['Pasuruan'] } }, staff, branches));
  assert.equal(customStaff.primaryBranch, 'Surabaya');
  assert.deepEqual(customStaff.secondaryBranches, ['Pasuruan']);
  assert.equal(customStaff.source, 'custom');
});

test('rhApplySecondaryOfficeMutation keeps primary home base immutable and persists toggles cleanly', () => {
  const { rhApplySecondaryOfficeMutation } = loadPureHelpersFromHtml();
  const plain = (v) => JSON.parse(JSON.stringify(v));

  // Primary branch cannot be toggled off or added to secondary list
  let map = rhApplySecondaryOfficeMutation({}, '0030', 'Surabaya', true, 'Surabaya', { defaultBranches: [] });
  assert.deepEqual(plain(map), {});

  // Non-PM checked for Pasuruan adds custom override
  map = rhApplySecondaryOfficeMutation(map, '0030', 'Pasuruan', true, 'Surabaya', { defaultBranches: [] });
  assert.deepEqual(plain(map), { '0030': ['Pasuruan'] });

  // Unchecking returns non-PM to default (entry removed)
  map = rhApplySecondaryOfficeMutation(map, '0030', 'Pasuruan', false, 'Surabaya', { defaultBranches: [] });
  assert.deepEqual(plain(map), {});

  // PM unchecking default Pasuruan persists explicit [] override
  let pmMap = rhApplySecondaryOfficeMutation({}, '0021', 'Pasuruan', false, 'Surabaya', { defaultBranches: ['Pasuruan'] });
  assert.deepEqual(plain(pmMap), { '0021': [] });

  // Re-checking Pasuruan for PM matches default and clears override entry
  pmMap = rhApplySecondaryOfficeMutation(pmMap, '0021', 'Pasuruan', true, 'Surabaya', { defaultBranches: ['Pasuruan'] });
  assert.deepEqual(plain(pmMap), {});
});

test('rhEvaluateMultiOfficeCheck skips outside confirmation at secondary homebase and reports nearest office when outside all', () => {
  const { rhEvaluateMultiOfficeCheck } = loadPureHelpersFromHtml();
  const sby = { branch: 'Surabaya', latitude: -7.2966, longitude: 112.7114, radius: 150, maxAccuracy: 100, isPrimary: true, isSecondary: false };
  const pas = { branch: 'Pasuruan', latitude: -7.622058, longitude: 112.709577, radius: 200, maxAccuracy: 100, isPrimary: false, isSecondary: true };

  // Clock in at Pasuruan (secondary) when primary is Surabaya -> inOffice true, outsideByBackend false
  const atPas = rhEvaluateMultiOfficeCheck({ latitude: -7.6220, longitude: 112.7096, accuracy: 20 }, true, [sby, pas]);
  assert.equal(atPas.inOffice, true);
  assert.equal(atPas.outsideByBackend, false);
  assert.equal(atPas.matchedSecondary, true);
  assert.equal(atPas.office.branch, 'Pasuruan');

  // Outside both, 500m from Surabaya (~36km from Pasuruan) -> picks Surabaya distance, not Pasuruan
  const nearSby = rhEvaluateMultiOfficeCheck({ latitude: -7.3011, longitude: 112.7114, accuracy: 15 }, true, [pas, sby]);
  assert.equal(nearSby.inOffice, false);
  assert.equal(nearSby.outsideByBackend, true);
  assert.equal(nearSby.office.branch, 'Surabaya');
  assert.ok(nearSby.distance < 1000, 'Nearest office distance should be Surabaya (< 1km)');
});

test('rhEnrichIncentiveExtraTransport preserves backend amounts and previews PM Pasuruan visits when uncomputed', () => {
  const { rhEnrichIncentiveExtraTransport } = loadPureHelpersFromHtml();
  const formula = { extra_transport_pm_pasuruan: 50000 };
  const employees = [
    { nik: '0021', nama: 'M. Chadaffi', jobCode: 'PM', branch: 'Surabaya' },
    { nik: '0022', nama: 'PM Pasuruan', jobCode: 'PM', branch: 'Pasuruan' },
    { nik: '0030', nama: 'Staff Sby', jobCode: 'STAFF', branch: 'Surabaya' }
  ];
  const rows = [
    {
      employee_id: '0021',
      nama: 'M. Chadaffi',
      job_code: 'PM',
      total_amount: 100000,
      extra_transport_amount: null,
      details: [
        { date: '2026-11-10', office_branch: 'Pasuruan', area: 'Kantor' },
        { date: '2026-11-12', pasuruan_visit: true },
        { date: '2026-11-13', office_branch: 'Surabaya' }
      ]
    },
    {
      employee_id: '0022',
      nama: 'PM Pasuruan',
      job_code: 'PM',
      total_amount: 80000,
      extra_transport_amount: null,
      details: [{ date: '2026-11-10', office_branch: 'Pasuruan' }]
    },
    {
      employee_id: '0030',
      nama: 'Staff Sby',
      job_code: 'STAFF',
      total_amount: 50000,
      extra_transport_amount: 25000,
      details: [{ date: '2026-11-10', office_branch: 'Pasuruan' }]
    }
  ];

  const enriched = rhEnrichIncentiveExtraTransport(rows, formula, employees);
  assert.equal(enriched[0].extra_transport_amount, 100000);
  assert.equal(enriched[0].extra_transport_preview, true);
  assert.deepEqual(Array.from(enriched[0].extra_transport_dates), ['2026-11-10', '2026-11-12']);
  assert.equal(enriched[0].total_amount, 200000);

  // PM whose primary homebase IS Pasuruan does not trigger non-Pasuruan extra transport preview
  assert.equal(enriched[1].extra_transport_amount, null);
  assert.equal(enriched[1].total_amount, 80000);

  // Existing backend value is never overwritten
  assert.equal(enriched[2].extra_transport_amount, 25000);
  assert.equal(enriched[2].extra_transport_source, 'backend');
});

test('Secondary homebase Settings UI and PM Pasuruan Extra Transport clause are wired in index.html', () => {
  assert.ok(html.includes("title: 'Lokasi Karyawan (Home Base)'"), 'Settings Hub card for Lokasi Karyawan exists');
  assert.ok(html.includes('data-rk-rules-tab="offices"'), 'Work Rules tab 3 exists');
  assert.ok(html.includes('id="rkRuleOfficeSearch"'), 'Secondary office search input exists');
  assert.ok(html.includes('id="rkRulesResetOfficesBtn"'), 'Reset Default Lokasi button exists');
  assert.ok(html.includes('id="rkFormulaExtraTransportPmPasuruan"'), 'PM Pasuruan extra transport rate field exists');
  assert.ok(html.includes('employeeSecondaryOffices'), 'Rules state persists employeeSecondaryOffices');
  assert.ok(sw.includes('v91-hris-mobile-fixes') && html.includes('v14.13.0-hris-mobile-fixes'), 'Release markers synchronized');
});

test('rhFindMapEntryByNik and rhResolveEmployeeSecondaryOffices handle NIK case and whitespace tolerance', () => {
  const { rhFindMapEntryByNik, rhResolveEmployeeSecondaryOffices } = loadPureHelpersFromHtml();
  const plain = (v) => JSON.parse(JSON.stringify(v));
  const map = { ' rh-042 ': ['Pasuruan'], RH099: ['Surabaya'] };
  assert.deepEqual(plain(rhFindMapEntryByNik(map, 'RH-042')), ['Pasuruan']);
  assert.deepEqual(plain(rhFindMapEntryByNik(map, ' rh099 ')), ['Surabaya']);

  const florencia = { nik: ' rh-042', nama: 'Florencia Irena', jobCode: 'STAFF', branch: 'Surabaya' };
  const resolved = plain(rhResolveEmployeeSecondaryOffices({ employeeSecondaryOffices: { 'RH-042': ['pasuruan '] } }, florencia, ['Pasuruan', 'Surabaya']));
  assert.equal(resolved.primaryBranch, 'Surabaya');
  assert.deepEqual(resolved.secondaryBranches, ['Pasuruan']);
  assert.equal(resolved.source, 'custom');
  assert.equal(resolved.isCustom, true);
});

test('rhShouldAutoReloadUpdate handles version changes, loop prevention, and busy state guards', () => {
  const { rhShouldAutoReloadUpdate } = loadPureHelpersFromHtml();
  assert.equal(rhShouldAutoReloadUpdate('v14.9.9-hris-updates', 'v14.10.0-hris-delegation', '', false), true);
  assert.equal(rhShouldAutoReloadUpdate('v14.10.0-hris-delegation', 'v14.10.0-hris-delegation', '', false), false);
  assert.equal(rhShouldAutoReloadUpdate('v14.9.9-hris-updates', 'v14.10.0-hris-delegation', 'v14.10.0-hris-delegation', false), false);
  assert.equal(rhShouldAutoReloadUpdate('v14.9.9-hris-updates', 'v14.10.0-hris-delegation', '', true), false);
  assert.equal(rhShouldAutoReloadUpdate('', 'v14.10.0-hris-delegation', '', false), false);
});

test('rhParseAttendanceAdjustmentMeta resolves varied locations, modes, markers, and monitoring enrichment accurately', () => {
  const { rhParseAttendanceAdjustmentMeta } = loadPureHelpersFromHtml();
  const plain = (v) => JSON.parse(JSON.stringify(v));

  // Marker-based outdoor Area 2 + Standby
  const m1 = plain(rhParseAttendanceAdjustmentMeta({
    catatan: '[[RHATT=SDL2]] Visit proyek [[RHAREA=A2]]',
    diLuar: true
  }));
  assert.equal(m1.formArea, 'Area 2');
  assert.equal(m1.locationLabel, 'Area 2');
  assert.equal(m1.mode, 'STANDBY');
  assert.equal(m1.modeLabel, 'Standby');
  assert.equal(m1.isOutside, true);
  assert.equal(m1.cleanNote, 'Visit proyek');

  // Minimal adminGetHistory row enriched by monitoring/summary payload with Area Sekitar
  const m2 = plain(rhParseAttendanceAdjustmentMeta(
    { id: 'att-2', catatan: '' },
    { attendance_code: 'DL', area: 'Surabaya & sekitarnya', outside_location: true, attendance_mode: 'REGULER' }
  ));
  assert.equal(m2.formArea, 'Area Sekitar');
  assert.equal(m2.locationLabel, 'Area Sekitar');
  assert.equal(m2.mode, 'REGULER');
  assert.equal(m2.isOutside, true);

  // Indoor attendance at secondary office Pasuruan with Piket mode
  const m3 = plain(rhParseAttendanceAdjustmentMeta(
    { id: 'att-3', catatan: '' },
    { outside_location: false, location_gps_name: 'Pasuruan', attendance_code: 'P' }
  ));
  assert.equal(m3.formArea, '');
  assert.equal(m3.locationLabel, 'Dalam Kantor · Pasuruan');
  assert.equal(m3.mode, 'PIKET');
  assert.equal(m3.modeLabel, 'Piket');
  assert.equal(m3.isOutside, false);

  // Citra Clock In in Area 3 where summary/Clock Out carries placeholder 'Dalam Kantor' and outside_location: false
  const mCitra = plain(rhParseAttendanceAdjustmentMeta(
    { id: 'att-citra', catatan: 'Kunjungan vendor [[RHAREA=A3]]', outside_location: false },
    { area: 'Dalam Kantor', attendance_code: 'DL3', attendance_mode: 'REGULER', outside_location: false }
  ));
  assert.equal(mCitra.formArea, 'Area 3');
  assert.equal(mCitra.locationLabel, 'Area 3');
  assert.equal(mCitra.mode, 'REGULER');
  assert.equal(mCitra.modeLabel, 'Reguler');
  assert.equal(mCitra.isOutside, true);
  assert.equal(mCitra.cleanNote, 'Kunjungan vendor');
});

test('rhNormalizeAttendanceEventType and rhMergeAttendanceEnrichment preserve outdoor Clock In metadata non-destructively', () => {
  const { rhNormalizeAttendanceEventType, rhMergeAttendanceEnrichment } = loadPureHelpersFromHtml();
  const plain = (v) => JSON.parse(JSON.stringify(v));
  assert.equal(rhNormalizeAttendanceEventType('Clock In'), 'MASUK');
  assert.equal(rhNormalizeAttendanceEventType('CHECK_IN'), 'MASUK');
  assert.equal(rhNormalizeAttendanceEventType('Clock Out'), 'PULANG');
  assert.equal(rhNormalizeAttendanceEventType('out'), 'PULANG');

  // Monitoring Clock In (Area 3, outside true) merged with summary (placeholder 'Dalam Kantor', outside false)
  const merged = plain(rhMergeAttendanceEnrichment(
    { area: 'Area 3', outside_location: true, attendance_code: 'DL3', attendance_mode: 'REGULER' },
    { area: 'Dalam Kantor', outside_location: false, attendance_code: '', clock_in: '08:05' }
  ));
  assert.equal(merged.area, 'Area 3');
  assert.equal(merged.outside_location, true);
  assert.equal(merged.attendance_code, 'DL3');
  assert.equal(merged.clock_in, '08:05');
});

test('rhNormalizeApprovalDelegations, rhIsEffectiveApproverUser, and rhCanActApprovalWithDelegation handle Direktur->Staff delegation', () => {
  const {
    rhNormalizeApprovalDelegations,
    rhActiveApprovalDelegations,
    rhDelegatedFromNiksForUser,
    rhHasSuperadminDelegationForUser,
    rhIsEffectiveApproverUser,
    rhCanActApprovalWithDelegation,
    rhCanActReimbursementRow
  } = loadPureHelpersFromHtml();
  const plain = (v) => JSON.parse(JSON.stringify(v));

  const delegations = plain(rhNormalizeApprovalDelegations([
    { delegatorNik: 'DIR01', delegatorName: 'Direktur', delegatorRole: 'SUPERADMIN', delegateNik: 'STF09', delegateName: 'Budi', startDate: '2026-11-01', endDate: '2026-12-31', active: true },
    { delegatorNik: 'MGR02', delegatorRole: 'KARYAWAN', delegateNik: 'STF09', startDate: '2026-10-01', endDate: '2026-10-15', active: true },
    { delegatorNik: 'STF09', delegateNik: 'STF09', active: true }, // self-delegation ignored
    { delegatorNik: 'MGR03', delegateNik: 'STF08', active: false }
  ]));
  assert.equal(delegations.length, 3);
  const rules = { approvalDelegations: delegations };
  const staffList = [
    { nik: 'DIR01', nama: 'Direktur', role: 'SUPERADMIN' },
    { nik: 'MGR02', nama: 'Manager', role: 'KARYAWAN' },
    { nik: 'STF09', nama: 'Budi', role: 'KARYAWAN' }
  ];

  assert.equal(rhActiveApprovalDelegations(rules, 'STF09', '2026-12-01').length, 1);
  assert.deepEqual(plain(rhDelegatedFromNiksForUser(rules, 'STF09', '2026-12-01')), ['DIR01']);
  assert.equal(rhHasSuperadminDelegationForUser(rules, 'STF09', staffList, '2026-12-01'), true);
  assert.equal(rhHasSuperadminDelegationForUser(rules, 'STF09', staffList, '2027-01-05'), false);

  // Regular KARYAWAN without subordinates becomes effective approver during active delegation
  assert.equal(rhIsEffectiveApproverUser({ nik: 'STF09', role: 'KARYAWAN' }, false, rules, staffList, '2026-12-01'), true);
  assert.equal(rhIsEffectiveApproverUser({ nik: 'STF09', role: 'KARYAWAN' }, false, rules, staffList, '2027-01-05'), false);

  // Delegate acts on both PENDING_ATASAN (for DIR01's subordinate) and PENDING_HR (DIR01's SUPERADMIN stage)
  const attAtasan = { nik: 'EMP10', atasanId: 'DIR01', statusApproval: 'PENDING_ATASAN' };
  const attHr = { nik: 'EMP10', atasanId: 'MGR02', statusApproval: 'PENDING_HR' };
  const cutiAtasan = { nik: 'EMP10', approvalLineId: 'DIR01', statusAtasan: 'PENDING', statusHR: 'PENDING' };
  const cutiHr = { nik: 'EMP10', approvalLineId: 'MGR02', statusAtasan: 'DISETUJUI', statusHR: 'PENDING' };
  const reimHr = { employee_id: 'EMP10', approval_line_id: 'MGR02', status: 'PENDING_HR', pending_stage: 'HR' };
  const selfAttHr = { nik: 'STF09', atasanId: 'DIR01', statusApproval: 'PENDING_HR' };

  const delegateUser = { nik: 'STF09', role: 'KARYAWAN' };
  assert.equal(rhCanActApprovalWithDelegation('absensi', attAtasan, delegateUser, rules, staffList, '2026-12-01'), true);
  assert.equal(rhCanActApprovalWithDelegation('absensi', attHr, delegateUser, rules, staffList, '2026-12-01'), true);
  assert.equal(rhCanActApprovalWithDelegation('cuti', cutiAtasan, delegateUser, rules, staffList, '2026-12-01'), true);
  assert.equal(rhCanActApprovalWithDelegation('cuti', cutiHr, delegateUser, rules, staffList, '2026-12-01'), true);
  assert.equal(rhCanActReimbursementRow(reimHr, delegateUser, rules, staffList, '2026-12-01'), true);
  // Self-approval remains strictly blocked even with delegation
  assert.equal(rhCanActApprovalWithDelegation('absensi', selfAttHr, delegateUser, rules, staffList, '2026-12-01'), false);
  // ADMIN stays read-only
  assert.equal(rhCanActApprovalWithDelegation('absensi', attHr, { nik: 'ADM01', role: 'ADMIN' }, rules, staffList, '2026-12-01'), false);
});

test('rhFormatManageTimeOffRow differentiates same-day submissions cleanly for admin inspection', () => {
  const { rhFormatManageTimeOffRow } = loadPureHelpersFromHtml();
  const a = rhFormatManageTimeOffRow({
    id: 501,
    requested_at: '2026-11-28T08:15:00',
    kode_cuti: 'CT',
    keterangan_cuti: 'Cuti Tahunan',
    tanggal_mulai: '2026-12-01',
    tanggal_selesai: '2026-12-01',
    total_hari: 1,
    alasan: 'Keperluan keluarga (input pertama salah tanggal)',
    status_atasan: 'PENDING',
    status_hr: 'PENDING'
  });
  const b = rhFormatManageTimeOffRow({
    id: 502,
    requested_at: '2026-11-28T08:22:00',
    kode_cuti: 'CT',
    keterangan_cuti: 'Cuti Tahunan',
    tanggal_mulai: '2026-12-02',
    tanggal_selesai: '2026-12-02',
    total_hari: 1,
    alasan: 'Keperluan keluarga (revisi tanggal benar)',
    status_atasan: 'DISETUJUI',
    status_hr: 'PENDING'
  });
  assert.equal(a.id, '501');
  assert.equal(a.requestedDate, '28/11/2026');
  assert.equal(a.requestedTime, '08:15');
  assert.equal(b.id, '502');
  assert.equal(b.requestedTime, '08:22');
  assert.notEqual(a.reasonText, b.reasonText);
  assert.notEqual(a.periodLabel, b.periodLabel);
});

test('Auto-update, isolated incentive print, fresh rules load, and Manage Time Off modal wiring exist', () => {
  assert.ok(sw.includes('CLEAR_SHELL_CACHES'), 'sw.js supports clearing shell caches');
  assert.ok(sw.includes('isReholzHtml') && sw.includes('self.registration.update'), 'sw.js serves fresh HTML and triggers update on version mismatch');
  assert.ok(html.includes('rhCheckForAppUpdate'), 'index.html runs client release update check');
  assert.ok(html.includes('rhLoadWorkRules(true).catch'), 'bootstrap and refresh force-load work rules');
  assert.ok(html.includes("rhPrintInIsolatedFrame(printTitle,hostHtml,fullPrintCss,{bodyClass:'rk-printing-incentive'})"), 'printIncentiveEmployeeMode prints inside isolated iframe');
  assert.ok(html.includes("rhPrintInIsolatedFrame('BKK_'+p.from+'_'+p.to"), 'printIncentiveBkk prints inside isolated iframe');
  assert.ok(html.includes('id="rkManageTimeOffModal"'), 'Manage Time Off detail modal exists');
  assert.ok(html.includes('data-rk-manage-timeoff-detail='), 'Manage Time Off renders Detail button per row');
});

test('Circular user map pin scaling, Delegasi Approval UI, and Clean Settings UI are wired', () => {
  assert.ok(html.includes('.rh-map-user-pin img'), 'Map pin CSS scales portrait image proportionally');
  assert.match(html.slice(html.indexOf('.rh-map-user-pin img'), html.indexOf('.rh-map-user-pin img') + 260), /object-fit:\s*cover/);
  assert.ok(html.includes('id="rkp-delegation"'), 'Delegasi Approval section exists in desktop shell');
  assert.ok(html.includes("title: 'Delegasi Approval'"), 'Settings hub links to Delegasi Approval');
  assert.ok(html.includes('rh_delegators_for_actor') === false, 'SQL helper stays in migration file, not client JS');
  assert.ok(!html.includes('<div class="rk-rules-info">'), 'Removed unnecessary rules info banner');
  assert.ok(!html.includes('<div class="rk-formula-guide">'), 'Removed unnecessary formula guide card');
  assert.ok(!html.includes('<div class="rk-formula-explain">'), 'Removed unnecessary formula explain banner');
});

test('SQL migrations in database/migrations match real Supabase auth/attendance & delegation contracts', () => {
  const migrationSql = fs.readFileSync(
    new URL('../database/migrations/20261130_homebase_app_rules_and_attendance.sql', import.meta.url),
    'utf8'
  );
  const delegationSql = fs.readFileSync(
    new URL('../database/migrations/20261201_approval_delegations.sql', import.meta.url),
    'utf8'
  );
  assert.ok(migrationSql.includes('CREATE TABLE IF NOT EXISTS public.rh_app_rules'));
  assert.ok(migrationSql.includes('ALTER TABLE public.rh_app_rules ENABLE ROW LEVEL SECURITY'));
  assert.ok(migrationSql.includes('CREATE OR REPLACE FUNCTION public.rh_get_secondary_branches('));
  assert.ok(migrationSql.includes('CREATE OR REPLACE FUNCTION public.hr_get_app_rules('));
  assert.ok(migrationSql.includes('CREATE OR REPLACE FUNCTION public.hr_save_app_rules('));
  assert.ok(migrationSql.includes('CREATE OR REPLACE FUNCTION public.submit_attendance('));
  assert.ok(migrationSql.includes('CREATE OR REPLACE FUNCTION public.submit_dayoff_attendance_with_photo('));
  assert.ok(migrationSql.includes('public.session_karyawan(p_token)'), 'Uses canonical public.session_karyawan auth helper');
  assert.ok(!migrationSql.includes('get_my_profile(p_token)'), 'Does not rely on heavier get_my_profile wrapper');
  assert.ok(migrationSql.includes("public.rh_get_secondary_branches(v_emp.employee_id, v_branch, v_emp.job_code)"));
  assert.ok(migrationSql.includes("NOTIFY pgrst, 'reload schema';"));
  assert.ok(html.includes("hr_get_app_rules") && html.includes("hr_save_app_rules"));

  assert.ok(delegationSql.includes('CREATE OR REPLACE FUNCTION public.rh_delegators_for_actor('));
  assert.ok(delegationSql.includes('CREATE OR REPLACE FUNCTION public.rh_actor_has_superadmin_delegation('));
  assert.ok(delegationSql.includes("'approvalDelegations', '[]'::jsonb"));
  assert.ok(delegationSql.includes('public.session_karyawan(p_token)'));
  assert.ok(delegationSql.includes("NOTIFY pgrst, 'reload schema';"));

  const areaCheckSql = fs.readFileSync(
    new URL('../database/migrations/20261202_fix_absensi_area_check.sql', import.meta.url),
    'utf8'
  );
  assert.ok(areaCheckSql.includes('CREATE OR REPLACE FUNCTION public.rh_normalize_absensi_area('));
  assert.ok(areaCheckSql.includes('p_outside_location boolean DEFAULT NULL'));
  assert.ok(areaCheckSql.includes('DROP CONSTRAINT IF EXISTS absensi_area_check'));
  assert.ok(areaCheckSql.includes('DISABLE TRIGGER %I') && areaCheckSql.includes('ENABLE TRIGGER %I'));
  assert.ok(areaCheckSql.includes('ADD CONSTRAINT absensi_area_check CHECK'));
  assert.ok(areaCheckSql.includes("'Area Sekitar'"));
  assert.ok(areaCheckSql.includes("'Surabaya & sekitarnya'"));
  assert.ok(areaCheckSql.includes("'Area lainnya'"));
  assert.ok(areaCheckSql.includes('CREATE TRIGGER aaa_rh_normalize_absensi_area_trg'));
  assert.ok(areaCheckSql.includes('CREATE TRIGGER zzz_rh_normalize_absensi_area_trg'));
  assert.ok(areaCheckSql.includes('migration_key'));
  assert.ok(areaCheckSql.includes("NOTIFY pgrst, 'reload schema';"));
});

test('rhNormalizeAbsensiAreaValue and rhFormatAttendanceApprovalError handle area aliases and constraint errors', () => {
  const { rhNormalizeAbsensiAreaValue, rhFormatAttendanceApprovalError } = loadPureHelpersFromHtml();
  assert.equal(rhNormalizeAbsensiAreaValue('Area 1'), 'Area 1');
  assert.equal(rhNormalizeAbsensiAreaValue('A3'), 'Area 3');
  assert.equal(rhNormalizeAbsensiAreaValue('DL2'), 'Area 2');
  assert.equal(rhNormalizeAbsensiAreaValue('AX'), 'Area lainnya');
  assert.equal(rhNormalizeAbsensiAreaValue('Area Lain'), 'Area lainnya');
  assert.equal(rhNormalizeAbsensiAreaValue('SBY'), 'Area Sekitar');
  assert.equal(rhNormalizeAbsensiAreaValue('Surabaya & sekitarnya'), 'Area Sekitar');
  assert.equal(rhNormalizeAbsensiAreaValue('Surabaya dan sekitarnya'), 'Area Sekitar');
  assert.equal(rhNormalizeAbsensiAreaValue('', 'Kunjungan klien [[RHAREA=SBY]]'), 'Area Sekitar');
  assert.equal(rhNormalizeAbsensiAreaValue('OFFICE', 'Dinas [[RHAREA=A4]]'), 'Area 4');
  assert.equal(rhNormalizeAbsensiAreaValue('', 'Dalam kantor biasa'), null);
  assert.equal(rhNormalizeAbsensiAreaValue('Dalam Kantor'), 'Dalam Kantor');

  const friendly = rhFormatAttendanceApprovalError(
    new Error('new row for relation "absensi" violates check constraint "absensi_area_check"')
  );
  assert.match(friendly, /20261202_fix_absensi_area_check\.sql/);
  assert.equal(rhFormatAttendanceApprovalError(new Error('Koneksi terputus')), 'Koneksi terputus');
});

test('rhPushNavHistory and rhComputeMobileBackTransition prevent detail-screen approval back loops', () => {
  const { rhPushNavHistory, rhComputeMobileBackTransition } = loadPureHelpersFromHtml();
  const plain = (v) => JSON.parse(JSON.stringify(v));
  const noStack = { 's-login': 1, 's-splash': 1, 's-att': 1, 's-adet': 1, 's-cdet': 1, 's-rdet': 1 };
  const valid = (id) => ['s-home', 's-inbox', 's-appr', 's-adet', 's-cdet', 's-rdet', 's-cuti'].includes(id);

  // s-home -> s-inbox -> s-appr -> s-adet (detail screen must not stay pushed onto stack)
  let stack = [];
  stack = rhPushNavHistory(stack, 's-home', 's-inbox', noStack, 's-home');
  stack = rhPushNavHistory(stack, 's-inbox', 's-appr', noStack, 's-home');
  stack = rhPushNavHistory(stack, 's-appr', 's-adet', noStack, 's-home');
  assert.deepEqual(plain(stack), ['s-home', 's-inbox', 's-appr']);

  // Even if something tries to push 's-adet' -> 's-appr', NAV_NO_STACK blocks detail screen from stack
  stack = rhPushNavHistory(stack, 's-adet', 's-appr', noStack, 's-home');
  assert.deepEqual(plain(stack), ['s-home', 's-inbox']);

  // Backing step-by-step from s-appr reaches s-inbox then s-home without ever bouncing back to s-adet
  const step1 = plain(rhComputeMobileBackTransition(stack, 's-appr', 's-inbox', valid, noStack));
  assert.equal(step1.target, 's-inbox');
  assert.deepEqual(step1.remainingTrail, ['s-home']);

  const step2 = plain(rhComputeMobileBackTransition(step1.remainingTrail, 's-inbox', 's-home', valid, noStack));
  assert.equal(step2.target, 's-home');
  assert.deepEqual(step2.remainingTrail, []);

  // Returning to s-home always clears prior trail
  assert.deepEqual(plain(rhPushNavHistory(['s-home', 's-inbox'], 's-inbox', 's-home', noStack, 's-home')), []);
});

test('Mobile detail screens wire goBack(backTarget()) and rhReturnFromApprovalDetail without go(backTarget()) loops', () => {
  assert.ok(!html.includes('onclick="go(backTarget())"'), 'No detail back button uses raw go(backTarget())');
  const goBackCount = (html.match(/onclick="goBack\(backTarget\(\)\)"/g) || []).length;
  assert.equal(goBackCount, 3, 'All three detail screens (#s-adet, #s-cdet, #s-rdet) use goBack(backTarget())');
  assert.ok(html.includes('rhReturnFromApprovalDetail('), 'Mobile approval actions return via rhReturnFromApprovalDetail');
  assert.ok(html.includes('rhAttendanceAreaMarker(areaCanonical || areaVal)'), 'adminSaveAttendanceAdjustment uses canonical RHAREA markers');
});

test('rhNormalizeCancelState, rhCanDirectCancel*, and rhCanRequestCancel* enforce cancellation rules', () => {
  const {
    rhNormalizeCancelState,
    rhCanDirectCancelTimeOff,
    rhCanRequestCancelTimeOff,
    rhCanDirectCancelReimbursement,
    rhCanRequestCancelReimbursement
  } = loadPureHelpersFromHtml();

  const cutiPending = { id: 1, nik: 'E01', statusAtasan: 'PENDING', statusHR: 'PENDING' };
  const cutiPartial = { id: 2, nik: 'E01', statusAtasan: 'DISETUJUI', statusHR: 'PENDING' };
  const cutiApproved = { id: 3, nik: 'E01', statusAtasan: 'DISETUJUI', statusHR: 'DISETUJUI' };
  const cutiRejected = { id: 4, nik: 'E01', statusAtasan: 'DITOLAK', statusHR: 'PENDING' };
  const cutiCancelReq = { id: 5, nik: 'E01', statusAtasan: 'DISETUJUI', statusHR: 'DISETUJUI', cancel_status: 'PENDING_HR', cancel_reason: 'Jadwal berubah' };
  const cutiCancelled = { id: 6, nik: 'E01', statusAtasan: 'DIBATALKAN', statusHR: 'DIBATALKAN', cancel_status: 'DISETUJUI' };

  assert.equal(rhCanDirectCancelTimeOff(cutiPending, 'E01'), true);
  assert.equal(rhCanDirectCancelTimeOff(cutiPartial, 'E01'), true);
  assert.equal(rhCanDirectCancelTimeOff(cutiPending, 'E02'), false);
  assert.equal(rhCanDirectCancelTimeOff(cutiApproved, 'E01'), false);
  assert.equal(rhCanDirectCancelTimeOff(cutiRejected, 'E01'), false);
  assert.equal(rhCanRequestCancelTimeOff(cutiApproved, 'E01'), true);
  assert.equal(rhCanRequestCancelTimeOff(cutiPending, 'E01'), false);
  assert.equal(rhCanRequestCancelTimeOff(cutiCancelReq, 'E01'), false);
  assert.equal(rhCanRequestCancelTimeOff(cutiCancelled, 'E01'), false);

  const stPendingHr = rhNormalizeCancelState(cutiCancelReq);
  assert.equal(stPendingHr.isCancelPending, true);
  assert.equal(stPendingHr.isCancelPendingHr, true);
  assert.equal(stPendingHr.isCancelPendingAtasan, false);
  assert.equal(stPendingHr.isCancelled, false);
  assert.equal(rhNormalizeCancelState(cutiCancelled).isCancelled, true);

  const reimPending = { id: 'R1', employee_id: 'E01', status: 'PENDING_ATASAN' };
  const reimApproved = { id: 'R2', employee_id: 'E01', status: 'DISETUJUI' };
  const reimReq = { id: 'R3', employee_id: 'E01', status: 'DISETUJUI', cancel_status: 'PENDING_ATASAN', cancel_reason: 'Salah nominal' };
  assert.equal(rhCanDirectCancelReimbursement(reimPending, 'E01'), true);
  assert.equal(rhCanDirectCancelReimbursement(reimApproved, 'E01'), false);
  assert.equal(rhCanRequestCancelReimbursement(reimApproved, 'E01'), true);
  assert.equal(rhCanRequestCancelReimbursement(reimReq, 'E01'), false);
  assert.equal(rhCanRequestCancelReimbursement(reimApproved, 'E09'), false);
});

test('rhIsTimeOffRowActive and rhFindOverlappingTimeOff block duplicate/same-day active Time Off and allow after cancel/reject', () => {
  const { rhIsTimeOffRowActive, rhFindOverlappingTimeOff } = loadPureHelpersFromHtml();
  const list = [
    { id: 10, kode: 'CT', tanggalMulai: '2026-12-10', tanggalSelesai: '2026-12-12', statusAtasan: 'DISETUJUI', statusHR: 'PENDING' },
    { id: 11, kode: 'SK', tanggalMulai: '2026-12-15', tanggalSelesai: '2026-12-15', statusAtasan: 'DITOLAK', statusHR: 'PENDING' },
    { id: 12, kode: 'IZ', tanggalMulai: '2026-12-16', tanggalSelesai: '2026-12-16', statusAtasan: 'DIBATALKAN', statusHR: 'DIBATALKAN' }
  ];
  assert.equal(rhIsTimeOffRowActive(list[0]), true);
  assert.equal(rhIsTimeOffRowActive(list[1]), false);
  assert.equal(rhIsTimeOffRowActive(list[2]), false);

  assert.equal(rhFindOverlappingTimeOff(list, '2026-12-11', '2026-12-11').id, 10);
  assert.equal(rhFindOverlappingTimeOff(list, '2026-12-12', '2026-12-14').id, 10);
  assert.equal(rhFindOverlappingTimeOff(list, '2026-12-11', '2026-12-11', 10), null);
  assert.equal(rhFindOverlappingTimeOff(list, '2026-12-15', '2026-12-16'), null);
});

test('rhGroupAttendanceHistoryByDate, rhBuildEmployeeLookupMap, rhEvaluateGpsFix, rhDetectIosBrowserKind, and rhIsValidAdjustmentDate behave accurately', () => {
  const {
    rhGroupAttendanceHistoryByDate,
    rhBuildEmployeeLookupMap,
    rhEvaluateGpsFix,
    rhDetectIosBrowserKind,
    rhIsValidAdjustmentDate
  } = loadPureHelpersFromHtml();
  const plain = (v) => JSON.parse(JSON.stringify(v));

  const grouped = plain(rhGroupAttendanceHistoryByDate([
    { tanggal: '2026-12-01', tipe: 'CLOCK_IN', jam: '08:01:00', area: 'Dalam Kantor' },
    { tanggal: '2026-12-01', tipe: 'CLOCK_OUT', jam: '17:02:00', area: 'Dalam Kantor' },
    { tanggal: '2026-11-30', tipe: 'MASUK', waktu: '2026-11-30T08:15:00' }
  ]));
  assert.equal(grouped.length, 2);
  assert.equal(grouped[0].tanggal, '2026-12-01');
  assert.equal(grouped[0].status, 'HADIR');
  assert.equal(grouped[1].tanggal, '2026-11-30');
  assert.equal(grouped[1].masuk.jam, '08:15:00');
  assert.equal(grouped[1].status, 'BELUM CLOCK OUT');

  const empMap = rhBuildEmployeeLookupMap([{ employee_id: 'rh-01', nama: 'Adi' }]);
  assert.equal(empMap['RH-01'].nama, 'Adi');
  assert.equal(empMap['rh-01'].nama, 'Adi');

  const now = 1_700_000_000_000;
  assert.equal(rhEvaluateGpsFix({ latitude: -7.29, longitude: 112.71, accuracy: 25 }, now - 5000, now).isFresh, true);
  assert.equal(rhEvaluateGpsFix({ latitude: -7.29, longitude: 112.71, accuracy: 25 }, now - 45000, now).isFresh, false);
  assert.equal(rhEvaluateGpsFix({ latitude: 999, longitude: 112.71, accuracy: 25 }, now, now).valid, false);

  const safariUa = 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1';
  const chromeIosUa = 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/126.0.6478.108 Mobile/15E148 Safari/604.1';
  const androidUa = 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/126.0.0.0 Mobile Safari/537.36';
  assert.equal(rhDetectIosBrowserKind(safariUa, 5, 'iPhone'), 'safari');
  assert.equal(rhDetectIosBrowserKind(chromeIosUa, 5, 'iPhone'), 'non-safari');
  assert.equal(rhDetectIosBrowserKind(androidUa, 5, 'Linux armv8l'), 'other');

  assert.equal(rhIsValidAdjustmentDate('INSERT', '2026-12-03', '2026-12-03'), true);
  assert.equal(rhIsValidAdjustmentDate('INSERT', '2026-12-02', '2026-12-03'), true);
  assert.equal(rhIsValidAdjustmentDate('INSERT', '2026-12-04', '2026-12-03'), false);
  assert.equal(rhIsValidAdjustmentDate('UPDATE', '2026-12-03', '2026-12-03'), true);
});

test('Checkpoint UI, iPhone PWA/GPS compatibility, sticky table headers, single sort arrow, clean UI, and 20261203 SQL migration are wired', () => {
  assert.ok(!/\(\?<[=!]/.test(html), 'No JS regex lookbehind assertions (compatible with iOS Safari < 16.4)');
  assert.ok(html.includes('id="btnCheckpoint"') && html.includes('id="s-checkpoint"'));
  assert.ok(html.includes('Sedang dalam penambahan fitur'));
  assert.ok(html.includes('id="btnMobReloadApp"') && html.includes('Muat Ulang Aplikasi'));
  assert.ok(html.includes('id="rhPwaCopyLinkBtn"'));
  assert.ok(html.includes('openTeamMemberHistory('));
  assert.ok(!html.includes('* wajib diisi'));

  const sql20261203 = fs.readFileSync(
    new URL('../database/migrations/20261203_cancellations_overlap_and_today_adjust.sql', import.meta.url),
    'utf8'
  );
  assert.ok(sql20261203.includes('CREATE OR REPLACE FUNCTION public.rh_cuti_table_name('));
  assert.ok(sql20261203.includes('CREATE OR REPLACE FUNCTION public.rh_cuti_schema_info('));
  assert.ok(sql20261203.includes('CREATE OR REPLACE FUNCTION public.rh_cuti_quota_table_name('));
  assert.ok(sql20261203.includes('rh_trg_prevent_cuti_overlap'));
  assert.ok(sql20261203.includes('CREATE OR REPLACE FUNCTION public.rh_cancel_cuti_request('));
  assert.ok(sql20261203.includes('CREATE OR REPLACE FUNCTION public.rh_request_cuti_cancellation('));
  assert.ok(sql20261203.includes('CREATE OR REPLACE FUNCTION public.rh_process_cuti_cancellation('));
  assert.ok(sql20261203.includes('CREATE OR REPLACE FUNCTION public.rh_cancel_reimbursement_request('));
  assert.ok(sql20261203.includes('CREATE OR REPLACE FUNCTION public.rh_request_reimbursement_cancellation('));
  assert.ok(sql20261203.includes('CREATE OR REPLACE FUNCTION public.rh_process_reimbursement_cancellation('));
  assert.ok(sql20261203.includes('CREATE OR REPLACE FUNCTION public.rh_get_pending_cancellation_approvals('));
  assert.ok(sql20261203.includes('hr_save_attendance_adjustment'));
  assert.ok(sql20261203.includes("NOTIFY pgrst, 'reload schema';"));
  assert.ok(!/public\.cuti%ROWTYPE/i.test(sql20261203), 'Must not bind compile-time public.cuti%ROWTYPE');
  assert.ok(!/\b(?:FROM|UPDATE|ALTER\s+TABLE)\s+public\.cuti(?:\s|;|$)/i.test(sql20261203), 'Must not statically reference public.cuti');
  assert.ok(!/\bUPDATE\s+public\.cuti_tahunan\b/i.test(sql20261203), 'Must not statically reference public.cuti_tahunan');
});

test('rhNormalizeAnnouncement, rhHasActiveAnnouncement, and rhWorkRules handle Superadmin announcement settings', () => {
  const {
    rhNormalizeAnnouncement,
    rhHasActiveAnnouncement,
    rhDefaultWorkRules,
    rhNormalizeWorkRules
  } = loadPureHelpersFromHtml();
  const plain = (v) => JSON.parse(JSON.stringify(v));

  const emptyAnn = plain(rhNormalizeAnnouncement(null));
  assert.equal(emptyAnn.active, false);
  assert.equal(emptyAnn.title, '');
  assert.equal(rhHasActiveAnnouncement(emptyAnn), false);

  // Active flag without title or content cannot show an empty banner
  assert.equal(rhHasActiveAnnouncement({ active: true, title: '   ', content: '' }), false);

  const validAnn = plain(rhNormalizeAnnouncement({
    active: true,
    title: '  Libur   Nasional  ',
    content: 'Kantor tutup besok.',
    updatedAt: '2026-12-01T10:00:00Z',
    updatedBy: 'Direktur'
  }));
  assert.equal(validAnn.active, true);
  assert.equal(validAnn.title, 'Libur Nasional');
  assert.equal(validAnn.content, 'Kantor tutup besok.');
  assert.equal(rhHasActiveAnnouncement(validAnn), true);

  const def = plain(rhDefaultWorkRules());
  assert.equal(def.announcement.active, false);

  const normalized = plain(rhNormalizeWorkRules({ announcement: validAnn }));
  assert.equal(normalized.announcement.active, true);
  assert.equal(normalized.announcement.title, 'Libur Nasional');
  assert.equal(normalized.announcement.updatedBy, 'Direktur');
});

test('Overlapping Time Off uses 4-arg call signature, Checkpoint contrast upgrade, Announcement slot/Settings, and memoized empCurrentList are wired', () => {
  assert.ok(!html.includes('rhFindOverlappingTimeOff(list, S.user'), 'Mobile submitCuti passes 4 args (not NIK as startDate)');
  assert.ok(!html.includes('rhFindOverlappingTimeOff(rows, S.user'), 'Desktop submitDesktopTimeOffRequest passes 4 args (not NIK as startDate)');
  assert.ok(html.includes('rhFindOverlappingTimeOff(ownRows, mulai, selesai, null)'), 'Uses ownRows 4-arg signature');
  assert.ok(html.includes('_empFallbackNormCache'), 'empCurrentList memoizes DATA.karList normalization');
  assert.ok(html.includes('id="homeAnnouncementSlot"') && html.includes('id="ovAnnouncement"'), 'Mobile announcement slot & modal exist');
  assert.ok(html.includes('id="rkp-announcement"') && html.includes("title: 'Pengumuman'") && html.includes('id="rkAnnSaveBtn"'), 'Desktop Superadmin Settings Pengumuman page exists');
  assert.ok(html.includes('background: linear-gradient(135deg, #007850 0%, #005C3D 100%)'), 'Checkpoint button uses high-contrast ReHolz emerald gradient');
});

test('rhExtractTimeOffStatusPair and mobile cancellation helpers handle status aliases cleanly', () => {
  const {
    rhExtractTimeOffStatusPair,
    rhCanDirectCancelTimeOff,
    rhCanRequestCancelTimeOff,
    rhCanDirectCancelReimbursement,
    rhCanRequestCancelReimbursement
  } = loadPureHelpersFromHtml();

  const plain = (v) => JSON.parse(JSON.stringify(v));
  const m1 = plain(rhExtractTimeOffStatusPair({ manager_status: 'disetujui', hr_status: 'pending' }));
  assert.equal(m1.statusAtasan, 'DISETUJUI');
  assert.equal(m1.statusHR, 'PENDING');

  const m2 = plain(rhExtractTimeOffStatusPair({ status: 'DITOLAK_HR' }));
  assert.equal(m2.statusAtasan, 'DISETUJUI');
  assert.equal(m2.statusHR, 'DITOLAK');

  const m3 = plain(rhExtractTimeOffStatusPair({ approval_status: 'approved' }));
  assert.equal(m3.statusAtasan, 'DISETUJUI');
  assert.equal(m3.statusHR, 'DISETUJUI');

  const timeOffAliasPending = { id: 88, employee_id: 'E10', manager_status: 'PENDING', superadmin_status: 'PENDING' };
  const timeOffAliasApproved = { id: 89, employee_id: 'E10', approval_status: 'APPROVED' };
  assert.equal(rhCanDirectCancelTimeOff(timeOffAliasPending, 'E10'), true);
  assert.equal(rhCanRequestCancelTimeOff(timeOffAliasPending, 'E10'), false);
  assert.equal(rhCanDirectCancelTimeOff(timeOffAliasApproved, 'E10'), false);
  assert.equal(rhCanRequestCancelTimeOff(timeOffAliasApproved, 'E10'), true);

  const reimAliasPending = { id: 'RM1', nik: 'E10', status: 'MENUNGGU_ATASAN' };
  const reimAliasManager = { id: 'RM2', nik: 'E10', final_status: 'PENDING_MANAGER' };
  const reimAliasApproved = { id: 'RM3', nik: 'E10', approval_status: 'DISETUJUI' };
  assert.equal(rhCanDirectCancelReimbursement(reimAliasPending, 'E10'), true);
  assert.equal(rhCanDirectCancelReimbursement(reimAliasManager, 'E10'), true);
  assert.equal(rhCanDirectCancelReimbursement(reimAliasApproved, 'E10'), false);
  assert.equal(rhCanRequestCancelReimbursement(reimAliasApproved, 'E10'), true);
});

test('Mobile detail hero layout, split map/photo clipping, and mobile cancellation styles are wired', () => {
  assert.ok(html.includes('.det-hero.is-status-only'), 'Compact status-only hero eliminates large empty header gap');
  assert.ok(html.includes('.det-hero.is-split') && html.includes('grid-template-columns: minmax(0, 1fr) minmax(0, 1fr)'), 'Outdoor attendance uses 50/50 split grid');
  assert.match(html.slice(html.indexOf('#adEvidenceBox img'), html.indexOf('#adEvidenceBox img') + 260), /max-height:\s*100%/);
  assert.match(html.slice(html.indexOf('#adEvidenceBox img'), html.indexOf('#adEvidenceBox img') + 260), /object-fit:\s*cover/);
  assert.ok(html.includes('.rh-reim-evidence-hero.is-compact'), 'Reimbursement compact hero when no attachment');
  assert.ok(html.includes('#reimbursementApp .rk-btn-xs.ghost'), 'Mobile Reimbursement Ajukan Pembatalan ghost button is styled');
  assert.ok(html.includes('rhNormalizeMobileCutiRow'), 'Mobile cuti rows normalize status/date aliases');
  assert.ok(html.includes('data-notif-my-request="1"'), 'Inbox own requests avoid passing fromAppr=true');
  assert.ok(html.includes('openReimbursementHistoryDetail: openReimbursementHistoryDetail'), 'openReimbursementHistoryDetail is exported to window for inline onclick');
});
