$ErrorActionPreference='Stop'
Push-Location (Join-Path $PSScriptRoot '..')
try {
$sql=@"
SELECT json_build_object(
 'Transactions',count(*),'Completed',count(*) FILTER (WHERE status='COMPLETED'),
 'Failed',count(*) FILTER (WHERE status='FAILED'),'Uncertain',count(*) FILTER (WHERE status='UNCERTAIN'),
 'Processing',count(*) FILTER (WHERE status='PROCESSING'),
 'Detected incidents',(SELECT count(DISTINCT transaction_id) FROM public.audit_logs WHERE event_type='INCIDENT_DETECTED'),
 'Recorded attempts',(SELECT count(*) FROM recovery_records),
 'Applied',(SELECT count(*) FROM recovery_records WHERE status='APPLIED'),
 'Failed recoveries',(SELECT count(*) FROM recovery_records WHERE status='FAILED'),
 'Approval requests pending',(SELECT pending FROM nexus_security.dashboard_counts),
 'Decisions rejected',(SELECT rejected FROM nexus_security.dashboard_counts),
 'Mean approval-request to completion (s)',(SELECT round(mean_seconds,2) FROM nexus_security.dashboard_counts),
 'Applied among terminal attempts (%)',(SELECT round(100.0*count(*) FILTER (WHERE status='APPLIED')/nullif(count(*) FILTER(WHERE status IN ('APPLIED','FAILED')),0),1) FROM recovery_records),
 'Completed transfers with inconsistent ledger',(SELECT count(*) FROM transactions t WHERE status='COMPLETED' AND NOT (SELECT count(*)=2 AND count(*) FILTER(WHERE entry_type='DEBIT' AND account_id=t.sender_id AND amount=t.amount)=1 AND count(*) FILTER(WHERE entry_type='CREDIT' AND account_id=t.receiver_id AND amount=t.amount)=1 FROM ledger_entries WHERE transaction_id=t.transaction_id))
) FROM transactions;
"@
$raw = $sql | docker compose -p nexus-final exec -T postgres psql -XqAt -v ON_ERROR_STOP=1 -U nexus_observer -d nexus_final_live
if($LASTEXITCODE){throw 'Metrics query failed'}
$metrics=$raw | ConvertFrom-Json
$history=Get-Content -Raw data/historical-summary.json | ConvertFrom-Json
function Cards($o) { foreach ($p in $o.PSObject.Properties) {
$v=if($null -eq $p.Value){'—'}else{[Net.WebUtility]::HtmlEncode([string]$p.Value)}
'<article><strong>'+ $v +'</strong><span>'+[Net.WebUtility]::HtmlEncode($p.Name)+'</span></article>'
}}
$health=[ordered]@{}
foreach($item in @{Payment=18100;Ledger=18101;Recovery=18102}.GetEnumerator()){
 try{$null=Invoke-RestMethod "http://127.0.0.1:$($item.Value)/health" -TimeoutSec 3;$health[$item.Key]='Reachable'}catch{$health[$item.Key]='Unreachable'}
}
$html=@"
<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>NEXUS ZERO X | Recovery monitor</title>
<style>body{font:16px system-ui;background:#f3f5f3;color:#17342b;max-width:1100px;margin:auto;padding:3vw}section{display:grid;grid-template-columns:repeat(auto-fit,minmax(175px,1fr));gap:10px}article{background:white;border-top:3px solid #368166;padding:16px}strong,span{display:block}strong{font-size:1.7rem}h2{margin-top:2rem}</style>
<h1>NEXUS ZERO X</h1><p>Recovery monitor · $(Get-Date -Format 'u')</p><h2>Live synthetic transactions</h2><section>$(Cards $metrics)</section>
<h2>Service health</h2><section>$(Cards ([pscustomobject]$health))</section><h2>Historical PaySim transactions · $($history.transactions)</h2><section>$(Cards $history.status)</section><h2>Historical injected failures</h2><section>$(Cards $history.injected_failures)</section></html>
"@
$html | Set-Content -Encoding utf8 dashboard.html
}finally{Pop-Location}
