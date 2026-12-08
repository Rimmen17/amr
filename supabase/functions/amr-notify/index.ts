// AMR Jobs: push notifications before a reminder's or a planned purchase's date.
// Called every 15 minutes by pg_cron (header x-cron-secret) and by the app's "Send test-notifikation" button (user JWT).
// Secrets: AMR_VAPID_PUBLIC, AMR_VAPID_PRIVATE. SUPABASE_URL and the secret key are built in.
// The cron header is checked against Vault secret amr_cron_secret through public.amr_cron_ok() (service role only).
// Deploy with JWT verification OFF: the cron call has no user token; this code checks both callers itself.
import webpush from 'npm:web-push@3.6.7';
import { createClient } from 'npm:@supabase/supabase-js@2.45.4';

const TZ = 'Europe/Copenhagen';
const ORIGIN = 'https://rimmen17.github.io';
// the project uses the new API keys (sb_secret_...); fall back to the legacy service role key if that is what is set
const secretKey = (() => { try { const k = JSON.parse(Deno.env.get('SUPABASE_SECRET_KEYS') || '{}'); return k.default || Object.values(k)[0]; } catch { return null; } })()
  || Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const sb = createClient(Deno.env.get('SUPABASE_URL')!, secretKey as string, { auth: { persistSession: false } });
webpush.setVapidDetails('https://rimmen17.github.io/amr/', Deno.env.get('AMR_VAPID_PUBLIC')!, Deno.env.get('AMR_VAPID_PRIVATE')!);

const cors = {
  'Access-Control-Allow-Origin': ORIGIN,
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } });

// local date and time in Denmark as 'YYYY-MM-DD' and 'HH:MM'
function local(d: Date) {
  const p = Object.fromEntries(new Intl.DateTimeFormat('en-CA', { timeZone: TZ, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })
    .formatToParts(d).map((x) => [x.type, x.value]));
  return { day: `${p.year}-${p.month}-${p.day}`, time: `${p.hour}:${p.minute}` };
}
const addDays = (day: string, n: number) => { const d = new Date(day + 'T12:00:00Z'); d.setUTCDate(d.getUTCDate() + n); return d.toISOString().slice(0, 10); };
const WHEN: Record<number, string> = { 0: 'I dag', 1: 'I morgen', 2: 'Om 2 dage', 3: 'Om 3 dage', 7: 'Om 1 uge', 14: 'Om 2 uger' };

type Sub = { endpoint: string; user_id: string; p256dh: string; auth: string };

// send to every phone of one user; drop subscriptions the push service says are gone
async function sendTo(subs: Sub[], msg: { title: string; body: string; tag: string }) {
  let ok = 0;
  for (const s of subs) {
    try {
      await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, JSON.stringify({ ...msg, url: './' }), { TTL: 6 * 3600 });
      ok++;
    } catch (err) {
      const code = (err as { statusCode?: number }).statusCode;
      if (code === 404 || code === 410) await sb.from('amr_push_subs').delete().eq('endpoint', s.endpoint);
      else console.error('push failed', code, (err as Error).message);
    }
  }
  return ok;
}

// claim keys before sending: only keys this run inserted are sent, so two runs can never send the same thing
async function claim(user: string, keys: string[]) {
  if (!keys.length) return new Set<string>();
  const { data, error } = await sb.from('amr_notify_sent').upsert(keys.map((key) => ({ user_id: user, key })), { onConflict: 'user_id,key', ignoreDuplicates: true }).select('key');
  if (error) throw error;
  return new Set((data || []).map((r: { key: string }) => r.key));
}

const lineOf = (e: { kind: string; title: string; job_id: string }, jobs: Map<string, string>) =>
  `${e.kind === 'husk' ? 'Husk' : 'Køb'}: ${e.title || '(uden tekst)'}${jobs.get(e.job_id) ? ' (' + jobs.get(e.job_id) + ')' : ''}`;
const bodyOf = (lines: string[]) => lines.slice(0, 5).join('\n') + (lines.length > 5 ? `\n+ ${lines.length - 5} mere` : '');

