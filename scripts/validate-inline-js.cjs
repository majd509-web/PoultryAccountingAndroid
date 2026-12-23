const fs = require('fs');
const vm = require('vm');

const htmlPath = 'app/src/main/assets/index.html';
const html = fs.readFileSync(htmlPath, 'utf8');
const scripts = [...html.matchAll(/<script\\b[^>]*>([\\s\\S]*?)<\\/script>/gi)]
  .map(match => match[1])
  .filter(source => source.trim());

if (!scripts.length) throw new Error('No inline JavaScript blocks were found.');
scripts.forEach((source, index) => {
  new vm.Script(source, { filename: htmlPath + '#script-' + (index + 1) });
});
console.log('Validated ' + scripts.length + ' inline JavaScript block(s).');
