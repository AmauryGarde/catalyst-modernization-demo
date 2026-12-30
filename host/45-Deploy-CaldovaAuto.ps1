# Runs ON the Hyper-V host. Deploys the real Caldova Auto app (ASP.NET MVC, .NET Framework 4.7.1) so that
# Catalyst can discover it as a web app and GitHub Copilot modernization code insights can be attached to it:
#   CALD-SQL01  database CaldovaAuto (schema + synthetic seed) with a dedicated login
#   CALD-WEB01  build from the pinned caldova-ignite-demo commit, IIS site "CaldovaAuto" on port 8090
# The app source is downloaded at run time (it has no license and is not part of this repo) and not modified.
# No Visual Studio needed: nuget.exe restores packages and the Roslyn compiler package builds the assembly.
# Needs SQL Server Express on CALD-SQL01 (-AcceptSqlExpressLicense). Safe to re-run.
param(
    [string]$SecretsPath = 'C:\Lab\.lab\secrets.json',
    [string]$ConfigPath = 'C:\Lab\.lab\lab.settings.json',
    [string]$CaldovaRef = '1e1ed5fa92c7ca7cb2d0edb2a762e1d85927f9e1',
    [int]$Port = 8090
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$cfg = Get-Content $ConfigPath -Raw | ConvertFrom-Json
if (-not $cfg.AcceptSqlExpressLicense) { '[skip] Caldova Auto needs SQL Server Express (AcceptSqlExpressLicense=false)'; return }

$sec = Get-Content $SecretsPath -Raw | ConvertFrom-Json
foreach ($n in 'AutoDbPassword', 'AutoDemoPassword', 'AutoHandoffSecret') {
    # The app rejects a handoff secret shorter than 32 bytes; 36 random bytes give 52 characters
    if (-not $sec.$n -or ($n -eq 'AutoHandoffSecret' -and $sec.$n.Length -lt 32)) {
        $bytes = New-Object byte[] $(if ($n -eq 'AutoHandoffSecret') { 36 } else { 18 })
        (New-Object Security.Cryptography.RNGCryptoServiceProvider).GetBytes($bytes)
        $sec | Add-Member -NotePropertyName $n -NotePropertyValue ('Aa9#' + [Convert]::ToBase64String($bytes).Replace('+', '-').Replace('/', '_')) -Force
    }
}
$sec | ConvertTo-Json | Set-Content $SecretsPath -Encoding utf8

$cred = New-Object PSCredential '.\Administrator', (ConvertTo-SecureString $sec.GuestAdminPassword -AsPlainText -Force)
$web = ($cfg.NestedVms | Where-Object Role -eq 'web-storefront')
$sql = ($cfg.NestedVms | Where-Object Role -eq 'sql')
$zipUrl = "https://codeload.github.com/nishanil/caldova-ignite-demo/zip/$CaldovaRef"

$getSource = {
    param($zipUrl, $ref)
    $root = "C:\Caldova\caldova-ignite-demo-$ref"
    if (-not (Test-Path "$root\apps\auto")) {
        New-Item -ItemType Directory -Force C:\Caldova | Out-Null
        & curl.exe -fsSL --retry 5 -o C:\Caldova\src.zip $zipUrl
        if ($LASTEXITCODE) { throw "source download failed ($LASTEXITCODE)" }
        Expand-Archive C:\Caldova\src.zip -DestinationPath C:\Caldova -Force
    }
    $root
}

# --- 1. Database --------------------------------------------------------------------------------------
Invoke-Command -VMName $sql.Name -Credential $cred -ArgumentList $getSource.ToString(), $zipUrl, $CaldovaRef, $sec.AutoDbPassword {
    param($getSourceText, $zipUrl, $ref, $dbPassword)
    $ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
    $root = & ([scriptblock]::Create($getSourceText)) $zipUrl $ref
    function Invoke-Sql([string]$db, [string]$text) {
        $cn = New-Object System.Data.SqlClient.SqlConnection "Server=localhost,1433;Database=$db;Integrated Security=True"
        $cn.Open()
        try { $c = $cn.CreateCommand(); $c.CommandText = $text; $c.ExecuteScalar() } finally { $cn.Close() }
    }
    function Invoke-SqlFile([string]$file) {
        # One connection per file: transactions and SET options must survive across GO batches
        $cn = New-Object System.Data.SqlClient.SqlConnection 'Server=localhost,1433;Database=CaldovaAuto;Integrated Security=True'
        $cn.Open()
        try {
            foreach ($batch in ([IO.File]::ReadAllText($file) -split '(?im)^\s*GO\s*$')) {
                if ($batch.Trim()) { $c = $cn.CreateCommand(); $c.CommandText = $batch; $null = $c.ExecuteNonQuery() }
            }
        } finally { $cn.Close() }
    }
    $null = Invoke-Sql 'master' "IF DB_ID('CaldovaAuto') IS NULL CREATE DATABASE CaldovaAuto"
    if ((Invoke-Sql 'CaldovaAuto' "SELECT COUNT(*) FROM sys.tables WHERE name = 'Customers'") -eq 0) {
        foreach ($f in '001-schema.sql', '002-seed.sql', '003-routines.sql') { Invoke-SqlFile "$root\databases\auto-sqlserver\$f" }
    }
    $p = $dbPassword.Replace("'", "''")
    $null = Invoke-Sql 'master' "IF SUSER_ID('caldova_auto') IS NULL CREATE LOGIN caldova_auto WITH PASSWORD = '$p' ELSE ALTER LOGIN caldova_auto WITH PASSWORD = '$p'"
    $null = Invoke-Sql 'CaldovaAuto' "IF USER_ID('caldova_auto') IS NULL CREATE USER caldova_auto FOR LOGIN caldova_auto; ALTER ROLE db_owner ADD MEMBER caldova_auto"
    Write-VolumeCache C
    "[ok] ${env:COMPUTERNAME}: CaldovaAuto database ready ($(Invoke-Sql 'CaldovaAuto' 'SELECT COUNT(*) FROM sys.tables') tables)"
}

# --- 2. Build + IIS site ------------------------------------------------------------------------------
Invoke-Command -VMName $web.Name -Credential $cred -ArgumentList $getSource.ToString(), $zipUrl, $CaldovaRef, $sql.Ip, $sec, $Port {
    param($getSourceText, $zipUrl, $ref, $sqlIp, $sec, $port)
    $ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
    $root = & ([scriptblock]::Create($getSourceText)) $zipUrl $ref
    $proj = "$root\apps\auto\src\Caldova.Auto"
    $packages = "$root\apps\auto\packages"
    $tools = 'C:\Caldova\tools'
    New-Item -ItemType Directory -Force $tools | Out-Null

    $nuget = "$tools\nuget.exe"
    if (-not (Test-Path $nuget)) {
        & curl.exe -fsSL --retry 5 -o $nuget https://dist.nuget.org/win-x86-commandline/latest/nuget.exe
        if ($LASTEXITCODE) { throw 'nuget.exe download failed' }
    }
    $sig = Get-AuthenticodeSignature $nuget
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') { throw "nuget.exe signature: $($sig.Status)" }
    $ErrorActionPreference = 'Continue'
    $log = & $nuget restore "$proj\packages.config" -PackagesDirectory $packages -NonInteractive -Source https://api.nuget.org/v3/index.json 2>&1
    if ($LASTEXITCODE) { throw "package restore failed: $log" }
    $log = & $nuget install Microsoft.Net.Compilers.Toolset -Version 4.8.0 -OutputDirectory $tools -NonInteractive -Source https://api.nuget.org/v3/index.json 2>&1
    if ($LASTEXITCODE) { throw "compiler restore failed: $log" }

    $refDir = "$packages\Microsoft.NETFramework.ReferenceAssemblies.net471.1.0.3\build\.NETFramework\v4.7.1"
    $framework = 'mscorlib', 'System', 'System.Core', 'System.ComponentModel.DataAnnotations', 'System.Configuration',
                 'System.Data', 'System.Drawing', 'System.Runtime.Serialization', 'System.Security', 'System.Web',
                 'System.Web.Extensions', 'Microsoft.CSharp' | ForEach-Object { "$refDir\$_.dll" }
    $libs = @(
        "$packages\Microsoft.AspNet.Mvc.5.2.9\lib\net45\System.Web.Mvc.dll"
        "$packages\Microsoft.AspNet.Razor.3.2.9\lib\net45\System.Web.Razor.dll"
        "$packages\Microsoft.AspNet.WebPages.3.2.9\lib\net45\System.Web.Helpers.dll"
        "$packages\Microsoft.AspNet.WebPages.3.2.9\lib\net45\System.Web.WebPages.dll"
        "$packages\Microsoft.AspNet.WebPages.3.2.9\lib\net45\System.Web.WebPages.Deployment.dll"
        "$packages\Microsoft.AspNet.WebPages.3.2.9\lib\net45\System.Web.WebPages.Razor.dll"
        "$packages\Microsoft.Web.Infrastructure.2.0.0\lib\net40\Microsoft.Web.Infrastructure.dll"
        "$packages\Newtonsoft.Json.13.0.3\lib\net45\Newtonsoft.Json.dll"
    )
    $site = 'C:\inetpub\caldova-auto'
    New-Item -ItemType Directory -Force "$site\bin" | Out-Null
    $sources = (Get-ChildItem $proj -Recurse -Filter *.cs | Where-Object FullName -notmatch '\\(bin|obj)\\').FullName
    $cscArgs = @('/noconfig', '/nostdlib+', '/nologo', '/target:library', '/langversion:7.3', "/out:$site\bin\Caldova.Auto.dll") +
        (($framework + $libs) | ForEach-Object { "/reference:$_" }) + $sources
    Import-Module WebAdministration
    if (Test-Path IIS:\AppPools\CaldovaAuto) { Stop-WebAppPool CaldovaAuto -ErrorAction SilentlyContinue; Start-Sleep -Seconds 5 }
    $log = & "$tools\Microsoft.Net.Compilers.Toolset.4.8.0\tasks\net472\csc.exe" @cscArgs 2>&1
    if ($LASTEXITCODE) { throw "compile failed: $($log | Select-Object -First 8)" }
    $ErrorActionPreference = 'Stop'
    Copy-Item $libs "$site\bin" -Force
    Copy-Item "$proj\Global.asax", "$proj\Web.config" $site -Force
    Copy-Item "$proj\Views", "$proj\Content" $site -Recurse -Force

    [xml]$wc = Get-Content "$site\Web.config" -Raw
    $b = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
    $b['Data Source'] = "$sqlIp,1433"; $b['Initial Catalog'] = 'CaldovaAuto'; $b['User ID'] = 'caldova_auto'; $b['Password'] = $sec.AutoDbPassword
    ($wc.configuration.connectionStrings.add | Where-Object name -eq 'AutoDb').connectionString = $b.ConnectionString
    ($wc.configuration.appSettings.add | Where-Object key -eq 'HomePortalBaseUrl').value = 'http://localhost:18091'
    $wc.Save("$site\Web.config")

    $null = Install-WindowsFeature Web-Server, Web-Asp-Net45
    $photos = 'C:\CaldovaData\AutoPhotos'
    New-Item -ItemType Directory -Force $photos | Out-Null
    if (-not (Test-Path IIS:\AppPools\CaldovaAuto)) { $null = New-WebAppPool CaldovaAuto }
    $envPath = "system.applicationHost/applicationPools/add[@name='CaldovaAuto']/environmentVariables"
    Clear-WebConfiguration -PSPath 'MACHINE/WEBROOT/APPHOST' -Filter $envPath
    $vars = @{ CALDOVA_DEMO_PASSWORD = $sec.AutoDemoPassword; CALDOVA_HANDOFF_SECRET = $sec.AutoHandoffSecret; AUTO_PHOTO_ROOT = $photos }
    foreach ($k in $vars.Keys) { Add-WebConfigurationProperty -PSPath 'MACHINE/WEBROOT/APPHOST' -Filter $envPath -Name '.' -Value @{ name = $k; value = $vars[$k] } }
    & icacls.exe $photos /grant 'IIS AppPool\CaldovaAuto:(OI)(CI)M' | Out-Null
    if (-not (Get-Website | Where-Object Name -eq 'CaldovaAuto')) {
        $null = New-Website -Name CaldovaAuto -Port $port -PhysicalPath $site -ApplicationPool CaldovaAuto
    }
    Start-WebAppPool CaldovaAuto -ErrorAction SilentlyContinue
    Start-Website CaldovaAuto
    if (-not (Get-NetFirewallRule -Name CaldovaAuto -ErrorAction SilentlyContinue)) {
        $null = New-NetFirewallRule -Name CaldovaAuto -DisplayName 'Caldova Auto' -Direction Inbound -Protocol TCP -LocalPort $port -Action Allow
    }
    Write-VolumeCache C

    # Real sign-in: proves the views compile and the session works
    $base = "http://localhost:$port"
    $login = Invoke-WebRequest "$base/Account/Login" -UseBasicParsing -SessionVariable s -TimeoutSec 120
    $token = [regex]::Match($login.Content, 'name="__RequestVerificationToken" type="hidden" value="([^"]+)"').Groups[1].Value
    $signedIn = Invoke-WebRequest "$base/Account/Login" -Method Post -UseBasicParsing -WebSession $s -TimeoutSec 120 `
        -Body @{ __RequestVerificationToken = $token; Username = 'customer'; Password = $sec.AutoDemoPassword }
    if ($signedIn.Content -match 'demo username or password is incorrect' -or $signedIn.Content -match 'name="Password"') { throw 'sign-in failed' }
    "[ok] ${env:COMPUTERNAME}: Caldova Auto running on port $port (signed in as customer, HTTP $($signedIn.StatusCode))"
}
