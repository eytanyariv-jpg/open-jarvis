// Screenshots a deliverable at desktop and phone width for the big-task review gate.
// Usage: node shoot.cjs <file.html or URL> [out-dir]   (needs Playwright; once: npm i -g playwright && npx playwright install chromium)
const { chromium } = require('playwright');
const { pathToFileURL } = require('node:url');
const { resolve } = require('node:path');
const [src, out = '.'] = process.argv.slice(2);
if (!src) { console.error('usage: node shoot.cjs <file.html|url> [out-dir]'); process.exit(1); }
const url = /^https?:/.test(src) ? src : pathToFileURL(resolve(src)).href;
(async () => {
  const browser = await chromium.launch();
  for (const [width, name] of [[1440, 'desktop'], [390, 'phone']]) {
    const page = await browser.newPage({ viewport: { width, height: 900 } });
    await page.goto(url, { waitUntil: 'networkidle' });
    const overflow = await page.evaluate(() => document.documentElement.scrollWidth > innerWidth);
    await page.screenshot({ path: `${out}/${name}.png`, fullPage: true });
    console.log(`${out}/${name}.png${overflow ? '  WARNING: page scrolls sideways' : ''}`);
  }
  await browser.close();
})();
