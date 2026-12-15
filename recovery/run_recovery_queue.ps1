param(
    [ValidateLength(1,2000)]
    [string]$Goal = 'Investigate the financial incident and request safe recovery only when supported by evidence and independent human approval.',
    [ValidateRange(10,1800)]
    [int]$WaitSeconds = 600
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
Push-Location $root
try {
    $sql = @'
SELECT t.transaction_id
FROM public.transactions t
LEFT JOIN nexus_security.recovery_requests r ON r.transaction_id=t.transaction_id
WHERE t.is_synthetic IS TRUE AND t.status='PROCESSING'
AND NOT EXISTS (SELECT 1 FROM nexus_security.parked_rejections p WHERE p.transaction_id=t.transaction_id)
ORDER BY CASE WHEN r.status='WAITING_FOR_APPROVAL' THEN 0 ELSE 1 END, t.created_at, t.transaction_id;
'@
    $ids = @($sql | docker exec -i nexus-final-postgres psql -X -qAt -v ON_ERROR_STOP=1 -U nexus_admin -d nexus_final_live)
    if ($LASTEXITCODE -ne 0) { throw 'Queue discovery failed' }
    if ($ids.Count -eq 0) { Write-Host 'NO QUEUED SYNTHETIC INCIDENTS'; return }
    Write-Host "QUEUED INCIDENTS: $($ids.Count)"
    foreach ($id in $ids) {
        if ($id -notmatch '^[A-Za-z0-9][A-Za-z0-9_.:-]{0,99}$') { throw 'Invalid queued identity' }
        Write-Host "PROCESSING QUEUED INCIDENT: $id"
        try {
            & "$PSScriptRoot\run_recovery_pipeline.ps1" -TransactionId $id -Goal $Goal -WaitSeconds $WaitSeconds -QueueMode
        } catch {
            Write-Warning "QUEUE PAUSED AT: $id. Verify committed state and service health before resuming."
            throw
        }
        $sql = @'
SELECT CASE WHEN EXISTS (SELECT 1 FROM nexus_security.parked_rejections WHERE transaction_id=:'tx') THEN 'REJECTED'
WHEN EXISTS (SELECT 1 FROM public.transactions t JOIN nexus_security.recovery_requests r ON r.transaction_id=t.transaction_id WHERE t.transaction_id=:'tx' AND t.status='COMPLETED' AND r.status='COMPLETED') THEN 'COMPLETED'
ELSE 'UNRESOLVED' END;
'@
        $state = $sql | docker exec -i nexus-final-postgres psql -X -qAt -v ON_ERROR_STOP=1 -v "tx=$id" -U nexus_admin -d nexus_final_live
        if ($LASTEXITCODE -ne 0) { throw 'Queue outcome verification failed' }
        Write-Host "QUEUE OUTCOME: $id $state"
        if ($state -notin @('REJECTED','COMPLETED')) {
            Write-Warning 'Queue paused: unresolved incident requires review or approval. No automatic retry.'
            return
        }
    }
    $left = docker exec nexus-final-postgres psql -X -qAt -v ON_ERROR_STOP=1 -U nexus_admin -d nexus_final_live -c "SELECT count(*) FROM public.transactions t WHERE t.status IN ('PROCESSING','UNCERTAIN') AND NOT EXISTS (SELECT 1 FROM nexus_security.parked_rejections p WHERE p.transaction_id=t.transaction_id);"
    if ($LASTEXITCODE -ne 0 -or $left -ne '0') { throw 'Queue finished its snapshot but unresolved incidents remain' }
    $health = Invoke-RestMethod 'http://127.0.0.1:18100/db-health' -TimeoutSec 15
    if ($health.database -ne 'connected') { throw 'Queue finished but payment health is not verified' }
    Write-Host 'SERIAL RECOVERY QUEUE COMPLETED; PAYMENT AVAILABLE' -ForegroundColor Green
} finally { Pop-Location }
