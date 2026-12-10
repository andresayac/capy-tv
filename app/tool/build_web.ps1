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

Push-Location $appDirectory
try {
    # Serve the renderer from this hosting, rather than depending on Google's CDN.
    # Do not import .env: it also contains private provider and AI credentials.
    $webBuild = [DateTime]::UtcNow.ToString('yyyyMMddHHmmssfff')
    & flutter build web --release --no-web-resources-cdn --base-href $BaseHref --web-define "CAPY_WEB_BUILD=$webBuild"
    if ($LASTEXITCODE -ne 0) { throw 'Flutter web build failed; no package was created.' }
}
finally {
    Pop-Location
}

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

No se incluyen canales, cuentas, claves privadas ni clave TMDB. Las funciones
de TMDB necesitan una compilacion con tu propia clave publica. No pases el
archivo .env completo a una compilacion web: sus valores serian visibles.

Para otra ruta, desde PowerShell en la raiz del repositorio:
  .\app\tool\build_web.ps1 -BaseHref /capytv/
Para la raiz del dominio:
  .\app\tool\build_web.ps1

Actualizaciones: reemplaza los archivos de la web manteniendo dominio y ruta.
La app comprueba los archivos al volver a abrirse; no incluye cache offline.
El programa se carga con una URL distinta para cada compilacion. Si Cloudflare
tenia una pagina antigua en cache, purga esa pagina tras subir la actualizacion.
La primera sincronizacion de esta version relee los datos cifrados de la cuenta
para recuperar listas omitidas por la version web anterior, conservando cambios
locales. No necesitas borrar tu cuenta ni los datos del servidor.
El proxy tools/img-proxy.mjs es solo de desarrollo: no lo expongas a Internet.
"@
Set-Content -LiteralPath (Join-Path $releaseDirectory 'INSTRUCCIONES-WEB.txt') -Value $instructions -Encoding UTF8
Write-Output "Ready: $archivePath"
Write-Output "Hosting base path: $BaseHref"
