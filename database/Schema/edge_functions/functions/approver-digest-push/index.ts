// supabase/functions/approver-digest-push/index.ts
// Edge Function pengirim notifikasi approval pukul 10:00 WIB (Web Push OS/PWA + Realtime digest).
// Deploy terpisah di Supabase Edge Functions dengan Secrets:
//   - VAPID_PUBLIC_KEY
//   - VAPID_PRIVATE_KEY
//   - VAPID_SUBJECT (mis. mailto:hris@reholz.id)
//   - DIGEST_WORKER_SECRET (cocok dengan secret Vault `digest_worker_secret` untuk pg_cron)

import { serve } from 'https://deno.land/std@0.224.0/http/server.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import webpush from 'npm:web-push@3.6.7'

const SUPABASE_URL = Deno.env.get('SUPABASE_URL') ?? ''
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? ''
const DIGEST_WORKER_SECRET = Deno.env.get('DIGEST_WORKER_SECRET') ?? ''
const VAPID_PUBLIC_KEY = Deno.env.get('VAPID_PUBLIC_KEY') ?? ''
const VAPID_PRIVATE_KEY = Deno.env.get('VAPID_PRIVATE_KEY') ?? ''
const VAPID_SUBJECT = Deno.env.get('VAPID_SUBJECT') ?? 'mailto:hris@reholz.id'

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type, x-digest-secret',
  'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
}

const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY, {
  auth: { persistSession: false, autoRefreshToken: false },
})

type PushSub = {
  id: string
  endpoint: string
  p256dh: string
  auth: string
}

type DigestRow = {
  log_id: string
  digest_date: string
  employee_id: string
  nama: string
  pending_total: number
  title: string
  body: string
  subscriptions: PushSub[]
}

serve(async (req: Request) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders })
  }

  const reqUrl = new URL(req.url)
  const action = reqUrl.searchParams.get('action') ?? ''

  // Endpoint publik untuk membagikan VAPID Public Key ke client PWA yang ingin mendaftar Web Push.
  if (req.method === 'GET' && action === 'public_key') {
    return json({
      ok: true,
      configured: Boolean(VAPID_PUBLIC_KEY),
      vapidPublicKey: VAPID_PUBLIC_KEY || null,
    })
  }

  if (req.method !== 'POST') {
    return json({ ok: false, error: 'Gunakan POST.' }, 405)
  }

  if (!SUPABASE_URL || !SUPABASE_SERVICE_ROLE_KEY) {
    return json({ ok: false, error: 'SUPABASE_URL atau SUPABASE_SERVICE_ROLE_KEY belum tersedia.' }, 500)
  }

  let body: { action?: string; force?: boolean; digestDate?: string } = {}
  try {
    body = await req.json()
  } catch {
    body = {}
  }

  if (body.action === 'public_key') {
    return json({
      ok: true,
      configured: Boolean(VAPID_PUBLIC_KEY),
      vapidPublicKey: VAPID_PUBLIC_KEY || null,
    })
  }

  // Hanya boleh dipanggil oleh pg_cron / service dengan secret yang valid
  const providedSecret = req.headers.get('x-digest-secret') ?? ''
  const bearerToken = (req.headers.get('authorization') ?? '').replace(/^Bearer\s+/i, '')
  const authorizedByWorkerSecret = Boolean(DIGEST_WORKER_SECRET) && constantTimeEqual(providedSecret, DIGEST_WORKER_SECRET)
  const authorizedByServiceRole = constantTimeEqual(bearerToken, SUPABASE_SERVICE_ROLE_KEY)
  if (!authorizedByWorkerSecret && !authorizedByServiceRole) {
    return json({ ok: false, error: 'Tidak diizinkan.' }, 401)
  }

  const pushReady = Boolean(VAPID_PUBLIC_KEY && VAPID_PRIVATE_KEY)
  if (pushReady) {
    webpush.setVapidDetails(VAPID_SUBJECT, VAPID_PUBLIC_KEY, VAPID_PRIVATE_KEY)
  }

  const { data: collected, error: collectErr } = await supabase.rpc('rh_collect_daily_approver_digests', {
    p_digest_date: body.digestDate ?? null,
    p_force: Boolean(body.force),
  })

  if (collectErr) {
    return json({ ok: false, error: collectErr.message }, 500)
  }

  const digests = ((collected?.digests ?? []) as DigestRow[])
  let totalAttempted = 0
  let totalSucceeded = 0
  let totalDeactivated = 0
  const errors: string[] = []

  for (const row of digests) {
    const subs = Array.isArray(row.subscriptions) ? row.subscriptions : []
    let rowAttempted = 0
    let rowSucceeded = 0

    if (pushReady && subs.length > 0) {
      const pushPayload = JSON.stringify({
        title: row.title,
        body: row.body,
        pendingTotal: row.pending_total,
        digestDate: row.digest_date,
        tag: `reholz-approver-10wib-${row.digest_date}`,
        url: './?open=approvals',
      })

      for (const sub of subs) {
        if (!sub?.endpoint || !sub?.p256dh || !sub?.auth) continue
        rowAttempted++
        totalAttempted++
        try {
          await webpush.sendNotification(
            {
              endpoint: sub.endpoint,
              keys: { p256dh: sub.p256dh, auth: sub.auth },
            },
            pushPayload,
            { TTL: 43200, urgency: 'high' },
          )
          rowSucceeded++
          totalSucceeded++
        } catch (err: unknown) {
          const statusCode = Number((err as { statusCode?: number })?.statusCode ?? 0)
          const msg = err instanceof Error ? err.message : String(err)
          if (statusCode === 404 || statusCode === 410) {
            await supabase.rpc('rh_deactivate_push_endpoint', { p_endpoint: sub.endpoint })
            totalDeactivated++
          } else {
            errors.push(`${row.employee_id}: ${msg}`)
          }
        }
      }
    }

    await supabase.rpc('rh_mark_digest_push_result', {
      p_log_id: row.log_id,
      p_attempted: rowAttempted,
      p_succeeded: rowSucceeded,
    })
  }

  return json({
    ok: true,
    digest_date: collected?.digest_date ?? null,
    approvers_notified: digests.length,
    push_configured: pushReady,
    push_attempted: totalAttempted,
    push_succeeded: totalSucceeded,
    endpoints_deactivated: totalDeactivated,
    errors,
  })
})

function constantTimeEqual(a: string, b: string): boolean {
  if (!a || a.length !== b.length) return false
  let diff = 0
  for (let i = 0; i < a.length; i++) {
    diff |= a.charCodeAt(i) ^ b.charCodeAt(i)
  }
  return diff === 0
}

function json(payload: Record<string, unknown>, status = 200) {
  return new Response(JSON.stringify(payload), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  })
}
