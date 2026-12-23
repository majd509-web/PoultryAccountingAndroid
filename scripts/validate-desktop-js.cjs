const fs = require('fs');
const vm = require('vm');
const files = [
  'desktop/main.cjs',
  'desktop/preload.cjs',
  'desktop/update-utils.cjs',
  'desktop/patch-utils.cjs',
  'scripts/create-patch.cjs',
  'scripts/test-patch-updater.cjs'
];
for (const file of files) {
  new vm.Script(fs.readFileSync(file, 'utf8'), { filename: file });
  console.log('Syntax OK: ' + file);
}
