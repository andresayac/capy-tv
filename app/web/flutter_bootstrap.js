{{flutter_js}}
{{flutter_build_config}}

// Hestia may give .js files a long lifetime before Apache's .htaccess is consulted.
// A release-specific entry point makes an updated index load the updated application.
const capyBuild = '{{CAPY_WEB_BUILD}}';
const capyVersion = capyBuild.startsWith('{') ? Date.now().toString() : capyBuild;
for (const build of _flutter.buildConfig.builds) {
  for (const key of ['mainJsPath', 'mainWasmPath', 'jsSupportRuntimePath']) {
    if (build[key]) build[key] += `?v=${encodeURIComponent(capyVersion)}`;
  }
}
// The renderer and the assets from the folders named after their contents, where
// tool/build_web.ps1 put them (see window.capyDirs in index.html); Flutter's own place otherwise.
const capyConfig = {};
const capyDirs = window.capyDirs || {};
if (capyDirs.canvaskit) capyConfig.canvasKitBaseUrl = capyDirs.canvaskit;
if (capyDirs.assets) capyConfig.assetBase = capyDirs.assets;
_flutter.loader.load({ config: capyConfig });
