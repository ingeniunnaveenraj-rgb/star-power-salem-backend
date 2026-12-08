import { parse } from 'csv-parse/sync';
import { readSheet } from 'read-excel-file/node';
import yauzl from 'yauzl';

export const importLimit = 2 * 1024 * 1024;
export class SheetError extends Error {}

export function phoneKey(value) {
  if (typeof value !== 'string' || !/^\+?[0-9() .-]{7,29}$/.test(value.trim())) return null;
  const digits = value.replace(/\D/g, '');
  return /^[0-9]{7,15}$/.test(digits) ? digits : null;
}

function inspectWorkbook(buffer) {
  return new Promise((resolve, reject) => {
    yauzl.fromBuffer(buffer, { lazyEntries: true, validateEntrySizes: true }, (error, zip) => {
      if (error) return reject(error);
      let count = 0;
      let expanded = 0;
      zip.on('error', reject);
      zip.on('end', resolve);
      zip.on('entry', (entry) => {
        count += 1;
        expanded += entry.uncompressedSize;
        if (count > 200 || expanded > 8 * 1024 * 1024 || entry.isEncrypted()) {
          zip.close();
          reject(new Error('Workbook exceeds import limits.'));
          return;
        }
        zip.openReadStream(entry, (streamError, stream) => {
          if (streamError) {
            zip.close();
            reject(streamError);
            return;
          }
          stream.once('error', (readError) => { zip.close(); reject(readError); });
          stream.once('end', () => zip.readEntry());
          stream.resume();
        });
      });
      zip.readEntry();
    });
  });
}

export async function readContacts(buffer, format) {
  let rows;
  if (format === 'xlsx') {
    await inspectWorkbook(buffer);
    rows = await readSheet(buffer, 1);
  } else {
    rows = parse(new TextDecoder('utf-8', { fatal: true }).decode(buffer), {
      bom: true, skip_empty_lines: true, trim: true, max_record_size: 16_384, to: 10002,
    });
  }
  if (rows.length < 2 || rows.length > 10001) throw new SheetError('Include 1–10,000 contacts.');
  const normalize = (cell) => String(cell ?? '').trim().toLowerCase().replace(/[\s_-]+/g, '').replace(/[^a-z]/g, '');
  const headers = rows[0].map(normalize);
  const nameIndex = headers.findIndex((header) => ['name', 'contactname', 'fullname'].includes(header));
  const phoneIndex = headers.findIndex((header) => ['phonenumber', 'phone', 'mobile', 'mobilenumber', 'contactnumber'].includes(header));
  if (nameIndex < 0 || phoneIndex < 0) throw new SheetError('Required columns not found. Use Name and Phone Number (or Phone / Mobile).');
  const seen = new Set();
  const contacts = [];
  for (let index = 1; index < rows.length; index += 1) {
    const row = rows[index];
    if (row.every((cell) => cell == null || String(cell).trim() === '')) continue;
    const name = row[nameIndex] == null ? '' : String(row[nameIndex]).trim();
    const rawPhone = row[phoneIndex];
    const phone = typeof rawPhone === 'string' || (typeof rawPhone === 'number' && Number.isSafeInteger(rawPhone)) ? String(rawPhone).trim() : '';
    const key = phoneKey(phone);
    const nameDigits = name.replace(/\D/g, '');
    if (!name || name.length > 120 || /[\p{Cc}\p{Cf}]/u.test(name) || nameDigits.length >= 7 || !key) {
      throw new SheetError(`Check the name and phone number on row ${index + 1}.`);
    }
    if (seen.has(key)) throw new SheetError(`Duplicate phone number on row ${index + 1}.`);
    seen.add(key);
    contacts.push({ name, phone, phoneKey: key });
  }
  if (!contacts.length) throw new SheetError('The sheet does not contain any contacts.');
  return contacts;
}
