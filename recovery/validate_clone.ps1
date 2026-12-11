param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^sandbox_clone_(test_)?[0-9]{8}_[0-9]{6}_[0-9]{3}$')]
    [string]$cloneDb
)

$ErrorActionPreference = "Stop"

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

