const express = require('express');
const path = require('path');

const app = express();
const PORT = Number(process.env.PORT) || 3000;
const HOST = '0.0.0.0';

function validateSupabaseOrigin(rawUrl) {
  const input = String(rawUrl || '').trim();
  if (!input) return { ok: false, error: 'URL Supabase wajib diisi.' };
  let parsed;
  try {
    parsed = new URL(input);
  } catch (_) {
    return { ok: false, error: 'Format URL Supabase tidak valid.' };
  }
  if (parsed.protocol !== 'https:') {
    return { ok: false, error: 'URL Supabase wajib menggunakan HTTPS.' };
  }
  if (parsed.username || parsed.password || parsed.port) {
    return { ok: false, error: 'URL Supabase tidak boleh memuat kredensial atau port khusus.' };
  }
  if (!/^[a-z0-9-]+\.supabase\.co$/i.test(parsed.hostname)) {
    return { ok: false, error: 'Host harus berupa domain project *.supabase.co yang valid.' };
  }
  const projectRef = parsed.hostname.split('.')[0].toLowerCase();
  return {
    ok: true,
    origin: `https://${parsed.hostname.toLowerCase()}`,
    hostname: parsed.hostname.toLowerCase(),
    projectRef
  };
}

function isValidSessionPoolerUri(rawUri) {
  const input = String(rawUri || '').trim();
  if (!input) return { ok: false, configured: false, error: 'URI Session Pooler belum diisi.' };
  let parsed;
  try {
    parsed = new URL(input);
  } catch (_) {
    return { ok: false, configured: true, error: 'Format URI Postgres Session Pooler tidak valid.' };
  }
  if (parsed.protocol !== 'postgres:' && parsed.protocol !== 'postgresql:') {
    return { ok: false, configured: true, error: 'Skema URI harus postgres:// atau postgresql://.' };
  }
  const host = String(parsed.hostname || '').toLowerCase();
  if (!/^([a-z0-9-]+\.)?pooler\.supabase\.com$/.test(host) && !/^db\.[a-z0-9-]+\.supabase\.co$/.test(host)) {
    return { ok: false, configured: true, error: 'Host harus mengarah ke Supabase Session Pooler (*.pooler.supabase.com) atau db.*.supabase.co.' };
  }
  const port = parsed.port ? Number(parsed.port) : 5432;
  if (port !== 5432 && port !== 6543) {
    return { ok: false, configured: true, error: 'Port pooler Supabase yang didukung adalah 5432 (Session) atau 6543 (Transaction).' };
  }
  const user = decodeURIComponent(parsed.username || '');
  const database = decodeURIComponent((parsed.pathname || '/postgres').replace(/^\//, '') || 'postgres');
  return {
    ok: true,
    configured: true,
    host,
    port,
    user: user ? `${user.slice(0, 6)}…` : '',
    database,
    isSessionPooler: port === 5432 && host.includes('pooler.supabase.com')
  };
}

async function fetchJsonWithTimeout(url, options, timeoutMs = 9000) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const resp = await fetch(url, {
      ...options,
      signal: controller.signal,
      redirect: 'manual'
    });
    const text = await resp.text();
    let json = null;
    try { json = text ? JSON.parse(text) : null; } catch (_) {}
    return { ok: resp.ok, status: resp.status, json, rawLength: text.length };
  } catch (err) {
    return { ok: false, status: 0, error: err && err.message ? err.message : 'Timeout / jaringan gagal.' };
  } finally {
    clearTimeout(timer);
  }
}

