// Run through ego-browser nodejs. The browser owns credentials; only CSV and a hashed account ID leave it.
const fs = await import('node:fs/promises');
const crypto = await import('node:crypto');
const os = await import('node:os');
const path = await import('node:path');
const folder = path.join(os.homedir(), 'Library/Application Support/TTS/UsageSync');
const task = await taskSpace('tts-usage-history-sync');
const page = task.page('p1');
await page.goto('https://cursor.com/dashboard/usage');
await page.waitForSelector('loc=role:button[name="User menu"]', {state:'visible', timeout:20000});
await page.click('loc=role:button[name="User menu"]', {label:'读取用量账号标识'});
await page.waitForSelector('[role="menu"]', {state:'visible', timeout:5000});
const email = await page.evaluate(() => {
  const menu = document.querySelector('[role="menu"]');
  return (menu?.textContent?.match(/[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}/ig)||[])[0] || null;
});
await page.keyboard.press('Escape');
if (!email) throw new Error('Cursor account identity unavailable; previous usage kept');
const accountHash = crypto.createHash('sha256').update(email.trim().toLowerCase()).digest('hex').slice(0,24);
const csvPath = path.join(folder, 'cursor-latest.csv');
const result = await page.fetch('/api/dashboard/export-usage-events-csv?startDate=1577836800000&endDate='+Date.now()+'&strategy=tokens',
  {saveAs:csvPath,timeout:45000});
if (!result.ok || !String(result.headers['content-type']).includes('csv')) throw new Error('Cursor usage export unavailable; previous usage kept');
await fs.writeFile(path.join(folder,'cursor-meta.state'),JSON.stringify({accountHash}),{mode:0o600});
console.log(JSON.stringify({status:'exported',accountHash}));
await task.finish({keep:[]});
