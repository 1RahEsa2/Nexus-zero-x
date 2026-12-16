$ErrorActionPreference = 'Stop'
$path = Join-Path $PSScriptRoot '../.env'
if (Test-Path -LiteralPath $path) {throw 'Existing environment preserved'}
$lines = foreach ($key in 'ADMIN','SANDBOX','PAYMENT','OBSERVER','AGENT','WORKER','LEDGER_KEY','RECOVERY_KEY','RECOVERY_REQUEST_KEY') {
    $bytes = New-Object byte[] 32
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try {$rng.GetBytes($bytes)} finally {$rng.Dispose()}
    'FINAL_' + $key + '=' + [BitConverter]::ToString($bytes).Replace('-','').ToLowerInvariant()
}
[IO.File]::WriteAllLines($path, [string[]]$lines)
