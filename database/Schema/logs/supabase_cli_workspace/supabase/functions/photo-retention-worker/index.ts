// ReHolz HRIS — Photo retention worker
// Deploy as a SEPARATE Edge Function. Do not replace the existing `api` function.
// Uses Supabase Storage API for file deletion; never DELETE rows from storage.objects.

import { serve } from 'https://deno.land/std@0.224.0/http/server.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

const SUPABASE_URL = Deno.env.get('SUPABASE_URL') ?? ''
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? ''
const WORKER_SECRET = Deno.env.get('PHOTO_RETENTION_WORKER_SECRET') ?? ''

const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY, {
  auth: { persistSession: false, autoRefreshToken: false },
})

const MAX_BATCH_SIZE = 100 // Storage API permits up to 1000; use smaller batches
const MAX_BATCHES_PER_CALL = 50

type Candidate = {
  attendance_id: string | null
  object_path: string
  object_created_at: string
}

serve(async (req: Request) => {
  if (req.method !== 'POST') {
    return json({ success: false, error: 'Gunakan POST.' }, 405)
  }
  if (!SUPABASE_URL || !SUPABASE_SERVICE_ROLE_KEY || !WORKER_SECRET) {
    return json({ success: false, error: 'Konfigurasi secret worker belum lengkap.' }, 500)
  }

  const providedSecret = req.headers.get('x-retention-secret') ?? ''
  if (!constantTimeEqual(providedSecret, WORKER_SECRET)) {
    return json({ success: false, error: 'Tidak diizinkan.' }, 401)
  }

  let body: { action?: string; batchSize?: number; maxBatches?: number }
  try {
    body = await req.json()
  } catch {
    return json({ success: false, error: 'Body JSON tidak valid.' }, 400)
  }

  const action = String(body.action ?? 'run_due').trim().toLowerCase()
  if (!['preview_legacy', 'purge_legacy', 'run_due'].includes(action)) {
    return json({ success: false, error: 'Action tidak dikenal.' }, 400)
  }

  const batchSize = clampInteger(body.batchSize, 1, MAX_BATCH_SIZE, MAX_BATCH_SIZE)
  const maxBatches = clampInteger(body.maxBatches, 1, MAX_BATCHES_PER_CALL, 20)
  const mode = action === 'run_due' ? 'due' : 'legacy'

  try {
    if (action === 'preview_legacy') {
      const { data, error } = await supabase.rpc('retention_list_candidates', {
        p_mode: 'legacy',
        p_limit: batchSize,
      })
      if (error) throw new Error(`Gagal membaca kandidat: ${error.message}`)
      const candidates = (data ?? []) as Candidate[]
      return json({
        success: true,
        action,
        cutoffNote: 'Hanya objek evidence dengan nama ABS-...jpg yang dibuat sebelum waktu cutover migrasi.',
        returned: candidates.length,
        candidates,
        note: 'Preview ini tidak menghapus foto apa pun.',
      })
    }

    let deletedObjects = 0
    let markedAttendanceRows = 0
    let batches = 0
    const errors: string[] = []
    let hitBatchLimit = false

    for (let batchNo = 0; batchNo < maxBatches; batchNo++) {
      const { data, error } = await supabase.rpc('retention_list_candidates', {
        p_mode: mode,
        p_limit: batchSize,
      })
      if (error) throw new Error(`Gagal membaca kandidat retensi: ${error.message}`)

      const candidates = (data ?? []) as Candidate[]
      const paths = [...new Set(candidates.map((row) => String(row.object_path ?? '').trim()).filter(Boolean))]
      if (paths.length === 0) break

      // File objects must be deleted via the Storage API, not by SQL.
      const { error: removeError } = await supabase.storage.from('evidence').remove(paths)
      if (removeError) {
        throw new Error(`Penghapusan Storage gagal untuk batch ${batchNo + 1}: ${removeError.message}`)
      }

      deletedObjects += paths.length
      batches++

      // Preserve the attendance/audit rows and paths; only stamp foto_deleted_at.
      for (const path of paths) {
        const { data: marked, error: markError } = await supabase.rpc('retention_mark_deleted', {
          p_object_path: path,
        })
        if (markError) {
          errors.push(`Objek ${path} sudah dihapus, tetapi metadata belum ditandai: ${markError.message}`)
        } else {
          markedAttendanceRows += Number(marked ?? 0)
        }
      }

      if (paths.length < batchSize) break
      if (batchNo === maxBatches - 1) hitBatchLimit = true
    }

    return json({
      success: errors.length === 0,
      action,
      mode,
      batches,
      deletedObjects,
      markedAttendanceRows,
      hitBatchLimit,
      errors,
      note: action === 'purge_legacy'
        ? 'Pembersihan satu kali objek lama selesai/sebagian. Baris absensi tidak dihapus.'
        : 'Retensi jatuh tempo diproses. Baris absensi tidak dihapus.',
    }, errors.length ? 207 : 200)
  } catch (error) {
    return json({ success: false, action, error: error instanceof Error ? error.message : String(error) }, 500)
  }
})

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store' },
  })
}

function clampInteger(value: unknown, min: number, max: number, fallback: number): number {
  const n = Number(value)
  if (!Number.isFinite(n)) return fallback
  return Math.max(min, Math.min(max, Math.trunc(n)))
}

function constantTimeEqual(a: string, b: string): boolean {
  if (!a || !b || a.length !== b.length) return false
  let diff = 0
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i)
  return diff === 0
}
