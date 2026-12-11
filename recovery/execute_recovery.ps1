
param(
    [Parameter(Mandatory=$true)]
    [long]$ApprovalId
)

$ErrorActionPreference = "Stop"

if ($ApprovalId -le 0) {
    throw "Invalid approval ID"
}

$projectRoot = Split-Path $PSScriptRoot -Parent

Push-Location $projectRoot

try {

    # 1. Verify service isolation

    Write-Host "[1] Checking service isolation..."

    $serviceState = docker inspect `
        --format '{{.State.Status}}' nexus-final-payment

    if ($LASTEXITCODE -ne 0 -or
        $serviceState -cne "exited") {

        throw "Recovery blocked: Service not isolated"
    }

    # 2. Execute secure recovery

    Write-Host "[2] Executing verified recovery..."

    $sql = "SELECT nexus_security.execute_verified_recovery($ApprovalId);"

    $result = @(
        docker compose -p nexus-final run --rm -T --no-deps `
            recovery-worker psql `
            -X -qAt -w `
            -v ON_ERROR_STOP=1 `
            -h postgres `
            -U nexus_recovery_worker `
            -d nexus_final_live `
            -c $sql
    )

    if ($LASTEXITCODE -ne 0) {
        throw "Secure recovery failed"
    }

    # 3. Verify recovery result

    if ($result.Count -ne 1 -or
        $result[0] -cne "RECOVERY VERIFIED SUCCESSFULLY") {

        throw "Recovery verification failed"
    }

    Write-Host $result[0] -ForegroundColor Green

    # 4. Restore payment service

    Write-Host "[3] Restoring payment service..."

    $restoration = & "$PSScriptRoot\restore_service.ps1" `
        -ApprovalId $ApprovalId

    if ($restoration.RestorationPassed -ne $true) {
        throw "Recovery committed but service restoration failed"
    }

    # 5. Return final result

    Write-Host "RECOVERY PIPELINE COMPLETED" `
        -ForegroundColor Green

    [PSCustomObject]@{
        ApprovalId = $ApprovalId
        RecoveryStatus = "COMPLETED"
        VerificationStatus = "PASSED"
        ServiceStatus = "RESTORED"
        PipelinePassed = $true
    }

}
finally {
    Pop-Location
}
