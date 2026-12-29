import json
from pathlib import Path
from shutil import copyfile

def replace(path, old, new):
    p=Path(path); s=p.read_text()
    assert s.count(old)==1, f"Upstream changed: {path}: {old[:80]!r}"
    p.write_text(s.replace(old,new))

overlay=Path(".intel-overlay/scripts")
copyfile(overlay/"intel-updater.mjs","apps/desktop/src/intel-updater.mjs")
config=Path("apps/desktop/electron-builder.config.json")
c=json.loads(config.read_text())
assert "extraResources" not in c
c["extraResources"]=[{"from":"intel-update-resources","to":".","filter":["**/*"]}]
config.write_text(json.dumps(c,indent=2)+"\n")
provider="apps/desktop/src/desktop-update-provider.ts"
replace(provider,'intel-v${version}-r1/bb-', 'intel-v${version}-r2/bb-')
test="apps/desktop/test/desktop-update-provider.test.ts"
replace(test,'intel-v0.52.1-r1/bb-', 'intel-v0.52.1-r2/bb-')
smoke="apps/desktop/scripts/smoke-packaged-app.mjs"
replace(smoke,'intel-v9999.0.0-r1/bb-', 'intel-v9999.0.0-r2/bb-')
ui=Path("apps/app/src/components/settings/UpdatesSettingsSection.tsx")
s=ui.read_text()
assert s.count("-r1")==1
ui.write_text(s.replace("-r1","-r2"))
main="apps/desktop/src/main.ts"
replace(main,'import { createDesktopQuitController } from "./desktop-quit.js";',
    'import { createDesktopQuitController } from "./desktop-quit.js";\n'
    'import { createIntelUpdater, markIntelHealthy } from "./intel-updater.mjs";\n'
    'let intelUpdater: ReturnType<typeof createIntelUpdater> | null = null;')
replace(main,'    serverDaemonLogsAvailable: true,',
    '    serverDaemonLogsAvailable: true,\n'
    '    ...(intelUpdater?.ready ? { downloadState: "downloaded" as const, updateDownloaded: true, pendingVersion: intelUpdater.ready.version } :\n'
    '        intelUpdater?.busy ? { downloadState: "downloading" as const } : {}),')
replace(main,'  await loadWindowUrl({ responseTimeoutMs: null, url: serverUrl });\n  if (shouldOpenDevTools())',
    '  await loadWindowUrl({ responseTimeoutMs: null, url: serverUrl });\n'
    '  void markIntelHealthy(getDesktopVersion(process.env.BB_DESKTOP_VERSION)).catch((error: unknown) => desktopLogger.warn("Intel readiness marker: " + String(error)));\n'
    '  if (shouldOpenDevTools())')
replace(main,'  await stopOwnedRuntime();\n}\n\nasync function checkDesktopUpdates()',
    '  await stopOwnedRuntime();\n'
    '  await intelUpdater?.installOnQuit().catch((error: unknown) => desktopLogger.error("Intel update launch failed: " + String(error)));\n'
    '}\n\nasync function checkDesktopUpdates()')
replace(main,'async function installDesktopUpdate(): Promise<void> {',
    'async function installDesktopUpdate(): Promise<void> {\n'
    '  if (intelUpdater?.ready) { app.quit(); return; }')
replace(main,'  desktopUpdateService.subscribe(() => {\n    sendDesktopInfoChanged();\n  });',
    '  intelUpdater = createIntelUpdater({ app, logger: desktopLogger, onChange: sendDesktopInfoChanged });\n'
    '  desktopUpdateService.subscribe((info) => {\n'
    '    sendDesktopInfoChanged();\n'
    '    if (info.updateAvailable && !quitting && !process.env.BB_DESKTOP_VERSION_FEED_URL) {\n'
    '      void intelUpdater?.consider(info.latestVersion, desktopVersion).catch((error: unknown) => desktopLogger.warn("Intel update: " + String(error)));\n'
    '    }\n'
    '  });')
