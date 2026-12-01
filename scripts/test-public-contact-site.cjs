'use strict';

const assert = require('node:assert/strict');
const {execFileSync} = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');

test('every legal site route publishes only the approved support mailbox', t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'legal-contact-test-'));
  t.after(() => fs.rmSync(root, {recursive: true, force: true}));
  for (const file of ['scripts/prepare-store-site.cjs', 'lib/privacy_notice_ar.dart']) {
    const copy = path.join(root, file);
    fs.mkdirSync(path.dirname(copy), {recursive: true});
    fs.copyFileSync(path.resolve(__dirname, '..', file), copy);
  }
  const old = {
    SUPPORT_MANAGER_NAME: 'Former operator',
    SUPPORT_MANAGER_PHONE: '+15550100001',
    SUPPORT_EMAIL: 'former@example.invalid',
  };
  fs.writeFileSync(path.join(root, 'store-config.json'), JSON.stringify({
    ...old, PRIVACY_POLICY_URL: 'https://masjid-khalid-legal.web.app/privacy',
  }));
  execFileSync(process.execPath, [path.join(root, 'scripts/prepare-store-site.cjs')]);
  const output = path.join(root, 'build/store-site');
  const pages = ['delete', 'index', 'privacy', 'support', 'terms'];
  assert.deepEqual(fs.readdirSync(output).sort(), pages.map(page => page + '.html'));
  const mailbox = 'exam_monitoirng_app@yahoo.com';
  for (const page of pages) {
    const html = fs.readFileSync(path.join(output, page + '.html'), 'utf8');
    const links = Array.from(html.matchAll(/href="([^"]+)"/g), match => match[1]).sort();
    assert.deepEqual(links, ['/delete', '/privacy', '/support', '/terms', 'mailto:' + mailbox], page);
    assert.ok(html.includes('>' + mailbox + '</a>'), page);
    for (const value of Object.values(old)) assert.ok(!html.includes(value), page);
  }
});
