import { createHash, randomBytes, randomUUID, scrypt as derive, timingSafeEqual } from 'node:crypto';
import { promisify } from 'node:util';
import { getStore } from '@netlify/blobs';
import { getDatabase } from '@netlify/database';
import { acceptInvite, getIdentityConfig, recoverPassword } from '@netlify/identity';
import { and, asc, desc, eq, gt, gte, isNotNull, isNull, lt, lte, sql } from 'drizzle-orm';
import { drizzle } from 'drizzle-orm/netlify-db';
import { calls, contacts, loginLimits, sessions, staff } from '../../db/schema.ts';
import { importLimit, phoneKey, readContacts, SheetError } from './contacts.mjs';

export const config = { path: '/api/*' };
const scrypt = promisify(derive);
const hour = 3_600_000;
const recordingLimit = 20 * 1024 * 1024;
const origin = 'https://star-power-salem-app-1e7559.netlify.app';
const identityURL = new URL('/.netlify/identity/', process.env.URL || origin);
identityURL.protocol = 'https:';
const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
let database;
const db = () => (database ??= drizzle({ client: getDatabase() }));
const hash = (value) => createHash('sha256').update(value).digest('hex');
const staffView = { id: staff.id, username: staff.username, name: staff.name, active: staff.active };

class Problem extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

function json(data, status = 200) {
  return Response.json(data, { status, headers: { 'Cache-Control': 'private, no-store' } });
}

function uuid(value) {
  if (typeof value !== 'string' || !uuidPattern.test(value)) throw new Problem(400, 'Invalid identifier.');
  return value.toLowerCase();
}

async function bytes(request, limit) {
  if (Number(request.headers.get('content-length')) > limit) throw new Problem(413, 'The file is too large.');
  if (!request.body) return Buffer.alloc(0);
  const reader = request.body.getReader();
  const chunks = [];
  let size = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) return Buffer.concat(chunks, size);
    size += value.byteLength;
    if (size > limit) {
      await reader.cancel().catch(() => {});
      throw new Problem(413, 'The file is too large.');
    }
    chunks.push(value);
  }
}

async function body(request) {
  const payload = await bytes(request, 16_384);
  try {
    const data = JSON.parse(payload);
    if (data && typeof data === 'object' && !Array.isArray(data)) return data;
  } catch {}
  throw new Problem(400, 'Expected a JSON object.');
}

const userName = (value) => typeof value === 'string' ? value.trim().toLowerCase() : '';
const passwordIsValid = (value) => typeof value === 'string' && value.length >= 12 && value.length <= 128;

async function passwordHash(password, salt = randomBytes(16).toString('hex')) {
  const digest = await scrypt(password, salt, 64, { N: 32768, maxmem: 64 * 1024 * 1024 });
  return `${salt}:${digest.toString('hex')}`;
}

async function checkPassword(user, password) {
  const known = user?.passwordHash ?? `${'0'.repeat(32)}:${'0'.repeat(128)}`;
  const candidate = await passwordHash(password, known.split(':')[0]);
  return timingSafeEqual(Buffer.from(known), Buffer.from(candidate)) && user?.active;
}

async function limitLogin(ip, actor) {
  const now = new Date();
  const expiresAt = new Date(now.getTime() + 15 * 60_000);
  const increment = async (key) => {
    const [row] = await db().insert(loginLimits).values({ key: hash(key), expiresAt })
      .onConflictDoUpdate({ target: loginLimits.key, set: {
        attempts: sql`case when ${loginLimits.expiresAt} <= ${now.toISOString()}::timestamptz then 1 else ${loginLimits.attempts} + 1 end`,
        expiresAt: sql`case when ${loginLimits.expiresAt} <= ${now.toISOString()}::timestamptz then ${expiresAt.toISOString()}::timestamptz else ${loginLimits.expiresAt} end`,
      } }).returning({ attempts: loginLimits.attempts });
    return row.attempts;
  };
  if (await increment(`ip:${ip}`) > 45) throw new Problem(429, 'Too many attempts. Try again in 15 minutes.');
  if (await increment(`identity:${actor}`) > 12) throw new Problem(429, 'Too many attempts. Try again in 15 minutes.');
  await db().delete(loginLimits).where(lt(loginLimits.expiresAt, now));
}

