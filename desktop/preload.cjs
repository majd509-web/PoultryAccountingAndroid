const { contextBridge } = require('electron');

contextBridge.exposeInMainWorld('PoultryDesktop', Object.freeze({
  platform: 'windows',
  appVersion: process.env.npm_package_version || '1.0.0'
}));
