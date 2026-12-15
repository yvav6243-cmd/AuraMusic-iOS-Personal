<#
.SYNOPSIS
    Generates an Apple Distribution signing certificate (.p12) and Base64 GitHub Secrets
    100% on Windows (no Mac required) for AuraMusic Ad Hoc / TestFlight distribution.

.DESCRIPTION
    1. Creates a private RSA-2048 key and CSR (AuraMusic.certSigningRequest).
    2. Prompts you to upload the CSR to developer.apple.com -> Certificates -> Apple Distribution
       and save the downloaded distribution.cer into the signing-output folder.
    3. Converts distribution.cer + private.key into a macOS-compatible .p12 file
       (uses -legacy on OpenSSL 3.x so macOS GitHub Actions `security import` succeeds cleanly).
    4. Optionally Base64-encodes your .mobileprovision and App Store Connect AuthKey_*.p8 files
       so you can paste them straight into GitHub -> Settings -> Secrets and variables -> Actions.

    All outputs are written to .\signing-output\ which is excluded from Git by .gitignore.
    NEVER upload or commit any file from signing-output\ to a public repository!
#>

$ErrorActionPreference = 'Stop'

function Find-OpenSSL {
    $cmd = Get-Command openssl -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $candidates = @(
        "$env:ProgramFiles\Git\usr\bin\openssl.exe",
        "$env:ProgramFiles\Git\mingw64\bin\openssl.exe",
        "$env:ProgramFiles\OpenSSL-Win64\bin\openssl.exe",
        "${env:ProgramFiles(x86)}\OpenSSL-Win32\bin\openssl.exe"
    )
    foreach ($p in $candidates) {
        if (Test-Path $p) { return $p }
    }
    return $null
}

$openssl = Find-OpenSSL
if (-not $openssl) {
    Write-Host "OpenSSL не найден на ПК." -ForegroundColor Red
    Write-Host "Установите OpenSSL (или Git for Windows) одной командой в PowerShell:" -ForegroundColor Yellow
    Write-Host "  winget install -e --id ShiningLight.OpenSSL.Light" -ForegroundColor Cyan
    Write-Host "или:" -ForegroundColor Yellow
    Write-Host "  winget install -e --id Git.Git" -ForegroundColor Cyan
    Write-Host "Затем перезапустите PowerShell и запустите этот скрипт снова." -ForegroundColor Yellow
    exit 1
}

$sslVersion = & $openssl version
Write-Host "Найден OpenSSL: $openssl ($sslVersion)" -ForegroundColor Green
$isOpenSSL3 = $sslVersion -match 'OpenSSL\s+3\.'

$outDir = Join-Path (Get-Location) 'signing-output'
if (-not (Test-Path $outDir)) {
    New-Item -ItemType Directory -Path $outDir | Out-Null
}

$keyPath = Join-Path $outDir 'auramusic_dist.key'
$csrPath = Join-Path $outDir 'AuraMusic.certSigningRequest'
$cerPath = Join-Path $outDir 'distribution.cer'
$pemPath = Join-Path $outDir 'distribution.pem'
$p12Path = Join-Path $outDir 'AuraMusic_Distribution.p12'

Write-Host ""
Write-Host "=== Шаг 1/4: Генерация приватного ключа и CSR ===" -ForegroundColor Cyan
$email = Read-Host "Введите ваш Apple ID email (для CSR)"
$cn = Read-Host "Введите ваше имя/латиницей (например, AuraMusic Personal)"
if ([string]::IsNullOrWhiteSpace($cn)) { $cn = 'AuraMusic Personal' }

if (-not (Test-Path $keyPath)) {
    & $openssl genrsa -out $keyPath 2048
    if ($LASTEXITCODE -ne 0) { throw "Не удалось создать приватный ключ." }
} else {
    Write-Host "Использую существующий приватный ключ: $keyPath" -ForegroundColor Yellow
}

& $openssl req -new -key $keyPath -out $csrPath -subj "/emailAddress=$email/CN=$cn/C=US"
if ($LASTEXITCODE -ne 0) { throw "Не удалось создать CSR." }

