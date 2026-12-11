$ErrorActionPreference='Stop'
Push-Location (Join-Path $PSScriptRoot '..')
try {
$id='demo-'+[guid]::NewGuid().ToString('N')
$body=@{sender='DEMO-A';receiver='DEMO-B';amount='1.25';tx_id=$id} | ConvertTo-Json
$response=Invoke-RestMethod http://127.0.0.1:18100/transfer -Method Post -ContentType application/json -Body $body
if($response.status -ne 'COMPLETED'){throw 'Transfer failed'}
# Model loss of the terminal status write after both financial postings committed.
$sql=@"
BEGIN;
UPDATE transactions SET status='PROCESSING',payment_service_status='SUCCEEDED',ledger_service_status='POSTED',failure_injected=true WHERE transaction_id=:'tx' AND status='COMPLETED';
INSERT INTO audit_logs(transaction_id,service_name,event_type,severity,actor,message)
SELECT transaction_id,'monitor','INCIDENT_DETECTED','WARNING','synthetic-demo','Final status missing after both postings' FROM transactions WHERE transaction_id=:'tx' AND status='PROCESSING' AND (SELECT count(*) FROM ledger_entries WHERE transaction_id=:'tx')=2;
COMMIT;
"@
$sql | docker compose -p nexus-final exec -T postgres psql -v ON_ERROR_STOP=1 -v "tx=$id" -U nexus_admin -d nexus_final_live
if($LASTEXITCODE){throw 'Incident simulation failed'}
& ./recovery/prepare_recovery.ps1 -TransactionId $id
}finally{Pop-Location}
