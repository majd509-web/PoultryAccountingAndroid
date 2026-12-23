# Windows desktop build status

The Windows branch now includes an Electron desktop wrapper and a desktop bridge that
implements the same JavaScript-facing AndroidBridge methods used by the app:
- locally verifies the existing RSA-signed device license token;
- activates a license through the existing license service;
- checks remote license status without blocking offline startup;
- saves JSON backups using a Windows save dialog.

The desktop device receives its own Windows-specific device ID. An Android activation
code is not assumed to transfer to Windows; a valid license activation for this desktop
device is required.

## Compatibility
Electron 22.3.27 is pinned as the last Electron major with Windows 7 support.
Electron 22 is end-of-life and receives no security updates. This is a compatibility
trade-off. Windows 10/11 can run the build, but a separate current Electron build should
be produced for secure ongoing use.

## Build and verification
GitHub Actions workflow: .github/workflows/windows-exe.yml
Artifact name: PoultryAccounting-Windows-Installer

The workflow creates a Windows x64 NSIS installer. The source changes have not yet been
built or tested on Windows. Do not treat the installer as ready until a successful
workflow run and a real installation test are completed.
