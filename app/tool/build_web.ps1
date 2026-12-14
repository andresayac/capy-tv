# Produces release/CapyTV-web.zip, with index.html at the archive root.
# From the repository root: .\app\tool\build_web.ps1 -BaseHref /capytv/
param(
    [ValidatePattern('^/([^?#]*\/)?$')]
    [string]$BaseHref = '/'
)

$ErrorActionPreference = 'Stop'
$appDirectory = Split-Path -Parent $PSScriptRoot
$repositoryDirectory = Split-Path -Parent $appDirectory
$webDirectory = Join-Path $appDirectory 'build\web'
$releaseDirectory = Join-Path $repositoryDirectory 'release'

# A clean output: the folders versioned below must not mix with the last build's
# (its contents: the folder itself may be open in a terminal or Explorer)
if (Test-Path -LiteralPath $webDirectory) {
    Get-ChildItem -LiteralPath $webDirectory -Force | Remove-Item -Recurse -Force
}

Push-Location $appDirectory
try {
    # Serve the renderer from this hosting, rather than depending on Google's CDN.
    # Do not import .env: it also contains private provider and AI credentials.
    $webBuild = [DateTime]::UtcNow.ToString('yyyyMMddHHmmssfff')
    & flutter build web --release --no-web-resources-cdn --base-href $BaseHref --web-define "CAPY_WEB_BUILD=$webBuild"
    if ($LASTEXITCODE -ne 0) { throw 'Flutter web build failed; no package was created.' }
    # The worker that stretches the sync password off the page's thread (see web/index.html)
    $worker = Join-Path $webDirectory 'argon2_worker.js'
    & dart compile js -O2 --no-source-maps -o $worker tool/argon2_worker.dart
    if ($LASTEXITCODE -ne 0) { throw 'The password worker did not compile; no package was created.' }
    Remove-Item -LiteralPath "$worker.deps" -ErrorAction SilentlyContinue
}
finally {
    Pop-Location
}

# The host (Hestia's nginx) and Cloudflare keep .js, .css, .json and .wasm for years, whatever
# .htaccess says; only index.html is asked for anew each time. So index.html names every file by
# this release: the loose ones with ?v= and the build (see web/index.html), the folders below by
# moving them into one named after what is in them, so a release adds a folder only where
# something in it changed. assets also stays where it was: media_kit loads hls.js from there by a
# fixed path.
function Get-FolderHash([string]$Path) {
    $lines = [string[]]@(foreach ($file in Get-ChildItem -LiteralPath $Path -Recurse -File -Force) {
        $relative = $file.FullName.Substring($Path.Length + 1).Replace('\', '/')
        "$relative $((Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash)"
    })
    [Array]::Sort($lines, [StringComparer]::Ordinal)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $digest = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($lines -join "`n"))
        return ([BitConverter]::ToString($digest) -replace '-', '').Substring(0, 12).ToLowerInvariant()
    }
    finally {
        $sha.Dispose()
    }
}

function Move-IntoVersionedFolder([string]$Name) {
    $folder = Join-Path $webDirectory $Name
    $hash = Get-FolderHash $folder
    $staging = Join-Path $webDirectory "$Name.staging"
    Move-Item -LiteralPath $folder -Destination $staging
    New-Item -ItemType Directory -Path $folder | Out-Null
    Move-Item -LiteralPath $staging -Destination (Join-Path $folder $hash)
    return "$Name/$hash/"
}

$canvasKitBase = Move-IntoVersionedFolder 'canvaskit'
$moviBase = Move-IntoVersionedFolder 'movi'
$assetsHash = Get-FolderHash (Join-Path $webDirectory 'assets')
$assetsBase = "assets-v/$assetsHash/"
$assetsCopy = Join-Path $webDirectory "assets-v\$assetsHash"
New-Item -ItemType Directory -Path $assetsCopy -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $webDirectory 'assets') -Destination $assetsCopy -Recurse

$indexPath = Join-Path $webDirectory 'index.html'
$index = [System.IO.File]::ReadAllText($indexPath)
$placeholder = 'window.capyDirs = {"canvaskit":null,"assets":null,"movi":"movi/"};'
if (-not $index.Contains($placeholder)) { throw 'index.html has no window.capyDirs to fill in; no package was created.' }
if ($index.Contains('{{CAPY_WEB_BUILD}}')) { throw 'index.html still has {{CAPY_WEB_BUILD}}; no package was created.' }
$index = $index.Replace($placeholder, "window.capyDirs = {""canvaskit"":""$canvasKitBase"",""assets"":""$assetsBase"",""movi"":""$moviBase""};")
[System.IO.File]::WriteAllText($indexPath, $index, (New-Object System.Text.UTF8Encoding($false)))