Write-Host ""
Write-Host "CSR создан: $csrPath" -ForegroundColor Green
Write-Host ""
Write-Host "=== Шаг 2/4: Получение сертификата в Apple Developer Portal ===" -ForegroundColor Cyan
Write-Host "1. Откройте: https://developer.apple.com/account/resources/certificates/add"
Write-Host "2. Выберите: 'Apple Distribution' (подходит и для Ad Hoc, и для TestFlight)."
Write-Host "3. Загрузите файл: $csrPath"
Write-Host "4. Скачайте готовый сертификат и сохраните его как: $cerPath"
Write-Host ""
Read-Host "Нажмите Enter, когда сохраните distribution.cer в папку signing-output"

if (-not (Test-Path $cerPath)) {
    throw "Файл $cerPath не найден. Сохраните скачанный сертификат как distribution.cer и повторите."
}

Write-Host ""
Write-Host "=== Шаг 3/4: Конвертация в .p12 (совместимо с macOS CI) ===" -ForegroundColor Cyan
& $openssl x509 -inform DER -in $cerPath -out $pemPath
if ($LASTEXITCODE -ne 0) { throw "Не удалось декодировать distribution.cer." }

$securePwd = Read-Host "Придумайте надёжный пароль для .p12 (запомните его для APPLE_DIST_CERT_PASSWORD)" -AsSecureString
$bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($securePwd)
$plainPwd = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
[System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)

if ([string]::IsNullOrWhiteSpace($plainPwd)) {
    throw "Пароль не может быть пустым."
}

$p12Args = @('pkcs12', '-export', '-out', $p12Path, '-inkey', $keyPath, '-in', $pemPath, '-passout', "pass:$plainPwd")
if ($isOpenSSL3) {
    # OpenSSL 3 uses AES-256-CBC by default, which macOS security import rejects unless -legacy is set!
    $p12Args += '-legacy'
}
& $openssl @p12Args
if ($LASTEXITCODE -ne 0) { throw "Не удалось создать .p12 файл." }

$p12B64 = [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($p12Path))
$p12B64File = Join-Path $outDir 'APPLE_DIST_CERT_P12_BASE64.base64.txt'
[System.IO.File]::WriteAllText($p12B64File, $p12B64)
Write-Host "Создан: $p12Path" -ForegroundColor Green
Write-Host "Base64 для GitHub Secret сохранён в: $p12B64File" -ForegroundColor Green

Write-Host ""
Write-Host "=== Шаг 4/4: Кодирование .mobileprovision (и опционально .p8) в Base64 ===" -ForegroundColor Cyan
Write-Host "Если вы уже скачали Ad Hoc профиль (.mobileprovision) с developer.apple.com,"
$provInput = Read-Host "перетащите путь к .mobileprovision сюда (или нажмите Enter, чтобы пропустить)"
$provInput = $provInput.Trim('"').Trim()
if ($provInput -and (Test-Path $provInput)) {
    $provB64 = [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($provInput))
    $provB64File = Join-Path $outDir 'APPLE_ADHOC_PROFILE_BASE64.base64.txt'
    [System.IO.File]::WriteAllText($provB64File, $provB64)
    Write-Host "Base64 профиля сохранён в: $provB64File" -ForegroundColor Green
}

$p8Input = Read-Host "Опционально (для TestFlight): путь к AuthKey_*.p8 (или Enter, чтобы пропустить)"
$p8Input = $p8Input.Trim('"').Trim()
if ($p8Input -and (Test-Path $p8Input)) {
    $p8B64 = [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($p8Input))
    $p8B64File = Join-Path $outDir 'ASC_API_KEY_P8_BASE64.base64.txt'
    [System.IO.File]::WriteAllText($p8B64File, $p8B64)
    Write-Host "Base64 API-ключа сохранён в: $p8B64File" -ForegroundColor Green
}

Write-Host ""
Write-Host "Готово! Скопируйте содержимое .base64.txt в GitHub -> Settings -> Secrets and variables -> Actions." -ForegroundColor Green
Write-Host "ВАЖНО: Храните папку signing-output в безопасности и НИКОГДА не публикуйте её!" -ForegroundColor Yellow