function bearer(request) {
  const value = request.headers.get('authorization')?.match(/^Bearer ([\w.-]{20,4096})$/i)?.[1];
  if (!value) throw new Problem(401, 'Sign in to continue.');
  return value;
}

async function identity(path, options) {
  const response = await fetch(new URL(path, identityURL), {
    ...options, redirect: 'error', signal: AbortSignal.timeout(6500),
  });
  if (response.status >= 500) throw new Problem(503, 'Identity is temporarily unavailable.');
  if (!response.ok) return null;
  const text = await response.text();
  return text ? JSON.parse(text) : {};
}

async function requireAdmin(token) {
  if (token.startsWith('staff_')) throw new Problem(403, 'Administrator access required.');
  const user = await identity('user', { headers: { Authorization: `Bearer ${token}` } });
  if (!user) throw new Problem(401, 'Administrator session expired. Sign in again.');
  if (!Array.isArray(user.app_metadata?.roles) || !user.app_metadata.roles.includes('admin')) {
    throw new Problem(403, 'Administrator access required.');
  }
  return user;
}

async function requireStaff(token) {
  if (!/^staff_[a-f0-9]{64}$/.test(token)) throw new Problem(403, 'Staff access required.');
  const digest = hash(token);
  const [user] = await db().select(staffView).from(sessions).innerJoin(staff, eq(staff.id, sessions.staffId))
    .where(and(eq(sessions.digest, digest), eq(staff.active, true), gt(sessions.expiresAt, new Date())));
  if (!user) throw new Problem(401, 'Staff session expired or was revoked. Sign in again.');
  await db().update(sessions).set({ expiresAt: new Date(Date.now() + 10 * 365 * 24 * hour) }).where(eq(sessions.digest, digest));
  return user;
}

async function signIn(request, context) {
  const { account, password, role } = await body(request);
  const username = userName(account);
  if (!username || username.length > 254 || !['admin', 'staff'].includes(role) ||
      typeof password !== 'string' || !password.length || password.length > 128) {
    throw new Problem(400, 'Enter a valid sign-in and password.');
  }
  await limitLogin(context?.ip || 'unknown', `${role}:${username}`);
  if (role === 'admin') {
    const result = await identity('token', {
      method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({ grant_type: 'password', username, password }),
    });
    if (!result?.access_token) throw new Problem(401, 'Incorrect administrator sign-in or password.');
    const user = await requireAdmin(result.access_token);
    return json({ token: result.access_token, refreshToken: result.refresh_token, expiresIn: result.expires_in || 3600, role, name: user.user_metadata?.full_name || user.email });
  }
  const [user] = await db().select().from(staff).where(eq(staff.username, username));
  if (!await checkPassword(user, password)) throw new Problem(401, 'Incorrect staff sign-in or password.');
  const token = `staff_${randomBytes(32).toString('hex')}`;
  await db().insert(sessions).values({ digest: hash(token), staffId: user.id, expiresAt: new Date(Date.now() + 10 * 365 * 24 * hour) });
  return json({ token, role, name: user.name, userId: user.id, expiresIn: 10 * 365 * 24 * 3600 });
}

async function saveStaff(request, staffId) {
  const data = await body(request);
  const username = userName(data.username);
  const name = typeof data.name === 'string' ? data.name.trim() : '';
  if (!/^[a-z0-9][a-z0-9_.@-]{2,95}$/.test(username) || !name || name.length > 100 || /[\p{Cc}\p{Cf}]/u.test(name)) {
    throw new Problem(400, 'Enter a name and a username of 3–96 characters without spaces.');
  }
  if ((!staffId || data.password) && !passwordIsValid(data.password)) {
    throw new Problem(400, 'Use a password of 12–128 characters.');
  }
  const secrets = data.password ? { passwordHash: await passwordHash(data.password) } : {};
  const active = data.active !== false;
  try {
    if (!staffId) {
      const [created] = await db().insert(staff).values({ username, name, active, ...secrets }).returning(staffView);
      return json(created, 201);
    }
    const [updated] = await db().transaction(async (tx) => {
      const result = await tx.update(staff).set({ username, name, active, ...secrets })
        .where(eq(staff.id, staffId)).returning(staffView);
      if (!active || data.password) await tx.delete(sessions).where(eq(sessions.staffId, staffId));
      return result;
    });
    if (!updated) throw new Problem(404, 'Staff account not found.');
    return json(updated);
  } catch (error) {
    if ((error.cause?.code || error.code) === '23505') throw new Problem(409, 'That username is already in use.');
    throw error;
  }
}