async function probeSupabaseSide(cfg, pat) {
  const checked = validateSupabaseOrigin(cfg && cfg.url);
  if (!checked.ok) {
    return { ok: false, error: checked.error };
  }
  const anonKey = String((cfg && cfg.anonKey) || '').trim();
  const serviceKey = String((cfg && cfg.serviceRoleKey) || '').trim();
  const pooler = isValidSessionPoolerUri(cfg && cfg.poolerUri);

  const restHeaders = { Accept: 'application/json' };
  const activeKey = serviceKey || anonKey;
  if (activeKey) {
    restHeaders.apikey = activeKey;
    restHeaders.Authorization = `Bearer ${activeKey}`;
  }

  const restProbe = activeKey
    ? await fetchJsonWithTimeout(`${checked.origin}/rest/v1/`, { method: 'GET', headers: restHeaders })
    : { ok: false, status: 0, error: 'Anon/Service Key belum diisi.' };

  let tableCount = null;
  let rpcCount = null;
  if (restProbe.ok && restProbe.json && restProbe.json.paths && typeof restProbe.json.paths === 'object') {
    const paths = Object.keys(restProbe.json.paths);
    tableCount = paths.filter((p) => p !== '/' && !p.startsWith('/rpc/')).length;
    rpcCount = paths.filter((p) => p.startsWith('/rpc/')).length;
  }

  let storageProbe = { ok: false, skipped: true, reason: 'Service Role Key belum diisi' };
  if (serviceKey) {
    const st = await fetchJsonWithTimeout(`${checked.origin}/storage/v1/bucket`, {
      method: 'GET',
      headers: {
        Accept: 'application/json',
        apikey: serviceKey,
        Authorization: `Bearer ${serviceKey}`
      }
    });
    const buckets = Array.isArray(st.json) ? st.json.map((b) => ({ id: b.id, name: b.name, public: !!b.public })) : [];
    storageProbe = {
      ok: st.ok && Array.isArray(st.json),
      status: st.status,
      bucketCount: buckets.length,
      buckets,
      error: st.ok ? null : (st.error || (st.json && st.json.message) || `HTTP ${st.status}`)
    };
  }

  let functionsProbe = { ok: false, skipped: true, reason: 'PAT Supabase belum diisi' };
  const cleanPat = String(pat || (cfg && cfg.pat) || '').trim();
  if (cleanPat) {
    const mgmt = await fetchJsonWithTimeout(`https://api.supabase.com/v1/projects/${encodeURIComponent(checked.projectRef)}/functions`, {
      method: 'GET',
      headers: {
        Accept: 'application/json',
        Authorization: `Bearer ${cleanPat}`
      }
    });
    const fns = Array.isArray(mgmt.json)
      ? mgmt.json.map((f) => ({ slug: f.slug, name: f.name, status: f.status, verify_jwt: !!f.verify_jwt }))
      : [];
    functionsProbe = {
      ok: mgmt.ok && Array.isArray(mgmt.json),
      status: mgmt.status,
      functionCount: fns.length,
      functions: fns,
      error: mgmt.ok ? null : (mgmt.error || (mgmt.json && mgmt.json.message) || `HTTP ${mgmt.status}`)
    };
  }

  const summaryParts = [];
  if (restProbe.ok) {
    summaryParts.push(`REST OK (${tableCount != null ? `${tableCount} tabel` : 'terhubung'}, ${rpcCount != null ? `${rpcCount} RPC` : '0 RPC'})`);
  } else {
    summaryParts.push(`REST gagal (${restProbe.error || `HTTP ${restProbe.status}`})`);
  }
  if (!storageProbe.skipped) {
    summaryParts.push(storageProbe.ok ? `Storage OK (${storageProbe.bucketCount} bucket)` : `Storage gagal (${storageProbe.error})`);
  }
  if (!functionsProbe.skipped) {
    summaryParts.push(functionsProbe.ok ? `Edge Functions OK (${functionsProbe.functionCount})` : `PAT/Edge gagal (${functionsProbe.error})`);
  }
  if (pooler.configured) {
    summaryParts.push(pooler.ok ? `Pooler ${pooler.isSessionPooler ? 'Session :5432 OK' : `:${pooler.port} valid`}` : `Pooler invalid (${pooler.error})`);
  }

  const isEmptyProject = !!(restProbe.ok && tableCount === 0 && (storageProbe.skipped || (storageProbe.ok && storageProbe.bucketCount === 0)));
  if (isEmptyProject && !storageProbe.skipped) {
    summaryParts.push('Target Kosong & Siap Restore');
  } else if (restProbe.ok && ((tableCount || 0) > 0 || (storageProbe.bucketCount || 0) > 0)) {
    summaryParts.push('Target Terisi (Siap Mirror-Sync)');
  }

  return {
    ok: restProbe.ok && (!pooler.configured || pooler.ok) && (storageProbe.skipped || storageProbe.ok) && (functionsProbe.skipped || functionsProbe.ok),
    origin: checked.origin,
    projectRef: checked.projectRef,
    isEmptyProject,
    summary: summaryParts.join(' · '),
    rest: {
      ok: restProbe.ok,
      status: restProbe.status,
      tableCount,
      rpcCount,
      error: restProbe.ok ? null : (restProbe.error || (restProbe.json && restProbe.json.message) || `HTTP ${restProbe.status}`)
    },
    storage: storageProbe,
    functions: functionsProbe,
    pooler
  };
}

app.use(express.json({ limit: '1mb' }));

app.use((req, res, next) => {
  const reqPath = decodeURIComponent(req.path || '');
  if (/^\/(?:database|tests|\.git|\.aistudio)(?:\/|$)/i.test(reqPath)
      || /^\/(?:PROGRESS_ANALYSIS\.md|AI_CONTEXT)/i.test(reqPath)) {
    return res.status(404).end();
  }
  next();
});

