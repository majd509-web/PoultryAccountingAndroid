const { app, BrowserWindow, ipcMain, dialog } = require('electron');
const path = require('path');
const fs = require('fs');
const os = require('os');
const crypto = require('crypto');
const https = require('https');
const { spawn } = require('child_process');

const LICENSE_URL = 'https://fragrant-salad-d012.majd-509.workers.dev';
const PUBLIC_KEY = 'MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA5OBrmmEVxH+q9Vntxu8DgWt+tF1CzFBTuo+3DeF3+gfLj/W+WLRsywg+XjYKV22rnVPBQ/uhNUFQKrMuZnB7VNbbrPTt32evA3RRNwYlSA2YXQn0IvIc6xT9sf9AovvOy9o/YvKNM+KRoYKmh0Km/cTW61ZxQNennila+0l54mbjPmVALeJMtHfOG05iEjS/NeysnfZiupGDSNosDXGfUIyWmvTLlJQj7wPuf4dVqqbTBTOm3S3xOet8H0XPYVOIFP7j07bsznXrr+Ryo991rTIp1sZxBkvN3Rjk3+z9j8LSsyqIVvSi1/g+CYU+GXuX2361XKwZxlwqMjK42UZruQIDAQAB';
const DEVICE_FILE = 'device.json';
const LICENSE_FILE = 'license.json';
let mainWindow;

function readJson(name, fallback = {}) {
  try { return JSON.parse(fs.readFileSync(path.join(app.getPath('userData'), name), 'utf8')); }
  catch (_) { return fallback; }
}
function writeJson(name, value) {
  const dir = app.getPath('userData');
  fs.mkdirSync(dir, { recursive: true });
  const temp = path.join(dir, name + '.tmp');
  fs.writeFileSync(temp, JSON.stringify(value), { mode: 0o600 });
  fs.renameSync(temp, path.join(dir, name));
}
function deviceId() {
  let d = readJson(DEVICE_FILE, {});
  if (!d.id) { d.id = 'windows-' + crypto.randomUUID(); writeJson(DEVICE_FILE, d); }
  return d.id;
}
function verifyToken(token, expectedDevice) {
  try {
    const parts = String(token).split('.');
    if (parts.length !== 2) return null;
    const payloadText = Buffer.from(parts[0], 'base64url').toString('utf8');
    const signature = Buffer.from(parts[1], 'base64url');
    const key = '-----BEGIN PUBLIC KEY-----\n' +
      PUBLIC_KEY.match(/.{1,64}/g).join('\n') +
      '\n-----END PUBLIC KEY-----';
    if (!crypto.verify('RSA-SHA256', Buffer.from(parts[0], 'utf8'), key, signature)) return null;
    const payload = JSON.parse(payloadText);
    if (payload.deviceId !== expectedDevice || payload.v !== 1 || !payload.licenseId) return null;
    return payload;
  } catch (_) { return null; }
}
function postJson(endpoint, body) {
  return new Promise((resolve, reject) => {
    const data = Buffer.from(JSON.stringify(body));
    const req = https.request(new URL(endpoint, LICENSE_URL), {
      method: 'POST',
      headers: { 'Content-Type': 'application/json; charset=utf-8', 'Content-Length': data.length },
      timeout: 7000
    }, res => {
      let raw = '';
      res.setEncoding('utf8');
      res.on('data', chunk => raw += chunk);
      res.on('end', () => {
        try { resolve({ status: res.statusCode, data: JSON.parse(raw || '{}') }); }
        catch (e) { reject(e); }
      });
    });
    req.on('timeout', () => req.destroy(new Error('timeout')));
    req.on('error', reject);
    req.write(data);
    req.end();
  });
}
function licenseState() {
  const saved = readJson(LICENSE_FILE, {});
  const payload = verifyToken(saved.token, deviceId());
  if (!payload || payload.licenseId !== saved.licenseId) return { licensed: false };
  return { licensed: true };
}
ipcMain.handle('license:state', async () => {
  const saved = readJson(LICENSE_FILE, {});
  const state = licenseState();
  if (state.licensed) {
    // A temporary network failure does not invalidate a locally verified signed license.
    postJson('/api/status', { licenseId: saved.licenseId, deviceId: deviceId() })
      .then(({ data }) => {
        if (!data.ok || !data.active) {
          try { fs.unlinkSync(path.join(app.getPath('userData'), LICENSE_FILE)); } catch (_) {}
          if (mainWindow && !mainWindow.isDestroyed())
            mainWindow.webContents.executeJavaScript("showLicenseGate('تم إيقاف ترخيص هذا الجهاز. راجع مدير البرنامج.')");
        }
      }).catch(() => {});
  }
  return state;
});
ipcMain.handle('license:activate', async (_event, code) => {
  try {
    const { data } = await postJson('/api/activate', {
      code: String(code || '').trim(),
      deviceId: deviceId(),
      deviceName: os.hostname()
    });
    if (!data.ok) return { ok: false, error: data.error || 'الكود غير صالح.' };
    const token = data.token || '';
    const payload = verifyToken(token, deviceId());
    if (!payload) return { ok: false, error: 'تعذر التحقق من توقيع الترخيص.' };
    writeJson(LICENSE_FILE, { token, licenseId: payload.licenseId });
    return { ok: true };
  } catch (_) {
    return { ok: false, error: 'تعذر الاتصال بخادم التفعيل. تحقق من الإنترنت ثم أعد المحاولة.' };
  }
});
ipcMain.handle('backup:save', async (_event, filename, contents) => {
  const result = await dialog.showSaveDialog(mainWindow, {
    title: 'حفظ النسخة الاحتياطية',
    defaultPath: filename || 'backup.json',
    filters: [{ name: 'JSON', extensions: ['json'] }]
  });
  if (result.canceled || !result.filePath) return { ok: false, canceled: true };
  fs.writeFileSync(result.filePath, String(contents || '{}'), 'utf8');
  return { ok: true };
});
ipcMain.handle('backup:open', async () => {
  const result = await dialog.showOpenDialog(mainWindow, {
    title: 'استعادة نسخة احتياطية',
    properties: ['openFile'],
    filters: [{ name: 'JSON', extensions: ['json'] }]
  });
  return result.canceled || !result.filePaths[0]
    ? { canceled: true }
    : { canceled: false, contents: fs.readFileSync(result.filePaths[0], 'utf8') };
});