async function importContacts(request, staffId, format) {
  if (!['csv', 'xlsx'].includes(format)) throw new Problem(400, 'Choose a CSV or XLSX file.');
  const buffer = await bytes(request, importLimit);
  let entries;
  try {
    entries = await readContacts(buffer, format);
  } catch (error) {
    throw new Problem(400, error instanceof SheetError ? error.message : 'Could not read the sheet. Check its format and size.');
  }
  await db().transaction(async (tx) => {
    const [owner] = await tx.select({ id: staff.id }).from(staff).where(eq(staff.id, staffId)).for('update');
    if (!owner) throw new Problem(404, 'Staff account not found.');
    await tx.delete(contacts).where(eq(contacts.staffId, staffId));
    const batch = randomUUID();
    for (let offset = 0; offset < entries.length; offset += 500) {
      await tx.insert(contacts).values(entries.slice(offset, offset + 500).map((entry) => ({ ...entry, staffId, batch })));
    }
  });
  return json({ count: entries.length });
}

async function startCall(request, staffId, contactId) {
  const deviceId = uuid((await body(request)).deviceId);
  const [contact] = await db().select().from(contacts).where(and(eq(contacts.staffId, staffId), eq(contacts.id, contactId)));
  if (!contact) throw new Problem(404, 'Contact is no longer assigned. Refresh your list.');
  const [call] = await db().insert(calls).values({ staffId, deviceId, contactName: contact.name,
    phoneKey: contact.phoneKey, direction: 'outgoing', status: 'pending', startedAt: new Date(),
  }).returning({ id: calls.id });
  return json({ id: call.id, phone: contact.phone }, 201);
}

async function trackCall(request, staffId) {
  const data = await body(request);
  const deviceId = uuid(data.deviceId);
  const key = phoneKey(data.number);
  const duration = data.duration;
  const startedAt = new Date(data.startedAt);
  const types = ['incoming', 'outgoing', 'missed', 'declined'];
  if (typeof data.eventId !== 'string' || !/^\d{1,20}-\d{13}$/.test(data.eventId) ||
      !types.includes(data.type) || !Number.isInteger(duration) || duration < 0 || duration > 86400 ||
      !Number.isFinite(startedAt.getTime()) || startedAt.getTime() < Date.now() - 24 * hour ||
      startedAt.getTime() > Date.now() + 120_000) throw new Problem(400, 'Invalid device call event.');
  if (!key) return json({ id: null });
  const scope = and(eq(calls.staffId, staffId), eq(calls.deviceId, deviceId));
  const eventScope = and(scope, eq(calls.deviceEvent, data.eventId));
  const [existing] = await db().select({ id: calls.id }).from(calls).where(eventScope);
  if (existing) return json(existing);
  const direction = data.type === 'outgoing' ? 'outgoing' : 'incoming';
  const status = data.type === 'missed' ? 'missed' : duration > 0 ? 'connected' : 'not_answered';
  const entry = { deviceEvent: data.eventId, direction, status, duration, startedAt };
  if (direction === 'outgoing') {
    const [attempt] = await db().select({ id: calls.id }).from(calls).where(and(scope,
      eq(calls.phoneKey, key), eq(calls.status, 'pending'),
      gte(calls.startedAt, new Date(startedAt.getTime() - 120_000)),
      lte(calls.startedAt, new Date(startedAt.getTime() + 15_000)),
    )).orderBy(sql`abs(extract(epoch from ${calls.startedAt}) - ${startedAt.getTime() / 1000})`).limit(1);
    if (attempt) {
      const [merged] = await db().update(calls).set(entry).where(and(eq(calls.id, attempt.id), isNull(calls.deviceEvent)))
        .returning({ id: calls.id });
      if (merged) return json(merged);
    }
  }
  const [contact] = await db().select({ name: contacts.name }).from(contacts)
    .where(and(eq(contacts.staffId, staffId), eq(contacts.phoneKey, key)));
  if (!contact) return json({ id: null });
  const [inserted] = await db().insert(calls).values({ ...entry, staffId, deviceId, phoneKey: key, contactName: contact.name })
    .onConflictDoNothing({ target: [calls.staffId, calls.deviceId, calls.deviceEvent] }).returning({ id: calls.id });
  if (inserted) return json(inserted);
  const [duplicate] = await db().select({ id: calls.id }).from(calls).where(eventScope);
  return json(duplicate ?? { id: null });
}