app.post('/api/migration/probe', async (req, res) => {
  try {
    const body = (req && req.body && typeof req.body === 'object') ? req.body : {};
    const side = body.side === 'target' ? 'target' : (body.side === 'source' ? 'source' : null);
    const flatCfg = body.supabaseUrl ? {
      url: body.supabaseUrl,
      anonKey: body.anonKey,
      serviceRoleKey: body.serviceRoleKey,
      poolerUri: body.poolerUri,
      pat: body.pat
    } : null;

    const sourceCfg = body.source || (side === 'source' || (!side && flatCfg) ? flatCfg : null);
    const targetCfg = body.target || (side === 'target' ? flatCfg : null);
    const sourcePat = body.sourcePat || (sourceCfg && sourceCfg.pat) || '';
    const targetPat = body.targetPat || (targetCfg && targetCfg.pat) || sourcePat || '';

    const sourceResult = (sourceCfg && String(sourceCfg.url || '').trim())
      ? await probeSupabaseSide(sourceCfg, sourcePat)
      : (side === 'source' ? await probeSupabaseSide(sourceCfg || {}, sourcePat) : null);
    const targetResult = (targetCfg && String(targetCfg.url || '').trim())
      ? await probeSupabaseSide(targetCfg, targetPat)
      : (side === 'target' ? await probeSupabaseSide(targetCfg || {}, targetPat) : null);

    if (!sourceResult && !targetResult) {
      return res.status(400).json({ ok: false, error: 'URL Supabase wajib diisi.' });
    }
    if (side === 'source' && sourceResult && !sourceResult.ok && /HTTPS|valid|wajib/i.test(String(sourceResult.error || ''))) {
      return res.status(400).json({ ok: false, error: sourceResult.error, source: sourceResult });
    }
    if (side === 'target' && targetResult && !targetResult.ok && /HTTPS|valid|wajib/i.test(String(targetResult.error || ''))) {
      return res.status(400).json({ ok: false, error: targetResult.error, target: targetResult });
    }

    const activeRes = side === 'target' ? targetResult : (sourceResult || targetResult);
    return res.json({
      ok: (!sourceResult || sourceResult.ok) && (!targetResult || targetResult.ok),
      mode: 'light_readonly_probe',
      checkedAt: new Date().toISOString(),
      summary: (activeRes && (activeRes.summary || activeRes.error)) || '',
      source: sourceResult,
      target: targetResult
    });
  } catch (err) {
    return res.status(400).json({
      ok: false,
      error: err && err.message ? err.message : 'Gagal menjalankan test ringan.'
    });
  }
});

async function fetchTableRowsPaginated(origin, headers, tableName, pageSize = 1000) {
  const rows = [];
  let offset = 0;
  for (let page = 0; page < 200; page++) {
    const resp = await fetchJsonWithTimeout(
      `${origin}/rest/v1/${encodeURIComponent(tableName)}?select=*`,
      {
        method: 'GET',
        headers: {
          ...headers,
          Range: `${offset}-${offset + pageSize - 1}`
        }
      },
      15000
    );
    if (!resp.ok || !Array.isArray(resp.json)) {
      return { ok: false, rows, error: resp.error || (resp.json && resp.json.message) || `HTTP ${resp.status}` };
    }
    rows.push(...resp.json);
    if (resp.json.length < pageSize) {
      return { ok: true, rows };
    }
    offset += pageSize;
  }
  return { ok: true, rows };
}

async function listStorageObjectsRecursive(origin, headers, bucketId, prefix = '') {
  const files = [];
  let offset = 0;
  const limit = 100;
  while (true) {
    const resp = await fetchJsonWithTimeout(
      `${origin}/storage/v1/object/list/${encodeURIComponent(bucketId)}`,
      {
        method: 'POST',
        headers: { ...headers, 'Content-Type': 'application/json' },
        body: JSON.stringify({ prefix, limit, offset, sortBy: { column: 'name', order: 'asc' } })
      },
      15000
    );
    if (!resp.ok || !Array.isArray(resp.json)) {
      return { ok: false, files, error: resp.error || (resp.json && resp.json.message) || `HTTP ${resp.status}` };
    }
    for (const item of resp.json) {
      if (!item || !item.name) continue;
      const fullPath = prefix ? `${prefix}/${item.name}` : item.name;
      if (item.id == null) {
        const sub = await listStorageObjectsRecursive(origin, headers, bucketId, fullPath);
        if (!sub.ok) return sub;
        files.push(...sub.files);
      } else {
        files.push({
          path: fullPath,
          mimeType: (item.metadata && item.metadata.mimetype) || 'application/octet-stream'
        });
      }
    }
    if (resp.json.length < limit) break;
    offset += limit;
  }
  return { ok: true, files };
}

function extractOpenApiSchemaMeta(openApiJson) {
  const definitions = (openApiJson && openApiJson.definitions && typeof openApiJson.definitions === 'object')
    ? openApiJson.definitions
    : {};
  const fallbackPkMap = {
    karyawan: ['employee_id'],
    lokasi_kantor: ['cabang'],
    master_cuti: ['kode'],
    rh_app_rules: ['rule_key'],
    hris_feature_migrations: ['migration_key']
  };
  const pkMap = {};
  const fkDeps = {};
  Object.keys(definitions).forEach((tbl) => {
    const def = definitions[tbl];
    const props = (def && def.properties && typeof def.properties === 'object') ? def.properties : {};
    const pks = [];
    const deps = [];
    Object.keys(props).forEach((col) => {
      const desc = String((props[col] && props[col].description) || '');
      if (/<pk\s*\/?>/i.test(desc)) pks.push(col);
      const fkMatch = desc.match(/<fk\s+table=['"]([^'"]+)['"]/i);
      if (fkMatch && fkMatch[1] && fkMatch[1] !== tbl && !deps.includes(fkMatch[1])) {
        deps.push(fkMatch[1]);
      }
    });
    if (pks.length) pkMap[tbl] = pks;
    else if (fallbackPkMap[tbl]) pkMap[tbl] = fallbackPkMap[tbl];
    else if (props.id) pkMap[tbl] = ['id'];
    fkDeps[tbl] = deps;
  });
  return { pkMap, fkDeps };
}

