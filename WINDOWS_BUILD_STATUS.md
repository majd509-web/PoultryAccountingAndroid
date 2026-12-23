# Windows desktop build status

This branch adds an Electron desktop packaging scaffold targeting Windows x64.
Electron 22.3.27 is intentionally pinned because Electron 23 removed Windows 7 support.
Electron 22 is end-of-life and no longer receives security fixes; this is a compatibility
trade-off, not a secure long-term runtime. Windows 10/11 should ultimately use a current
supported runtime in a separate modern build.

## Important functional blocker

The existing application startup requires AndroidBridge license methods:
- getLicenseState()
- activateLicense(code)

The desktop wrapper does not fake or bypass licensing. Until the license service is
ported to a Windows bridge (or a desktop licensing policy is approved), the existing
license gate will prevent normal desktop use.

## Build

GitHub Actions workflow: .github/workflows/windows-exe.yml
Artifact name: PoultryAccounting-Windows-Installer

This packaging scaffold has not yet been built or tested on Windows 7/10/11.