function audioType(buffer) {
  if (buffer.length < 16) return null;
  if (buffer.subarray(4, 8).toString() === 'ftyp') {
    return buffer.subarray(8, 12).toString().startsWith('3g') ? 'audio/3gpp' : 'audio/mp4';
  }
  if (buffer.subarray(0, 6).toString() === '#!AMR\n' || buffer.subarray(0, 9).toString() === '#!AMR-WB\n') return 'audio/amr';
  if (buffer.subarray(0, 4).toString() === 'RIFF' && buffer.subarray(8, 12).toString() === 'WAVE') return 'audio/wav';
  if (buffer.subarray(0, 4).toString() === 'OggS') return 'audio/ogg';
  if (buffer.subarray(0, 3).toString() === 'ID3' || (buffer[0] === 255 && (buffer[1] & 230) === 226)) return 'audio/mpeg';
  if (buffer[0] === 255 && (buffer[1] & 246) === 240) return 'audio/aac';
  return null;
}

const extensions = { 'audio/mp4': 'm4a', 'audio/3gpp': '3gp', 'audio/amr': 'amr', 'audio/wav': 'wav',
  'audio/ogg': 'ogg', 'audio/mpeg': 'mp3', 'audio/aac': 'aac' };

function recordings(context) {
  const deploy = context?.deploy;
  const suffix = !deploy?.context || deploy.context === 'production' ? '' : `-${hash(`${deploy.context}:${deploy.branch}`).slice(0, 12)}`;
  return getStore({ name: `star-power-recordings${suffix}`, consistency: 'strong' });
}

async function saveRecording(request, context, staffId, id) {
  const deviceId = uuid(request.headers.get('x-device-id'));
  const [call] = await db().select({ recordingType: calls.recordingType }).from(calls).where(and(
    eq(calls.id, id), eq(calls.staffId, staffId), eq(calls.deviceId, deviceId), eq(calls.status, 'connected'), isNotNull(calls.deviceEvent)));
  if (!call) throw new Problem(404, 'No eligible call matches this recording.');
  if (call.recordingType) return json({ saved: true });
  const audio = await bytes(request, recordingLimit);
  const type = audioType(audio);
  if (!type) throw new Problem(415, 'Unsupported recording format.');
  const store = recordings(context);
  const result = await store.set(id, new Blob([audio], { type }), { onlyIfNew: true, metadata: { type } });
  const storedType = result.modified ? type : (await store.getMetadata(id))?.metadata?.type;
  if (!extensions[storedType]) throw new Problem(503, 'Recording storage is temporarily unavailable.');
  await db().update(calls).set({ recordingType: storedType }).where(eq(calls.id, id));
  return json({ saved: true }, 201);
}

async function getRecording(request, context, id, download) {
  const [call] = await db().select({ type: calls.recordingType }).from(calls).where(eq(calls.id, id));
  if (!call?.type) throw new Problem(404, 'Recording not found.');
  const store = recordings(context);
  const headers = new Headers({ 'Content-Type': call.type, 'Cache-Control': 'private, no-store',
    'X-Content-Type-Options': 'nosniff', 'Accept-Ranges': 'bytes' });
  if (download) headers.set('Content-Disposition', `attachment; filename="star-power-${id}.${extensions[call.type]}"`);
  const blob = await store.get(id, { type: 'blob' });
  if (!blob) throw new Problem(404, 'Recording is unavailable.');
  const range = request.headers.get('range');
  if (!range) {
    headers.set('Content-Length', String(blob.size));
    return new Response(request.method === 'HEAD' ? null : blob, { headers });
  }
  const parts = range.match(/^bytes=(\d*)-(\d*)$/);
  const start = parts?.[1] ? Number(parts[1]) : Math.max(0, blob.size - Number(parts?.[2]));
  const end = parts?.[1] && parts[2] ? Math.min(blob.size - 1, Number(parts[2])) : blob.size - 1;
  if (!parts || (!parts[1] && !parts[2]) || start >= blob.size || end < start) {
    headers.set('Content-Range', `bytes */${blob.size}`);
    return new Response(null, { status: 416, headers });
  }
  headers.set('Content-Range', `bytes ${start}-${end}/${blob.size}`);
  headers.set('Content-Length', String(end - start + 1));
  return new Response(request.method === 'HEAD' ? null : blob.slice(start, end + 1), { status: 206, headers });
}