ipcMain.handle('update:install-local', async (_event, backupText) => {
  let backup;
  try {
    backup = JSON.parse(String(backupText || ''));
    if (!backup || backup.system !== 'نظام محاسبة مدبح فروج وتقطيع شامل' || !backup.state || typeof backup.state !== 'object') {
      return { ok: false, error: 'تعذر التحقق من بيانات النسخة الاحتياطية؛ أوقفنا التحديث لحماية بياناتك.' };
    }
  } catch (_) {
    return { ok: false, error: 'بيانات النسخة الاحتياطية غير صالحة؛ لم يبدأ التحديث.' };
  }
  const picked = await dialog.showOpenDialog(mainWindow, {
    title: 'اختر ملف تحديث محاسبة مدبح الفروج',
    properties: ['openFile'],
    filters: [{ name: 'ملف تحديث البرنامج', extensions: ['exe'] }]
  });
  if (picked.canceled || !picked.filePaths[0]) return { ok: false, canceled: true };
  const installerPath = picked.filePaths[0];
  const base = path.basename(installerPath);
  const match = base.match(/^PoultryAccounting-Setup-(\d+\.\d+\.\d+)-(ia32|x64)\.exe$/i);
  if (!match) return { ok: false, error: 'اسم الملف غير معتمد. اختر ملف PoultryAccounting-Setup الخاص بالبرنامج.' };
  const targetArch = match[2].toLowerCase();
  if (targetArch !== process.arch) {
    return { ok: false, error: 'هذا الملف مخصص لمعمارية مختلفة. نسخة البرنامج الحالية: ' + process.arch + '، والملف: ' + targetArch + '.' };
  }
  const nextVersion = match[1].split('.').map(Number);
  const currentVersion = app.getVersion().split('.').map(Number);
  let newer = false;
  for (let i = 0; i < 3; i++) {
    if (nextVersion[i] > (currentVersion[i] || 0)) { newer = true; break; }
    if (nextVersion[i] < (currentVersion[i] || 0)) break;
  }
  if (!newer) return { ok: false, error: 'إصدار ملف التحديث يجب أن يكون أحدث من الإصدار المثبت (' + app.getVersion() + ').' };
  try {
    if (!fs.existsSync(installerPath) || !fs.statSync(installerPath).isFile()) return { ok: false, error: 'ملف التحديث غير موجود أو غير صالح.' };
    const backupDir = path.join(app.getPath('userData'), 'update-backups');
    fs.mkdirSync(backupDir, { recursive: true });
    const stamp = new Date().toISOString().replace(/[:.]/g, '-');
    const backupPath = path.join(backupDir, 'before-update-' + stamp + '.json');
    fs.writeFileSync(backupPath, JSON.stringify(backup, null, 2), { flag: 'wx' });
    await new Promise((resolve, reject) => {
      const child = spawn(installerPath, [], { detached: true, stdio: 'ignore', windowsHide: false });
      child.once('error', reject);
      child.once('spawn', () => {
        child.unref();
        setTimeout(() => app.quit(), 700);
        resolve();
      });
    });
    return { ok: true, version: match[1], arch: targetArch, backupSaved: true };
  } catch (error) {
    return { ok: false, error: 'تعذر بدء التحديث: ' + (error.message || 'خطأ غير معروف') };
  }
});

function createWindow() {
  mainWindow = new BrowserWindow({
    width: 1440, height: 900, minWidth: 1050, minHeight: 700,
    show: false, autoHideMenuBar: true, backgroundColor: '#f5f7fb',
    webPreferences: {
      preload: path.join(__dirname, 'preload.cjs'),
      contextIsolation: true, nodeIntegration: false, sandbox: true
    }
  });
  mainWindow.loadFile(path.join(__dirname, '..', 'app', 'src', 'main', 'assets', 'index.html'));
  mainWindow.once('ready-to-show', () => mainWindow.show());
}
app.whenReady().then(() => {
  createWindow();
  app.on('activate', () => { if (BrowserWindow.getAllWindows().length === 0) createWindow(); });
});
app.on('window-all-closed', () => { if (process.platform !== 'darwin') app.quit(); });
