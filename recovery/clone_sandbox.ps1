
$ErrorActionPreference = "Stop"

$timestamp = Get-Date -Format "yyyyMMdd_HHmmss_fff"

$backupDir = Join-Path $PSScriptRoot "../runtime/backups"

New-Item -ItemType Directory -Force -Path $backupDir | Out-Null

$backupFile = Join-Path $backupDir "nexus_$timestamp.dump"

$containerFile = "/tmp/nexus_$timestamp.dump"

Write-Host "[1] Creating database backup..."

docker exec nexus-final-postgres pg_dump -U nexus_admin -d nexus_final_live -Fc -f $containerFile

if ($LASTEXITCODE -ne 0) {
    throw "Backup creation failed"
}

Write-Host "[2] Copying backup to Windows..."

docker cp "nexus-final-postgres:${containerFile}" $backupFile

if ($LASTEXITCODE -ne 0) {
    throw "Backup copy failed"
}

Write-Host "[3] Calculating SHA-256..."

$hashOutput = docker exec nexus-final-postgres sha256sum $containerFile

if ($LASTEXITCODE -ne 0) {
    throw "Container hash calculation failed"
}

$dockerHash = ($hashOutput -split "\s+")[0]

$windowsHash = (Get-FileHash $backupFile -Algorithm SHA256).Hash

Write-Host "Docker SHA256:  $dockerHash"
Write-Host "Windows SHA256: $windowsHash"

if ($dockerHash -ne $windowsHash) {
    throw "SECURITY ERROR: Backup integrity verification failed"
}

Write-Host "[4] Backup integrity verified" -ForegroundColor Green

Write-Host "Backup location: $backupFile"

Write-Host "[5] Copying verified backup to Sandbox..."

docker cp $backupFile "nexus-final-sandbox:${containerFile}"

if ($LASTEXITCODE -ne 0) {
    throw "Sandbox backup copy failed"
}

Write-Host "[6] Verifying Sandbox backup integrity..."

$sandboxHashOutput = docker exec nexus-final-sandbox sha256sum $containerFile

if ($LASTEXITCODE -ne 0) {
    throw "Sandbox hash calculation failed"
}

$sandboxHash = ($sandboxHashOutput -split "\s+")[0]

if ($sandboxHash -ne $windowsHash) {
    throw "SECURITY ERROR: Sandbox backup integrity failed"
}

Write-Host "Sandbox integrity verified" -ForegroundColor Green

$cloneDb = "sandbox_clone_$timestamp"

Write-Host "[7] Creating isolated clone database..."

docker exec nexus-final-sandbox createdb -U sandbox_admin -T template0 $cloneDb

if ($LASTEXITCODE -ne 0) {
    throw "Sandbox database creation failed"
}

Write-Host "[8] Restoring verified backup..."

docker exec nexus-final-sandbox pg_restore -U sandbox_admin -d $cloneDb --no-owner --no-privileges --exit-on-error --single-transaction $containerFile

if ($LASTEXITCODE -ne 0) {
    throw "Sandbox restore failed"
}

Write-Host "Sandbox clone created successfully" -ForegroundColor Green

Write-Host "Clone database: $cloneDb"

Write-Host "[9] Validating restored database content..."

$tables = @(
    "public.accounts",
    "public.transactions",
    "public.ledger_entries",
    "public.audit_logs",
    "public.recovery_records",
    "nexus_payment.payment_receipts"
)

foreach ($table in $tables) {

    $sql = @"
SELECT encode(
    sha256(
        convert_to(
            COALESCE(
                string_agg(row_text, chr(10)
                ORDER BY convert_to(row_text, 'UTF8')), ''
            ), 'UTF8'
        )
    ), 'hex'
)
FROM (
    SELECT to_jsonb(t)::text AS row_text
    FROM $table AS t
) AS rows;
"@

    $mainHash = docker exec nexus-final-postgres psql -X -qAt -v ON_ERROR_STOP=1 -U nexus_admin -d nexus_final_live -c "SET TIME ZONE 'UTC';" -c $sql

    if ($LASTEXITCODE -ne 0 -or $mainHash -notmatch '^[a-f0-9]{64}$') {
        throw "Main database validation failed: $table"
    }

    $sandboxHash = docker exec nexus-final-sandbox psql -X -qAt -v ON_ERROR_STOP=1 -U sandbox_admin -d $cloneDb -c "SET TIME ZONE 'UTC';" -c $sql

    if ($LASTEXITCODE -ne 0 -or $sandboxHash -notmatch '^[a-f0-9]{64}$') {
        throw "Sandbox validation failed: $table"
    }

    if ($mainHash -cne $sandboxHash) {
        throw "SECURITY ALERT: Data mismatch in $table"
    }

    Write-Host "$table : MATCH" -ForegroundColor Green
}

Write-Host "[10] All six tables passed integrity validation" -ForegroundColor Green

Write-Host "SANDBOX DATA INTEGRITY: PASSED" -ForegroundColor Green

Write-Host "Validated clone: $cloneDb"
# Return structured verification result
[PSCustomObject]@{
    CloneDb         = $cloneDb
    BackupSha256    = $dockerHash.ToLowerInvariant()
    BackupFile      = $backupFile
    IntegrityPassed = $true
}