function dateParam(value, end = false, offset = 0) {
  if (!value) return undefined;
  const date = new Date(`${value}T00:00:00Z`);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value) || !Number.isFinite(date.getTime()) || date.toISOString().slice(0, 10) !== value) {
    throw new Problem(400, 'Use a valid date.');
  }
  if (end) date.setUTCDate(date.getUTCDate() + 1);
  date.setUTCMinutes(date.getUTCMinutes() - offset);
  return date;
}

async function overview(query) {
  const selected = query.get('user');
  const offset = Number(query.get('tz') ?? '0');
  if (!Number.isInteger(offset) || Math.abs(offset) > 840) throw new Problem(400, 'Invalid local timezone offset.');
  const start = dateParam(query.get('from'), false, offset);
  const end = dateParam(query.get('to'), true, offset);
  const audioOnly = query.get('recordings') === '1';
  const page = Number(query.get('page') ?? '0');
  if (!Number.isSafeInteger(page) || page < 0 || page > 10000) throw new Problem(400, 'Invalid page.');
  if (start && end && start >= end) throw new Problem(400, 'Start date must not follow end date.');
  const base = and(selected ? eq(calls.staffId, uuid(selected)) : undefined,
    start ? gte(calls.startedAt, start) : undefined, end ? lt(calls.startedAt, end) : undefined);
  const criteria = and(base, audioOnly ? isNotNull(calls.recordingType) : undefined);
  const [rows, summary] = await Promise.all([
    db().select({ id: calls.id, userName: staff.name, contactName: calls.contactName, direction: calls.direction,
      status: calls.status, duration: calls.duration, startedAt: calls.startedAt, recordingType: calls.recordingType })
      .from(calls).innerJoin(staff, eq(staff.id, calls.staffId)).where(criteria)
      .orderBy(desc(calls.startedAt), desc(calls.id)).limit(101).offset(page * 100),
    db().select({ userId: staff.id, userName: staff.name, total: sql`count(*)`.mapWith(Number),
      connected: sql`count(*) filter (where ${calls.status} = 'connected')`.mapWith(Number),
      missed: sql`count(*) filter (where ${calls.status} = 'missed')`.mapWith(Number),
      notAnswered: sql`count(*) filter (where ${calls.status} = 'not_answered')`.mapWith(Number),
      seconds: sql`coalesce(sum(${calls.duration}), 0)`.mapWith(Number),
    }).from(calls).innerJoin(staff, eq(staff.id, calls.staffId)).where(base).groupBy(staff.id, staff.name).orderBy(asc(staff.name)),
  ]);
  return json({ calls: rows.slice(0, 100), summary, hasMore: rows.length > 100 });
}

