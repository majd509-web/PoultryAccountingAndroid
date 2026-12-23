const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const zlib = require('zlib');
const { PATCH_FORMAT, PATCH_FORMAT_VERSION, safePatchPath } = require('../desktop/patch-utils.cjs');

const [version, arch, ...relativeFiles] = process.argv.slice(2);
if (!/^\d+\.\d+\.\d+$/.test(version || '') || !['ia32', 'x64'].includes(arch) || !relativeFiles.length) {
  console.error('Usage: node scripts/create-patch.cjs <version> <ia32|x64> <relative-file> [relative-file ...]');
  process.exit(2);
}
const seen = new Set();
const files = relativeFiles.map(relative => {
  const normalized = relative.split(path.sep).join('/');
  if (!safePatchPath(normalized) || seen.has(normalized)) throw new Error('Unsupported or duplicate patch path: ' + normalized);
  seen.add(normalized);
  const bytes = fs.readFileSync(path.resolve(process.cwd(), normalized));
  if (!bytes.length || bytes.length > 5 * 1024 * 1024) throw new Error('File size is outside patch limits: ' + normalized);
  return {
    path: normalized,
    contentBase64: bytes.toString('base64'),
    sha256: crypto.createHash('sha256').update(bytes).digest('hex')
  };
});
const manifest = {
  format: PATCH_FORMAT,
  formatVersion: PATCH_FORMAT_VERSION,
  version,
  arch,
  createdAt: new Date().toISOString(),
  files
};
const output = path.resolve(process.cwd(), 'release', 'PoultryAccounting-Patch-' + version + '-' + arch + '.pupatch');
fs.mkdirSync(path.dirname(output), { recursive: true });
fs.writeFileSync(output, zlib.gzipSync(Buffer.from(JSON.stringify(manifest)), { level: 9 }));
console.log('Created ' + output + ' (' + fs.statSync(output).size + ' bytes). SHA-256 hashes are embedded for file-integrity checking.');