async function run() {
  const now = local(new Date());
  const { data: settings, error: se } = await sb.from('amr_notify_settings').select('*').eq('enabled', true);
  if (se) throw se;
  if (!settings?.length) return { sent: 0 };
  const { data: subsAll, error: pe } = await sb.from('amr_push_subs').select('endpoint,user_id,p256dh,auth');
  if (pe) throw pe;
  const [{ data: jobRows }, { data: entries, error: ee }] = await Promise.all([
    sb.from('amr_jobs').select('id,name'),
    sb.from('amr_entries').select('id,job_id,kind,day,title,done,photo,created_at')
      .in('kind', ['husk', 'koeb']).not('day', 'is', null).gte('day', addDays(now.day, -365)).lte('day', addDays(now.day, 14)),
  ]);
  if (ee) throw ee;
  const jobs = new Map((jobRows || []).map((j: { id: string; name: string }) => [j.id, j.name]));
  let sent = 0;
  for (const s of settings) {
    const subs = (subsAll || []).filter((x: Sub) => x.user_id === s.user_id);
    const at = String(s.at_time).slice(0, 5);
    if (!subs.length || now.time < at) continue;
    const moment = `${now.day} ${at}`;
    // a purchase with a receipt photo is already bought; anything created after today's notification time waits for the next one
    const open = (entries || []).filter((e) => s.kinds.includes(e.kind) && !(e.kind === 'husk' && e.done) && !(e.kind === 'koeb' && e.photo)
      && (() => { const c = local(new Date(e.created_at)); return `${c.day} ${c.time}` < moment; })());
    for (const o of [...s.offsets].sort((a: number, b: number) => a - b)) {
      const due = open.filter((e) => e.day === addDays(now.day, o));
      const got = await claim(s.user_id, due.map((e) => `${e.id}:${e.day}:${o}`));
      const list = due.filter((e) => got.has(`${e.id}:${e.day}:${o}`));
      if (!list.length) continue;
      if (await sendTo(subs, { title: `${WHEN[o] ?? 'Snart'} · AMR Jobs`, body: bodyOf(list.map((e) => lineOf(e, jobs))), tag: `amr-${now.day}-${o}` })) sent++;
    }
    if (s.overdue && s.kinds.includes('husk')) {
      const late = (entries || []).filter((e) => e.kind === 'husk' && !e.done && e.day < now.day).sort((a, b) => a.day.localeCompare(b.day));
      if (late.length && (await claim(s.user_id, [`overdue:${now.day}`])).size) {
        if (await sendTo(subs, { title: `Ikke nået (${late.length}) · AMR Jobs`, body: bodyOf(late.map((e) => lineOf(e, jobs))), tag: `amr-${now.day}-late` })) sent++;
      }
    }
  }
  await sb.from('amr_notify_sent').delete().lt('created_at', new Date(Date.now() - 60 * 864e5).toISOString());
  return { sent };
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ error: 'method' }, 405);
  try {
    const cronHeader = req.headers.get('x-cron-secret');
    if (cronHeader) {
      const { data: ok, error } = await sb.rpc('amr_cron_ok', { s: cronHeader });
      if (error) throw error;
      return ok ? json(await run()) : json({ error: 'cron' }, 403);
    }
    // test from the app: the caller must be a logged-in AMR member
    const token = (req.headers.get('authorization') || '').replace(/^Bearer\s+/i, '');
    const { data: u } = await sb.auth.getUser(token);
    if (!u?.user) return json({ error: 'login' }, 401);
    const { data: m } = await sb.from('amr_members').select('user_id').eq('user_id', u.user.id).maybeSingle();
    if (!m) return json({ error: 'access' }, 403);
    const { data: subs } = await sb.from('amr_push_subs').select('endpoint,user_id,p256dh,auth').eq('user_id', u.user.id);
    if (!subs?.length) return json({ error: 'nosub' }, 400);
    const ok = await sendTo(subs, { title: 'AMR Jobs', body: 'Test: notifikationer virker på denne telefon.', tag: 'amr-test' });
    return json({ sent: ok });
  } catch (err) {
    console.error(err);
    return json({ error: 'server' }, 500);
  }
});
