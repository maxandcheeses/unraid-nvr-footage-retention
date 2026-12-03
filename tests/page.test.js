// Checks the page's JavaScript parses (the PHP in it is replaced with a placeholder first).
'use strict';
const fs = require('fs');
const path = require('path');
const page = fs.readFileSync(path.join(__dirname, '../source/nvr-footage-retention/usr/local/emhttp/plugins/nvr-footage-retention/NVRFootageRetention.page'), 'utf8');
const m = page.match(/<script>([\s\S]*?)<\/script>/);
if (!m) { console.error('no <script> in the page'); process.exit(1); }
const js = m[1].replace(/<\?=[\s\S]*?\?>/g, '""');
try { new Function(js); } catch (e) { console.error('page JavaScript does not parse: ' + e.message); process.exit(1); }
if (/<\?(?!=)/.test(m[1])) { console.error('PHP block inside the script'); process.exit(1); }
console.log('page JavaScript parses');
