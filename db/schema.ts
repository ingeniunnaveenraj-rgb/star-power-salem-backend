import { boolean, index, integer, pgTable, text, timestamp, uniqueIndex, uuid } from 'drizzle-orm/pg-core';

const instant = (name: string) => timestamp(name, { withTimezone: true });

export const staff = pgTable('staff', {
  id: uuid().defaultRandom().primaryKey(),
  username: text().notNull().unique(),
  name: text().notNull(),
  passwordHash: text('password_hash').notNull(),
  active: boolean().default(true).notNull(),
});

export const sessions = pgTable('staff_sessions', {
  digest: text().primaryKey(),
  staffId: uuid('staff_id').notNull().references(() => staff.id, { onDelete: 'cascade' }),
  expiresAt: instant('expires_at').notNull(),
}, (table) => [index('staff_sessions_staff_idx').on(table.staffId)]);

export const loginLimits = pgTable('login_limits', {
  key: text().primaryKey(),
  attempts: integer().default(1).notNull(),
  expiresAt: instant('expires_at').notNull(),
}, (table) => [index('login_limits_expiry_idx').on(table.expiresAt)]);

export const contacts = pgTable('contacts', {
  id: uuid().defaultRandom().primaryKey(),
  staffId: uuid('staff_id').notNull().references(() => staff.id),
  name: text().notNull(),
  phone: text().notNull(),
  phoneKey: text('phone_key').notNull(),
  batch: uuid().notNull(),
}, (table) => [uniqueIndex('contacts_staff_phone_idx').on(table.staffId, table.phoneKey)]);

export const calls = pgTable('calls', {
  id: uuid().defaultRandom().primaryKey(),
  staffId: uuid('staff_id').notNull().references(() => staff.id),
  deviceId: uuid('device_id').notNull(),
  deviceEvent: text('device_event'),
  contactName: text('contact_name').notNull(),
  phoneKey: text('phone_key').notNull(),
  direction: text().notNull(),
  status: text().notNull(),
  duration: integer(),
  startedAt: instant('started_at').notNull(),
  recordingType: text('recording_type'),
}, (table) => [
  uniqueIndex('calls_device_event_idx').on(table.staffId, table.deviceId, table.deviceEvent),
  index('calls_staff_started_idx').on(table.staffId, table.startedAt),
  index('calls_started_idx').on(table.startedAt),
]);
