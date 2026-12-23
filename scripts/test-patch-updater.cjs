const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const {
  PATCH_FORMAT, PATCH_FORMAT_VERSION, validatePatchManifest, safePatchPath,
  buildPatchApplyScript
} = require('../desktop/patch-utils.cjs');

const bytes = Buffer.from('console.log("patch");', 'utf8');
const manifest = {
  format: PATCH_FORMAT,
  formatVersion: PATCH_FORMAT_VERSION,
  version: '1.0.2',
  arch: 'x64',
  files: [{
    path: 'app/src/main/assets/index.html',
    contentBase64: bytes.toString('base64'),
    sha256: crypto.createHash('sha256').update(bytes).digest('hex')
  }]
};
assert.equal(validatePatchManifest(manifest, 'x64', '1.0.1').ok, true);
assert.equal(validatePatchManifest(manifest, 'ia32', '1.0.1').ok, false);
assert.equal(validatePatchManifest(manifest, 'x64', '1.0.2').ok, false);
assert.equal(validatePatchManifest({ ...manifest, files: [{ ...manifest.files[0], sha256: '0'.repeat(64) }] }, 'x64', '1.0.1').ok, false);
assert.equal(validatePatchManifest({ ...manifest, files: [{ ...manifest.files[0], path: '../../evil.exe' }] }, 'x64', '1.0.1').ok, false);
assert.equal(validatePatchManifest({ ...manifest, files: [{ ...manifest.files[0], path: 'package.json' }] }, 'x64', '1.0.1').ok, false);
assert.equal(validatePatchManifest({ ...manifest, files: [] }, 'x64', '1.0.1').ok, false);
assert.equal(safePatchPath('desktop/main.cjs'), true);
assert.equal(safePatchPath('desktop/preload.cjs'), true);
assert.equal(safePatchPath('desktop/patch-utils.cjs'), false);
const script = buildPatchApplyScript();
assert.match(script, /Wait-Process/);
assert.match(script, /BackupRoot/);
assert.match(script, /catch/);
assert.match(script, /Copy-Item/);
console.log('Passed offline patch validation tests (format, version, architecture, safe paths, SHA-256 and rollback script).');