function sortTablesByFkOrder(tables, priorityOrder, fkDeps) {
  const prioIdx = new Map(priorityOrder.map((t, i) => [t, i]));
  const remaining = new Set(tables);
  const visited = new Set();
  const visiting = new Set();
  const topo = [];
  const sortedCandidates = [...tables].sort((a, b) => {
    const ia = prioIdx.has(a) ? prioIdx.get(a) : 9999;
    const ib = prioIdx.has(b) ? prioIdx.get(b) : 9999;
    return ia !== ib ? ia - ib : a.localeCompare(b);
  });
  function visit(tbl) {
    if (visited.has(tbl) || visiting.has(tbl)) return;
    visiting.add(tbl);
    const deps = Array.isArray(fkDeps[tbl]) ? fkDeps[tbl] : [];
    for (const parent of deps) {
      if (remaining.has(parent)) visit(parent);
    }
    visiting.delete(tbl);
    visited.add(tbl);
    topo.push(tbl);
  }
  for (const tbl of sortedCandidates) visit(tbl);
  return topo;
}

function buildRowPkKey(row, pkCols) {
  return pkCols.map((c) => JSON.stringify(row && row[c] !== undefined ? row[c] : null)).join('|');
}

function stableRowSignature(row) {
  if (!row || typeof row !== 'object') return String(row);
  const keys = Object.keys(row).sort();
  const obj = {};
  for (const k of keys) obj[k] = row[k];
  return JSON.stringify(obj);
}

