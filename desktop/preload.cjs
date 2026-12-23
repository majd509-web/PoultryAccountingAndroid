const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('AndroidBridge', Object.freeze({
  getLicenseState: () => ipcRenderer.invoke('license:state').then(x => JSON.stringify(x)),
  activateLicense: code => ipcRenderer.invoke('license:activate', String(code || '')).then(x => JSON.stringify(x)),
  saveBackup: (filename, contents) => ipcRenderer.invoke('backup:save', filename, contents),
  installLocalUpdate: backupText => ipcRenderer.invoke('update:install-local', String(backupText || '')),
  installPatchUpdate: backupText => ipcRenderer.invoke('update:install-patch', String(backupText || '')),
  openBackupPicker: async () => {
    const result = await ipcRenderer.invoke('backup:open');
    if (!result.canceled && typeof window.onDesktopBackupSelected === 'function') {
      window.onDesktopBackupSelected(result.contents);
    }
    return result;
  }
}));
