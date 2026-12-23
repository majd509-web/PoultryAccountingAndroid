const path = require('path');
const crypto = require('crypto');

const BACKUP_SYSTEM = 'نظام محاسبة مدبح فروج وتقطيع شامل';
const PATCH_FORMAT = 'POULTRY-PATCH';
const PATCH_FORMAT_VERSION = 1;
const MAX_PATCH_BYTES = 20 * 1024 * 1024;
const MAX_PATCH_FILE_BYTES = 5 * 1024 * 1024;
const ALLOWED_PATCH_PATHS = [
  /^app\/src\/main\/assets\/index\.html$/,
  /^desktop\/(?:main|preload|update-utils)\.cjs$/
];

function isVersionNewer(candidate, current) {
  const next = String(candidate || '').split('.').map(Number);
  const installed = String(current || '').split('.').map(Number);
  if (next.length !== 3 || installed.length !== 3 || next.some(n => !Number.isInteger(n) || n < 0) || installed.some(n => !Number.isInteger(n) || n < 0)) return false;
  for (let i = 0; i < 3; i++) {
    if (next[i] > installed[i]) return true;
    if (next[i] < installed[i]) return false;
  }
  return false;
}

function safePatchPath(value) {
  if (typeof value !== 'string' || !value || value.includes('\\') || value.startsWith('/') || value.includes(':')) return false;
  const normalized = path.posix.normalize(value);
  return normalized === value && normalized !== '.' && !normalized.startsWith('../') &&
    ALLOWED_PATCH_PATHS.some(pattern => pattern.test(normalized));
}

function validatePatchManifest(manifest, currentArch, currentVersion) {
  if (!manifest || manifest.format !== PATCH_FORMAT || manifest.formatVersion !== PATCH_FORMAT_VERSION) {
    return { ok: false, error: 'صيغة ملف التحديث غير مدعومة.' };
  }
  if (manifest.arch !== currentArch) return { ok: false, error: 'ملف التحديث مخصص لمعمارية مختلفة.' };
  if (!isVersionNewer(manifest.version, currentVersion)) return { ok: false, error: 'إصدار التحديث ليس أحدث من الإصدار المثبت.' };
  if (!Array.isArray(manifest.files) || manifest.files.length < 1 || manifest.files.length > 30) {
    return { ok: false, error: 'قائمة ملفات التحديث غير صالحة.' };
  }
  const seen = new Set();
  for (const file of manifest.files) {
    if (!file || !safePatchPath(file.path) || seen.has(file.path)) return { ok: false, error: 'مسار ملف غير مسموح أو مكرر في التحديث.' };
    seen.add(file.path);
    if (typeof file.contentBase64 !== 'string' || file.contentBase64.length > Math.ceil(MAX_PATCH_FILE_BYTES * 4 / 3)) {
      return { ok: false, error: 'حجم أحد ملفات التحديث غير مسموح.' };
    }
    const bytes = Buffer.from(file.contentBase64, 'base64');
    if (!bytes.length || bytes.length > MAX_PATCH_FILE_BYTES) return { ok: false, error: 'حجم أحد ملفات التحديث غير صالح.' };
    const digest = crypto.createHash('sha256').update(bytes).digest('hex');
    if (digest !== String(file.sha256 || '').toLowerCase()) return { ok: false, error: 'فشل فحص سلامة الملف: ' + file.path };
  }
  return { ok: true, version: manifest.version, arch: manifest.arch, fileCount: manifest.files.length };
}

function isValidBackupPayload(text) {
  try {
    if (typeof text !== 'string' || Buffer.byteLength(text, 'utf8') > 100 * 1024 * 1024) return false;
    const backup = JSON.parse(text);
    return !!backup && backup.system === BACKUP_SYSTEM && !!backup.state && typeof backup.state === 'object' && !Array.isArray(backup.state);
  } catch (_) {
    return false;
  }
}

function buildPatchApplyScript() {
  return [
    'param([int]$ParentPid, [string]$TargetRoot, [string]$PayloadRoot, [string]$BackupRoot)',
    '$ErrorActionPreference = "Stop"',
    'try { Wait-Process -Id $ParentPid -ErrorAction SilentlyContinue } catch {}',
    '$TargetRoot = [IO.Path]::GetFullPath($TargetRoot)',
    '$PayloadRoot = [IO.Path]::GetFullPath($PayloadRoot)',
    '$BackupRoot = [IO.Path]::GetFullPath($BackupRoot)',
    '$changed = New-Object System.Collections.Generic.List[string]',
    'try {',
    '  Get-ChildItem -LiteralPath $PayloadRoot -File -Recurse | ForEach-Object {',
    '    $relative = $_.FullName.Substring($PayloadRoot.Length).TrimStart([IO.Path]::DirectorySeparatorChar)',
    '    $target = [IO.Path]::GetFullPath((Join-Path $TargetRoot $relative))',
    '    if (!$target.StartsWith($TargetRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { throw "Unsafe patch path" }',
    '    $backup = Join-Path $BackupRoot $relative',
    '    $parent = Split-Path -Parent $target',
    '    New-Item -ItemType Directory -Force -Path $parent | Out-Null',
    '    if (Test-Path -LiteralPath $target -PathType Leaf) {',
    '      New-Item -ItemType Directory -Force -Path (Split-Path -Parent $backup) | Out-Null',
    '      Copy-Item -LiteralPath $target -Destination $backup -Force',
    '    }',
    '    $changed.Add($relative)',
    '    Copy-Item -LiteralPath $_.FullName -Destination $target -Force',
    '  }',
    '} catch {',
    '  for ($i = $changed.Count - 1; $i -ge 0; $i--) {',
    '    $relative = $changed[$i]',
    '    $target = Join-Path $TargetRoot $relative',
    '    $backup = Join-Path $BackupRoot $relative',
    '    if (Test-Path -LiteralPath $backup -PathType Leaf) { Copy-Item -LiteralPath $backup -Destination $target -Force } else { Remove-Item -LiteralPath $target -Force -ErrorAction SilentlyContinue }',
    '  }',
    '  throw',
    '}'
  ].join(String.fromCharCode(10));
}

module.exports = {
  BACKUP_SYSTEM, PATCH_FORMAT, PATCH_FORMAT_VERSION, MAX_PATCH_BYTES,
  isVersionNewer, validatePatchManifest, safePatchPath, isValidBackupPayload,
  buildPatchApplyScript
};