async function backupSupabaseJson(cfg) {
  const checked = validateSupabaseOrigin(cfg && cfg.url);
  if (!checked.ok) {
    return { ok: false, status: 400, error: checked.error };
  }
  const serviceKey = String((cfg && cfg.serviceRoleKey) || '').trim();
  if (!serviceKey) {
    return { ok: false, status: 400, error: 'Service Role Key Sumber wajib diisi untuk snapshot data penuh.' };
  }
  const headers = {
    Accept: 'application/json',
    apikey: serviceKey,
    Authorization: `Bearer ${serviceKey}`
  };
  const openApi = await fetchJsonWithTimeout(`${checked.origin}/rest/v1/`, { method: 'GET', headers }, 12000);
  if (!openApi.ok || !openApi.json || !openApi.json.paths || typeof openApi.json.paths !== 'object') {
    return {
      ok: false,
      status: openApi.status || 502,
      error: openApi.error || (openApi.json && openApi.json.message) || `Gagal membaca skema REST (HTTP ${openApi.status || 0}).`
    };
  }
  const tableNames = Object.keys(openApi.json.paths)
    .filter((p) => p && p !== '/' && !p.startsWith('/rpc/'))
    .map((p) => p.replace(/^\//, ''))
    .filter((name) => /^[a-zA-Z0-9_.-]+$/.test(name))
    .sort();

  const tables = {};
  const counts = {};
  const errors = {};
  let rowTotal = 0;

  for (let i = 0; i < tableNames.length; i += 4) {
    const batch = tableNames.slice(i, i + 4);
    await Promise.all(batch.map(async (tbl) => {
      const resTbl = await fetchTableRowsPaginated(checked.origin, headers, tbl, 1000);
      if (resTbl.ok) {
        tables[tbl] = resTbl.rows;
        counts[tbl] = resTbl.rows.length;
        rowTotal += resTbl.rows.length;
      } else {
        tables[tbl] = [];
        counts[tbl] = 0;
        errors[tbl] = resTbl.error;
      }
    }));
  }

  const bucketResp = await fetchJsonWithTimeout(`${checked.origin}/storage/v1/bucket`, { method: 'GET', headers }, 9000);
  const buckets = Array.isArray(bucketResp.json)
    ? bucketResp.json.map((b) => ({ id: b.id, name: b.name, public: !!b.public, file_size_limit: b.file_size_limit || null }))
    : [];

  return {
    ok: true,
    mode: 'rest_json_snapshot',
    exportedAt: new Date().toISOString(),
    projectRef: checked.projectRef,
    origin: checked.origin,
    tableCount: tableNames.length,
    rowTotal,
    counts,
    buckets,
    tables,
    errors,
    schemaMeta: extractOpenApiSchemaMeta(openApi.json)
  };
}

async function syncSupabaseDataAndStorage(cfg) {
  const srcChecked = validateSupabaseOrigin(cfg && cfg.sourceUrl);
  if (!srcChecked.ok) return { ok: false, status: 400, error: `Sumber: ${srcChecked.error}` };
  const tgtChecked = validateSupabaseOrigin(cfg && cfg.targetUrl);
  if (!tgtChecked.ok) return { ok: false, status: 400, error: `Target: ${tgtChecked.error}` };
  if (srcChecked.origin === tgtChecked.origin) {
    return { ok: false, status: 400, error: 'URL Sumber dan Target tidak boleh sama.' };
  }
  const srcKey = String((cfg && cfg.sourceServiceKey) || '').trim();
  const tgtKey = String((cfg && cfg.targetServiceKey) || '').trim();
  if (!srcKey || !tgtKey) {
    return { ok: false, status: 400, error: 'Service Role Key Sumber dan Target wajib diisi.' };
  }

  const srcHeaders = { Accept: 'application/json', apikey: srcKey, Authorization: `Bearer ${srcKey}` };
  const tgtHeaders = { Accept: 'application/json', apikey: tgtKey, Authorization: `Bearer ${tgtKey}` };

  // Cek kesiapan Target terlebih dahulu
  const [tgtOpenApi, tgtBucketsResp] = await Promise.all([
    fetchJsonWithTimeout(`${tgtChecked.origin}/rest/v1/`, { method: 'GET', headers: tgtHeaders }, 12000),
    fetchJsonWithTimeout(`${tgtChecked.origin}/storage/v1/bucket`, { method: 'GET', headers: tgtHeaders }, 9000)
  ]);
  if (!tgtOpenApi.ok || !tgtOpenApi.json || !tgtOpenApi.json.paths) {
    return { ok: false, status: 502, error: 'Gagal menghubungi Target Supabase (periksa URL & Service Role Key Target).' };
  }
  const targetTables = Object.keys(tgtOpenApi.json.paths)
    .filter((p) => p && p !== '/' && !p.startsWith('/rpc/'))
    .map((p) => p.replace(/^\//, ''));
  const targetBuckets = Array.isArray(tgtBucketsResp.json) ? tgtBucketsResp.json : [];

  // Cek apakah target masih memiliki data baris / file bucket jika allowNonEmptyTarget !== true
  if (cfg && cfg.allowNonEmptyTarget !== true) {
    let occupiedReason = '';
    if (targetBuckets.length > 0) {
      occupiedReason = `Target sudah memiliki ${targetBuckets.length} bucket Storage`;
    }
    if (!occupiedReason && targetTables.includes('karyawan')) {
      const sample = await fetchJsonWithTimeout(`${tgtChecked.origin}/rest/v1/karyawan?select=employee_id&limit=1`, { method: 'GET', headers: tgtHeaders }, 8000);
      if (sample.ok && Array.isArray(sample.json) && sample.json.length > 0) {
        occupiedReason = 'Target sudah memiliki data karyawan aktif';
      }
    }
    if (occupiedReason) {
      return {
        ok: false,
        status: 409,
        requiresConfirmNonEmpty: true,
        error: `${occupiedReason}. Konfirmasi mirror-sync agar data/file Target yang berbeda dihapus/diperbaiki dan data kurang dilengkapi dari Sumber.`
      };
    }
  }

  // 1. Mirror-sync semua bucket & file fisik Storage menggunakan Service Role Key
  const srcBucketsResp = await fetchJsonWithTimeout(`${srcChecked.origin}/storage/v1/bucket`, { method: 'GET', headers: srcHeaders }, 9000);
  const srcBuckets = Array.isArray(srcBucketsResp.json) ? srcBucketsResp.json : [];
  const tgtBucketIds = new Set(targetBuckets.map((b) => String(b.id || b.name)));
  let bucketsSynced = 0;
  let filesCopied = 0;
  let filesDeleted = 0;
  const storageErrors = [];

  for (const b of srcBuckets) {
    if (!b || !b.id) continue;
    const bucketBody = JSON.stringify({
      id: b.id,
      name: b.name || b.id,
      public: !!b.public,
      file_size_limit: b.file_size_limit || null,
      allowed_mime_types: b.allowed_mime_types || null
    });
    if (!tgtBucketIds.has(String(b.id))) {
      const createResp = await fetchJsonWithTimeout(
        `${tgtChecked.origin}/storage/v1/bucket`,
        { method: 'POST', headers: { ...tgtHeaders, 'Content-Type': 'application/json' }, body: bucketBody },
        10000
      );
      if (!createResp.ok && createResp.status !== 409) {
        storageErrors.push(`Bucket ${b.id}: ${createResp.error || `HTTP ${createResp.status}`}`);
        continue;
      }
    } else {
      await fetchJsonWithTimeout(
        `${tgtChecked.origin}/storage/v1/bucket/${encodeURIComponent(b.id)}`,
        { method: 'PUT', headers: { ...tgtHeaders, 'Content-Type': 'application/json' }, body: bucketBody },
        10000
      );
    }
    bucketsSynced++;
    const [srcListed, tgtListed] = await Promise.all([
      listStorageObjectsRecursive(srcChecked.origin, srcHeaders, b.id),
      listStorageObjectsRecursive(tgtChecked.origin, tgtHeaders, b.id)
    ]);
    if (!srcListed.ok) {
      storageErrors.push(`List Sumber ${b.id}: ${srcListed.error}`);
      continue;
    }
    const srcPathSet = new Set(srcListed.files.map((f) => f.path));
    if (tgtListed.ok && tgtListed.files.length) {
      const stalePaths = tgtListed.files.map((f) => f.path).filter((p) => !srcPathSet.has(p));
      for (let i = 0; i < stalePaths.length; i += 100) {
        const prefixChunk = stalePaths.slice(i, i + 100);
        const delResp = await fetchJsonWithTimeout(
          `${tgtChecked.origin}/storage/v1/object/${encodeURIComponent(b.id)}`,
          {
            method: 'DELETE',
            headers: { ...tgtHeaders, 'Content-Type': 'application/json' },
            body: JSON.stringify({ prefixes: prefixChunk })
          },
          15000
        );
        if (delResp.ok) filesDeleted += prefixChunk.length;
        else storageErrors.push(`Hapus file usang ${b.id}: ${delResp.error || `HTTP ${delResp.status}`}`);
      }
    }
    for (let i = 0; i < srcListed.files.length; i += 4) {
      const batch = srcListed.files.slice(i, i + 4);
      await Promise.all(batch.map(async (f) => {
        try {
          const encPath = f.path.split('/').map((seg) => encodeURIComponent(seg)).join('/');
          const dl = await fetch(`${srcChecked.origin}/storage/v1/object/${encodeURIComponent(b.id)}/${encPath}`, {
            method: 'GET',
            headers: { apikey: srcKey, Authorization: `Bearer ${srcKey}` }
          });
          if (!dl.ok) {
            storageErrors.push(`Unduh ${b.id}/${f.path}: HTTP ${dl.status}`);
            return;
          }
          const buf = Buffer.from(await dl.arrayBuffer());
          const contentType = dl.headers.get('content-type') || f.mimeType || 'application/octet-stream';
          const up = await fetch(`${tgtChecked.origin}/storage/v1/object/${encodeURIComponent(b.id)}/${encPath}`, {
            method: 'POST',
            headers: {
              apikey: tgtKey,
              Authorization: `Bearer ${tgtKey}`,
              'Content-Type': contentType,
              'x-upsert': 'true'
            },
            body: buf
          });
          if (up.ok) filesCopied++;
          else storageErrors.push(`Unggah ${b.id}/${f.path}: HTTP ${up.status}`);
        } catch (err) {
          storageErrors.push(`${b.id}/${f.path}: ${err && err.message ? err.message : 'Gagal transfer'}`);
        }
      }));
    }
  }

  // 2. Mirror-sync data tabel jika skema tabel di Target sudah dibuat
  let rowsCopied = 0;
  let rowsDeleted = 0;
  let tablesSynced = 0;
  const tableErrors = [];
  if (targetTables.length === 0) {
    return {
      ok: storageErrors.length === 0,
      schemaMissingOnTarget: true,
      bucketsSynced,
      filesCopied,
      filesDeleted,
      tablesSynced: 0,
      rowsCopied: 0,
      rowsDeleted: 0,
      storageErrors,
      tableErrors,
      summary: `Storage tersinkron (${bucketsSynced} bucket, ${filesCopied} file disalin, ${filesDeleted} file usang dihapus). Skema SQL Target masih kosong (0 tabel) — jalankan SQL skema di Target lalu ulangi untuk menyinkronkan isi tabel.`
    };
  }

  const backup = await backupSupabaseJson({ url: srcChecked.origin, serviceRoleKey: srcKey });
  if (!backup.ok) return backup;

  const priorityOrder = [
    'lokasi_kantor', 'master_cuti', 'rh_app_rules', 'hris_feature_migrations',
    'karyawan', 'karyawan_face_history', 'karyawan_kontrak_history', 'karyawan_jabatan_history',
    'karyawan_pendidikan_history', 'karyawan_keluarga', 'karyawan_darurat',
    'absensi', 'pengajuan_cuti', 'hr_reimbursement_requests', 'reimbursement_requests', 'sales_checkpoints',
    'hris_approval_digest_logs', 'notifikasi', 'activity_log', 'activity_logs'
  ];
  const tgtMeta = extractOpenApiSchemaMeta(tgtOpenApi.json);
  const srcMeta = backup.schemaMeta || { pkMap: {}, fkDeps: {} };
  const mergedFkDeps = Object.assign({}, srcMeta.fkDeps || {}, tgtMeta.fkDeps || {});
  const mergedPkMap = Object.assign({}, srcMeta.pkMap || {}, tgtMeta.pkMap || {});

  const targetTableSet = new Set(targetTables);
  const allSrcTables = Object.keys(backup.tables || {}).filter((t) => targetTableSet.has(t));
  const orderedParentsFirst = sortTablesByFkOrder(allSrcTables, priorityOrder, mergedFkDeps);
  const orderedChildrenFirst = [...orderedParentsFirst].reverse();

  // Baca kondisi Target saat ini agar bisa menghapus baris yang berbeda/usang & menambah baris yang kurang
  const targetRowsByTable = {};
  for (let i = 0; i < orderedParentsFirst.length; i += 4) {
    const batch = orderedParentsFirst.slice(i, i + 4);
    await Promise.all(batch.map(async (tbl) => {
      const r = await fetchTableRowsPaginated(tgtChecked.origin, tgtHeaders, tbl, 1000);
      if (r.ok) targetRowsByTable[tbl] = r.rows;
    }));
  }

  async function deleteStaleRows(tbl, pkCols, staleRows) {
    if (!staleRows.length || !pkCols || !pkCols.length) return { ok: true, count: 0 };
    let removed = 0;
    if (pkCols.length === 1) {
      const col = pkCols[0];
      const vals = staleRows.map((r) => r[col]).filter((v) => v !== null && v !== undefined && v !== '');
      for (let i = 0; i < vals.length; i += 40) {
        const chunk = vals.slice(i, i + 40);
        const inList = chunk.map((v) => (typeof v === 'number' ? String(v) : `"${String(v).replace(/"/g, '\\"')}"`)).join(',');
        const resp = await fetchJsonWithTimeout(
          `${tgtChecked.origin}/rest/v1/${encodeURIComponent(tbl)}?${encodeURIComponent(col)}=in.(${encodeURIComponent(inList)})`,
          { method: 'DELETE', headers: { ...tgtHeaders, Prefer: 'return=minimal' } },
          20000
        );
        if (!resp.ok) {
          return { ok: false, count: removed, error: resp.error || (resp.json && resp.json.message) || `HTTP ${resp.status}` };
        }
        removed += chunk.length;
      }
      return { ok: true, count: removed };
    }
    for (const r of staleRows) {
      const qs = pkCols.map((c) => `${encodeURIComponent(c)}=eq.${encodeURIComponent(String(r[c]))}`).join('&');
      const resp = await fetchJsonWithTimeout(
        `${tgtChecked.origin}/rest/v1/${encodeURIComponent(tbl)}?${qs}`,
        { method: 'DELETE', headers: { ...tgtHeaders, Prefer: 'return=minimal' } },
        15000
      );
      if (!resp.ok) {
        return { ok: false, count: removed, error: resp.error || (resp.json && resp.json.message) || `HTTP ${resp.status}` };
      }
      removed++;
    }
    return { ok: true, count: removed };
  }

  // Fase 2A: Hapus baris Target yang tidak ada pada Sumber (berurutan Anak -> Induk)
  const deferredDeletes = [];
  for (const tbl of orderedChildrenFirst) {
    const pkCols = mergedPkMap[tbl];
    const tgtRows = targetRowsByTable[tbl];
    const srcRows = backup.tables[tbl] || [];
    if (!pkCols || !pkCols.length || !Array.isArray(tgtRows) || !tgtRows.length) continue;
    const srcKeySet = new Set(srcRows.map((r) => buildRowPkKey(r, pkCols)));
    const staleRows = tgtRows.filter((r) => !srcKeySet.has(buildRowPkKey(r, pkCols)));
    if (!staleRows.length) continue;
    const delRes = await deleteStaleRows(tbl, pkCols, staleRows);
    if (delRes.ok) rowsDeleted += delRes.count;
    else deferredDeletes.push({ tbl, pkCols, staleRows, firstError: delRes.error });
  }
  for (const item of deferredDeletes) {
    const retryDel = await deleteStaleRows(item.tbl, item.pkCols, item.staleRows);
    if (retryDel.ok) rowsDeleted += retryDel.count;
    else tableErrors.push(`Hapus ${item.tbl}: ${retryDel.error || item.firstError}`);
  }

  async function upsertTableRows(tbl, rows) {
    if (!rows.length) return { ok: true, count: 0 };
    let inserted = 0;
    for (let i = 0; i < rows.length; i += 200) {
      const chunk = rows.slice(i, i + 200);
      const resp = await fetchJsonWithTimeout(
        `${tgtChecked.origin}/rest/v1/${encodeURIComponent(tbl)}`,
        {
          method: 'POST',
          headers: {
            ...tgtHeaders,
            'Content-Type': 'application/json',
            Prefer: 'resolution=merge-duplicates,return=minimal'
          },
          body: JSON.stringify(chunk)
        },
        20000
      );
      if (!resp.ok) {
        return { ok: false, error: resp.error || (resp.json && resp.json.message) || `HTTP ${resp.status}` };
      }
      inserted += chunk.length;
    }
    return { ok: true, count: inserted };
  }

  // Fase 2B: Lengkapi baris yang kurang & perbaiki baris yang berbeda (Induk -> Anak + retry pass)
  const deferredUpserts = [];
  for (const tbl of orderedParentsFirst) {
    const srcRows = backup.tables[tbl] || [];
    if (!srcRows.length) {
      tablesSynced++;
      continue;
    }
    const pkCols = mergedPkMap[tbl];
    const tgtRows = targetRowsByTable[tbl];
    let rowsToWrite = srcRows;
    if (pkCols && pkCols.length && Array.isArray(tgtRows)) {
      const tgtByPk = new Map(tgtRows.map((r) => [buildRowPkKey(r, pkCols), stableRowSignature(r)]));
      rowsToWrite = srcRows.filter((r) => tgtByPk.get(buildRowPkKey(r, pkCols)) !== stableRowSignature(r));
    }
    if (!rowsToWrite.length) {
      tablesSynced++;
      continue;
    }
    const r = await upsertTableRows(tbl, rowsToWrite);
    if (r.ok) {
      tablesSynced++;
      rowsCopied += r.count;
    } else {
      deferredUpserts.push({ tbl, rows: rowsToWrite, firstError: r.error });
    }
  }
  for (const item of deferredUpserts) {
    const retry = await upsertTableRows(item.tbl, item.rows);
    if (retry.ok) {
      tablesSynced++;
      rowsCopied += retry.count;
    } else {
      tableErrors.push(`${item.tbl}: ${retry.error || item.firstError}`);
    }
  }

  return {
    ok: storageErrors.length === 0 && tableErrors.length === 0,
    schemaMissingOnTarget: false,
    bucketsSynced,
    filesCopied,
    filesDeleted,
    tablesSynced,
    rowsCopied,
    rowsDeleted,
    storageErrors,
    tableErrors,
    summary: `Mirror-Sync selesai: ${tablesSynced} tabel (${rowsCopied} disalin/diperbaiki, ${rowsDeleted} usang dihapus), ${bucketsSynced} bucket (${filesCopied} file disalin, ${filesDeleted} file usang dihapus).`
  };
}

app.post('/api/migration/backup-json', async (req, res) => {
  try {
    const body = (req && req.body && typeof req.body === 'object') ? req.body : {};
    const result = await backupSupabaseJson({
      url: body.url || body.supabaseUrl,
      serviceRoleKey: body.serviceRoleKey
    });
    if (!result.ok) {
      return res.status(result.status || 400).json(result);
    }
    return res.json(result);
  } catch (err) {
    return res.status(500).json({
      ok: false,
      error: err && err.message ? err.message : 'Gagal membuat backup JSON.'
    });
  }
});

app.post('/api/migration/sync-to-target', async (req, res) => {
  try {
    const body = (req && req.body && typeof req.body === 'object') ? req.body : {};
    const result = await syncSupabaseDataAndStorage({
      sourceUrl: body.sourceUrl || (body.source && body.source.url),
      sourceServiceKey: body.sourceServiceKey || (body.source && body.source.serviceRoleKey),
      targetUrl: body.targetUrl || (body.target && body.target.url),
      targetServiceKey: body.targetServiceKey || (body.target && body.target.serviceRoleKey),
      allowNonEmptyTarget: body.allowNonEmptyTarget === true
    });
    if (!result.ok && result.status) {
      return res.status(result.status).json(result);
    }
    return res.json(result);
  } catch (err) {
    return res.status(500).json({
      ok: false,
      error: err && err.message ? err.message : 'Gagal menyinkronkan data ke Target.'
    });
  }
});

app.use('/api', (req, res) => {
  return res.status(404).json({ ok: false, error: 'Endpoint API tidak ditemukan.' });
});

app.use((err, req, res, next) => {
  if (req && /^\/api(?:\/|$)/i.test(String(req.path || req.originalUrl || ''))) {
    return res.status((err && err.status) || 500).json({
      ok: false,
      error: (err && err.message) || 'Terjadi kesalahan pada server API.'
    });
  }
  return next(err);
});

app.get(['/dashboard', '/dashboard/', '/dashboard/index.html'], (req, res) => {
  res.setHeader('Cache-Control', 'no-cache, no-store, must-revalidate');
  res.setHeader('Pragma', 'no-cache');
  res.setHeader('Expires', '0');
  res.sendFile(path.join(__dirname, 'dashboard', 'index.html'));
});

app.use(express.static(__dirname, {
  setHeaders(res, filePath) {
    const base = path.basename(filePath);
    if (base === 'sw.js' || base === 'index.html' || base === 'manifest.webmanifest') {
      res.setHeader('Cache-Control', 'no-cache, no-store, must-revalidate');
      res.setHeader('Pragma', 'no-cache');
      res.setHeader('Expires', '0');
    }
    if (base === 'manifest.webmanifest') {
      res.setHeader('Content-Type', 'application/manifest+json; charset=utf-8');
    }
  }
}));

app.get('*', (req, res) => {
  res.setHeader('Cache-Control', 'no-cache, no-store, must-revalidate');
  res.setHeader('Pragma', 'no-cache');
  res.setHeader('Expires', '0');
  res.sendFile(path.join(__dirname, 'index.html'));
});

if (require.main === module) {
  app.listen(PORT, HOST, () => {
    console.log(`ReHolz HRIS server listening on http://${HOST}:${PORT}`);
  });
}

module.exports = {
  app,
  validateSupabaseOrigin,
  isValidSessionPoolerUri,
  probeSupabaseSide,
  backupSupabaseJson,
  syncSupabaseDataAndStorage
};
