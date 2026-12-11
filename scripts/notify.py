"""Send an explicitly requested synthetic event to an operator-configured n8n webhook."""
import argparse
import json
import os
import urllib.request
from urllib.parse import urlsplit

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("event", choices=["incident.detected", "recovery.verified"])
    parser.add_argument("transaction_id")
    parser.add_argument("--send", action="store_true")
    args = parser.parse_args()
    data = json.dumps({"event": args.event, "transaction_id": args.transaction_id}).encode()
    if not args.send:
        print(data.decode())
        return
    url = os.environ["N8N_WEBHOOK_URL"]
    target = urlsplit(url)
    if target.scheme != "https" or not target.path.endswith("/nexus-failure") or target.username:
        raise SystemExit("Expected an HTTPS nexus-failure webhook")
    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *args):
            return None
    request = urllib.request.Request(url, data=data, headers={
        "Content-Type":"application/json", "X-Nexus-Token":os.environ["NEXUS_WEBHOOK_TOKEN"]})
    with urllib.request.build_opener(NoRedirect).open(request, timeout=5) as response:
        print(response.status)

if __name__ == "__main__":
    main()
