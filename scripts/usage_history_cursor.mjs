// Run in Ego Lite. Never send the login cookie, email or CSV to stdout.
import fs from 'node:fs/promises';
import crypto from 'node:crypto';
import path from 'node:path';

export async function collect(page, directory, since, now = Date.now()) {
  const account = async () => {

    await page.waitForFunction(() => [...document.querySelectorAll('[role=group]')]
      .some(e => e.innerText.includes('@')), undefined, {timeout: 20000});
    if (new URL(await page.url()).origin !== 'https://cursor.com') throw Error('login');
    const addresses = await page.evaluate(() => [...document.querySelectorAll('[role=group]')]
      .flatMap(e => e.innerText.split('\n')).map(s => s.trim().toLowerCase())
      .filter(s => /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(s)));
    if (new Set(addresses).size !== 1) throw Error('account');
    return crypto.createHash('sha256').update(addresses[0]).digest('hex').slice(0,24);
  };
  await page.goto('https://cursor.com/v2/my-settings');
  const accountHash = await account();
  // A cached profile can change while the settings page hydrates. Check the
  // same historical events on both sides of the export as an independent guard.
  const sample = async () => {
    const start = since || now - 30 * 86400000;
    const end = Math.min(start + 3 * 86400000, now);
    const r = await page.fetch('/api/dashboard/export-usage-events-csv?startDate=' + start +
      '&endDate=' + end + '&strategy=tokens', {timeout:45000, redirect:'error'});
    if (!r.ok || !/^text\/csv\b/i.test(r.headers['content-type'])) throw Error('sample');
    return r.body.split('\n').slice(1).filter(Boolean).sort();
  };
  const before = await sample();
  let size = 0, parts = 0;
  async function download(start, end) {
    const file = path.join(directory, parts + '.csv');
    try {
      const endpoint = '/api/dashboard/export-usage-events-csv?startDate=' + start + '&endDate=' + end + '&strategy=tokens';
      const r = await page.fetch(endpoint, {saveAs:file, timeout:45000, redirect:'error'});
      if (!r.ok || !/^text\/csv\b/i.test(r.headers['content-type'])) throw Error('export');
    } catch (error) {
      if (end - start < 3 * 86400000 || !/timed out/i.test(String(error))) throw error;
      const mid = Math.floor((start + end) / 2);
      await download(start, mid);
      await download(mid, end);
      return;
    }
    size += (await fs.stat(file)).size;
    if (size > 32 * 1024 * 1024) throw Error('large');
    parts++;
  }
  // Overlap boundaries by one instant. The reader keeps only the intersection once.
  const step = 10 * 86400000;
  if (since === 0) await download(1577836800000, now);
  else for (let start = since; start < now; start += step) {
    await download(start, Math.min(start + step, now));
  }
  const after = await sample();
  if (!parts || before.length !== after.length || before.some((v,i) => v !== after[i]) ||
      ((await account()) !== accountHash && (before.length < 20 || !since))) throw Error('account changed');
  await fs.writeFile(path.join(directory, 'meta'), JSON.stringify({accountHash,parts}), {mode:0o600});
}