# Keep Apache configuration even if the Flutter SDK skips dotfiles when copying web/.
Copy-Item -LiteralPath (Join-Path $appDirectory 'web\.htaccess') -Destination (Join-Path $webDirectory '.htaccess') -Force
New-Item -ItemType Directory -Path $releaseDirectory -Force | Out-Null
$archivePath = Join-Path $releaseDirectory 'CapyTV-web.zip'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$archiveStream = [System.IO.File]::Open($archivePath, [System.IO.FileMode]::Create)
$archive = New-Object System.IO.Compression.ZipArchive($archiveStream, [System.IO.Compression.ZipArchiveMode]::Create)
try {
    foreach ($file in Get-ChildItem -LiteralPath $webDirectory -Recurse -File -Force) {
        if ($file.Name -eq '.last_build_id') { continue }
        $entryName = $file.FullName.Substring($webDirectory.Length + 1).Replace('\', '/')
        [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $file.FullName, $entryName) | Out-Null
    }
}
finally {
    $archive.Dispose()
    $archiveStream.Dispose()
}

$instructions = @"
CAPY TV WEB - INSTALACION EN IPHONE

Esta compilacion utiliza la ruta base: $BaseHref

1. Descomprime CapyTV-web.zip y sube TODO su contenido a tu hosting.
   index.html debe quedar directamente en la carpeta publica de esa ruta.
   Incluye .htaccess si tu hosting utiliza Apache y permite su configuracion.
   No hace falta instalar Flutter ni Node en el hosting.
2. Abre el sitio mediante HTTPS. No abras index.html como archivo local.
3. En iPhone: abre la direccion en Safari, pulsa Compartir y elige
   Anadir a pantalla de inicio. Deja Abrir como app web activado si aparece.
   En la web aparece una guia de instalacion para iPhone y iPad; se oculta
   cuando abres Capy TV desde el icono instalado.
4. Prueba tu lista, una emision en directo y una pelicula desde un iPhone real.

La instalacion no guarda canales para verlos sin internet. El proveedor debe
permitir las conexiones del navegador (CORS), y los enlaces HTTP pueden ser
bloqueados bajo HTTPS. Tambien influyen los codecs y la version de iOS.

Instalada en un telefono o tablet, la app siempre se ve en horizontal: en iPhone,
con el telefono en vertical se dibuja girada (salvo con el teclado abierto).

No se incluyen canales, cuentas, claves privadas ni clave TMDB. Las funciones
de TMDB necesitan una compilacion con tu propia clave publica. No pases el
archivo .env completo a una compilacion web: sus valores serian visibles.

Para otra ruta, desde PowerShell en la raiz del repositorio:
  .\app\tool\build_web.ps1 -BaseHref /capytv/
Para la raiz del dominio:
  .\app\tool\build_web.ps1

Actualizaciones: extrae el zip nuevo en la misma carpeta, manteniendo dominio y ruta.
La app comprueba los archivos al volver a abrirse; no incluye cache offline.
Cada compilacion pide sus archivos con su propia version: los sueltos con ?v=
y las carpetas canvaskit/, movi/ y assets-v/ en subcarpetas con el nombre de su
contenido. Las copias viejas que guarden el hosting, Cloudflare o Safari no se
mezclan con la nueva. Solo index.html debe pedirse siempre de nuevo: no lo
guardes en cache en Cloudflare (si lo hiciste antes, purga esa pagina).
Pasados unos dias puedes borrar las subcarpetas de canvaskit/, movi/ y assets-v/
que no nombre el index.html actual (window.capyDirs).
La primera sincronizacion de esta version relee los datos cifrados de la cuenta
para recuperar listas omitidas por la version web anterior, conservando cambios
locales. No necesitas borrar tu cuenta ni los datos del servidor.
El proxy tools/img-proxy.mjs es solo de desarrollo: no lo expongas a Internet.
"@
Set-Content -LiteralPath (Join-Path $releaseDirectory 'INSTRUCCIONES-WEB.txt') -Value $instructions -Encoding UTF8
Write-Output "Ready: $archivePath"
Write-Output "Hosting base path: $BaseHref"
