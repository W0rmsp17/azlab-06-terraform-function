import json
import os
from datetime import datetime, timedelta, timezone

import azure.functions as func
from azure.identity import DefaultAzureCredential
from azure.storage.blob import BlobServiceClient, BlobSasPermissions, generate_blob_sas

app = func.FunctionApp(http_auth_level=func.AuthLevel.FUNCTION)


@app.route(route="get-download-link", methods=["GET"])
def get_download_link(req: func.HttpRequest) -> func.HttpResponse:
    # Which file the caller wants, e.g. ?file=report.pdf
    blob_name = req.params.get("file")
    if not blob_name:
        return func.HttpResponse("Add ?file=<blob name> to the URL.", status_code=400)

    account_url = os.environ["FILES_ACCOUNT_URL"]  # https://<account>.blob.core.windows.net
    container = os.environ["FILES_CONTAINER"]

    # Sign in to Storage as the Function App's managed identity. No account keys.
    service = BlobServiceClient(account_url, credential=DefaultAzureCredential())

    now = datetime.now(timezone.utc)
    start = now - timedelta(minutes=5)   # small allowance for clock skew
    expiry = now + timedelta(minutes=15)

    try:
        # Step 1: ask Storage for a temporary signing key, as the identity.
        delegation_key = service.get_user_delegation_key(start, expiry)

        # Step 2: sign a read-only permission slip for one blob with that key.
        sas = generate_blob_sas(
            account_name=service.account_name,
            container_name=container,
            blob_name=blob_name,
            user_delegation_key=delegation_key,
            permission=BlobSasPermissions(read=True),
            start=start,
            expiry=expiry,
        )
    except Exception as e:
        return func.HttpResponse(f"Could not create link: {e}", status_code=500)

    # Step 3: hand back the link. The function never touches the file itself.
    body = {
        "url": f"{account_url}/{container}/{blob_name}?{sas}",
        "expires": expiry.isoformat(),
    }
    return func.HttpResponse(json.dumps(body), mimetype="application/json")