export default async function handler(request, context) {
  try {
    const url = new URL(request.url);
    const [, , route, part, item, action] = url.pathname.split('/');
    const method = request.method;
    if (route === 'health' && method === 'GET') return json({ ok: true });
    if (route === 'session' && method === 'POST') return await signIn(request, context);
    if (route === 'identity' && part === 'setup' && method === 'POST') {
      const { type, token, password } = await body(request);
      if (!['invite', 'recovery'].includes(type) || typeof token !== 'string' || !/^[\w.-]{12,512}$/.test(token) ||
          !passwordIsValid(password)) throw new Problem(400, 'Open a valid invitation and use a password of at least 12 characters.');
      if (!getIdentityConfig()?.url.startsWith('https://')) throw new Problem(503, 'Identity requires a deployed HTTPS project.');
      await limitLogin(context?.ip || 'unknown', `setup:${hash(token)}`);
      try {
        if (type === 'invite') await acceptInvite(token, password);
        else await recoverPassword(token, password);
      } catch { throw new Problem(400, 'This link could not be used. Request a new invitation or recovery link.'); }
      return json({ saved: true });
    }
    if (route === 'session' && part === 'refresh' && method === 'POST') {
      const currentToken = request.headers.get('authorization')?.match(/^Bearer (staff_[a-f0-9]{64})$/i)?.[1];
      if (currentToken) {
        const digest = hash(currentToken);
        const [user] = await db().select({ id: staff.id, name: staff.name }).from(sessions)
          .innerJoin(staff, eq(staff.id, sessions.staffId))
          .where(and(eq(sessions.digest, digest), eq(staff.active, true)));
        if (!user) throw new Problem(401, 'Staff session expired or was revoked. Sign in again.');
        await db().update(sessions).set({ expiresAt: new Date(Date.now() + 10 * 365 * 24 * hour) })
          .where(eq(sessions.digest, digest));
        return json({ token: currentToken, role: 'staff', name: user.name,
          expiresIn: 10 * 365 * 24 * 3600 });
      }
      const { refreshToken } = await body(request);
      if (typeof refreshToken !== 'string' || refreshToken.length < 20 || refreshToken.length > 4096) throw new Problem(400, 'Invalid refresh token.');
      const refreshed = await identity('token', { method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
        body: new URLSearchParams({ grant_type: 'refresh_token', refresh_token: refreshToken }) });
      if (!refreshed?.access_token) throw new Problem(401, 'Administrator session expired. Sign in again.');
      const user = await requireAdmin(refreshed.access_token);
      return json({ token: refreshed.access_token, refreshToken: refreshed.refresh_token || refreshToken,
        expiresIn: refreshed.expires_in || 3600, role: 'admin', name: user.user_metadata?.full_name || user.email });
    }
    if (route === 'session' && method === 'DELETE') {
      const token = bearer(request);
      if (/^staff_[a-f0-9]{64}$/.test(token)) {
        await db().delete(sessions).where(eq(sessions.digest, hash(token)));
      } else {
        await identity('logout', { method: 'POST', headers: { Authorization: `Bearer ${token}` } });
      }
      return json({ signedOut: true });
    }
    if (route === 'admin') {
      await requireAdmin(bearer(request));
      if (part === 'staff' && !item && method === 'GET') return json(await db().select(staffView).from(staff).orderBy(asc(staff.name)));
      if (part === 'staff' && !item && method === 'POST') return await saveStaff(request);
      if (part === 'staff' && item && !action && method === 'PATCH') return await saveStaff(request, uuid(item));
      if (part === 'staff' && item && action === 'contacts' && method === 'PUT') {
        return await importContacts(request, uuid(item), url.searchParams.get('format'));
      }
      if (part === 'calls' && !item && method === 'GET') return await overview(url.searchParams);
      if (part === 'recordings' && item && !action && ['GET', 'HEAD'].includes(method)) {
        return await getRecording(request, context, uuid(item), url.searchParams.get('download') === '1');
      }
    }
    if (route === 'staff') {
      const user = await requireStaff(bearer(request));
      const staffId = user.id;
      if (part === 'contacts' && !item && method === 'GET') return json(await db().select({ id: contacts.id, name: contacts.name })
        .from(contacts).where(eq(contacts.staffId, staffId)).orderBy(asc(contacts.name)));
      if (part === 'device-scope' && !item && method === 'GET') {
        const assigned = await db().select({ key: contacts.phoneKey }).from(contacts).where(eq(contacts.staffId, staffId));
        return json({ hashes: assigned.map(({ key }) => hash(key)) });
      }
      if (part === 'contacts' && item && action === 'attempts' && method === 'POST') return await startCall(request, staffId, uuid(item));
      if (part === 'attempts' && item && method === 'DELETE') {
        await db().delete(calls).where(and(eq(calls.id, uuid(item)), eq(calls.staffId, staffId), isNull(calls.deviceEvent)));
        return json({ cancelled: true });
      }
      if (part === 'events' && !item && method === 'POST') return await trackCall(request, staffId);
      if (part === 'recordings' && item && method === 'PUT') return await saveRecording(request, context, staffId, uuid(item));
    }
    return json({ error: 'Not found.' }, 404);
  } catch (error) {
    if (error instanceof Problem) return json({ error: error.message }, error.status);
    console.error('A Star Power API request failed.');
    return json({ error: 'Service unavailable. Try again shortly.' }, 503);
  }
}
