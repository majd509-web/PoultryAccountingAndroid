const path = require('path');

const BACKUP_SYSTEM = 'نظام محاسبة مدبح فروج وتقطيع شامل';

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

function parseLocalInstaller(filename, currentArch, currentVersion) {
  const base = path.basename(String(filename || ''));
  const match = base.match(/^PoultryAccounting-Setup-(\\d+\\.\\d+\\.\\d+)-(ia32|x64)\\.exe$/i);
  if (!match) return { ok: false, error: 'اسم الملف غير معتمد. اختر ملف PoultryAccounting-Setup الخاص بالبرنامج.' };
  const arch = match[2].toLowerCase();
  if (arch !== currentArch) return { ok: false, error: 'هذا الملف مخصص لمعمارية مختلفة. نسخة البرنامج الحالية: ' + currentArch + '، والملف: ' + arch + '.' };
  if (!isVersionNewer(match[1], currentVersion)) return { ok: false, error: 'إصدار ملف التحديث يجب أن يكون أحدث من الإصدار المثبت (' + currentVersion + ').' };
  return { ok: true, version: match[1], arch };
}

function buildDeferredInstallerScript() {
  return [
    'param([int]$ParentPid, [string]$InstallerPath)',
    '$ErrorActionPreference = "Stop"',
    'try { Wait-Process -Id $ParentPid -ErrorAction SilentlyContinue } catch {}',
    'Start-Process -FilePath $InstallerPath'
  ].join(String.fromCharCode(10));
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

module.exports = { BACKUP_SYSTEM, isVersionNewer, parseLocalInstaller, buildDeferredInstallerScript, isValidBackupPayload };
