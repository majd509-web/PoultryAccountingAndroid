const assert = require('node:assert/strict');
const { isVersionNewer, parseLocalInstaller, buildDeferredInstallerScript, isValidBackupPayload, BACKUP_SYSTEM } = require('../desktop/update-utils.cjs');

assert.equal(isVersionNewer('1.0.1', '1.0.0'), true);
assert.equal(isVersionNewer('1.1.0', '1.0.9'), true);
assert.equal(isVersionNewer('1.0.0', '1.0.0'), false);
assert.equal(isVersionNewer('1.0.0', '1.0.1'), false);
assert.equal(isVersionNewer('1.0', '1.0.0'), false);

assert.deepEqual(parseLocalInstaller('PoultryAccounting-Setup-1.0.1-ia32.exe', 'ia32', '1.0.0'), {
  ok: true, version: '1.0.1', arch: 'ia32'
});
assert.deepEqual(parseLocalInstaller('PoultryAccounting-Setup-1.0.1-x64.exe', 'x64', '1.0.0'), {
  ok: true, version: '1.0.1', arch: 'x64'
});
assert.equal(parseLocalInstaller('PoultryAccounting-Setup-1.0.1-x64.exe', 'ia32', '1.0.0').ok, false);
assert.equal(parseLocalInstaller('PoultryAccounting-Setup-1.0.0-ia32.exe', 'ia32', '1.0.0').ok, false);
assert.equal(parseLocalInstaller('random-installer.exe', 'ia32', '1.0.0').ok, false);

const deferredScript = buildDeferredInstallerScript();
assert.match(deferredScript, /Wait-Process/);
assert.ok(deferredScript.includes('Start-Process -FilePath $InstallerPath'));
assert.ok(deferredScript.indexOf('Wait-Process') < deferredScript.indexOf('Start-Process'));

const goodBackup = JSON.stringify({ system: BACKUP_SYSTEM, version: 10, state: { accounts: [], items: [] } });
assert.equal(isValidBackupPayload(goodBackup), true);
assert.equal(isValidBackupPayload('{bad json'), false);
assert.equal(isValidBackupPayload(JSON.stringify({ system: 'other', state: {} })), false);
assert.equal(isValidBackupPayload(JSON.stringify({ system: BACKUP_SYSTEM, state: [] })), false);
assert.equal(isValidBackupPayload(''), false);

console.log('Passed offline updater validation tests (version, architecture, filename and backup payload).');
