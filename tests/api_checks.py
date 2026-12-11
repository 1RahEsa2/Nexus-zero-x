"""Smoke and concurrency checks against the localhost-only final Compose deployment."""
import json
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[1]
keys = dict(line.split("=",1) for line in (ROOT / ".env").read_text().splitlines() if "=" in line)

def call(port, path, body=None, key=None):
    headers = {"Content-Type": "application/json"}
    if key:
        headers["X-API-Key"] = keys[key]
    request = Request(f"http://127.0.0.1:{port}{path}", data=json.dumps(body).encode() if body else None, headers=headers)
    try:
        with urlopen(request, timeout=10) as response:
            return response.status, json.load(response)
    except HTTPError as error:
        return error.code, json.load(error)

def main():
    for port in (18100,18101,18102):
        assert call(port,"/health")[0] == 200
    print("PASS three HTTP liveness checks")
    tx = "race-" + uuid.uuid4().hex
    body = {"sender":"DEMO-A","receiver":"DEMO-B","amount":"0.01","tx_id":tx}
    with ThreadPoolExecutor(max_workers=6) as pool:
        codes = sorted(pool.map(lambda _:call(18100,"/transfer",body)[0],range(6)))
    assert codes == [200,409,409,409,409,409], codes
    print("PASS concurrent duplicate submissions",codes)
    assert call(18101,"/ledger/"+tx)[0] == 401
    code, ledger = call(18101,"/ledger/"+tx,key="FINAL_LEDGER_KEY")
    assert code == 200 and ledger["ledger_matches"] and len(ledger["ledger_entries"]) == 2
    print("PASS ledger authentication and exact debit/credit pair")
    assert call(18100,"/transfer",dict(body,amount="-1"))[0]==422
    assert call(18100,"/transfer",dict(body,receiver="DEMO-A"))[0]==400
    assert call(18102,"/recovery/execute",{"approval_id":999999})[0]==401
    assert call(18102,"/recovery/execute",{"approval_id":999999},"FINAL_RECOVERY_KEY")[0]==409
    print("PASS invalid amounts, self-transfer, unauthorized recovery, nonexistent approval")

if __name__ == "__main__":
    main()
