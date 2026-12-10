"""
PDF uploader – a small Flask app that uploads PDF files to an S3 bucket.

How does it get AWS permission WITHOUT any keys?  IRSA (IAM Roles for Service Accounts):
  1. Terraform (terraform/eks-s3-upload) made IAM role "om-eks-pdf-uploader". Its trust policy says:
     "only the Kubernetes ServiceAccount dev/pdf-uploader of cluster om-eks may become me".
  2. The Helm chart (kubernates/helm/pdf-uploader) makes that ServiceAccount with the annotation
     eks.amazonaws.com/role-arn: <role ARN>, and the Deployment runs the pods as that ServiceAccount.
  3. EKS then puts two env variables + a signed token file into every pod:
       AWS_ROLE_ARN=arn:aws:iam::...:role/om-eks-pdf-uploader
       AWS_WEB_IDENTITY_TOKEN_FILE=/var/run/secrets/eks.amazonaws.com/serviceaccount/token
  4. boto3 sees them and calls sts:AssumeRoleWithWebIdentity BY ITSELF → temporary keys (~1 h, auto-renewed).
So the code below just says boto3.client("s3") – no access key anywhere.

Endpoints:
  GET  /            web page: upload form + list of uploaded PDFs
  POST /upload      upload a PDF (form field "file")   curl -F "file=@test.pdf" http://<alb>/upload
  POST /simulate    the app MAKES a small PDF itself and uploads it (no file needed)  curl -X POST http://<alb>/simulate
  GET  /files       JSON list of the uploaded PDFs
  GET  /download    ?key=uploads/... → redirect to a presigned S3 link (valid 5 min)
  POST /delete      form/query field "key" = uploads/... → deletes the PDF from S3 (permanent: no versioning)
  GET  /whoami      which AWS identity the pod has (proves IRSA works: shows the assumed role)
  GET  /healthz     200 OK – for the Kubernetes probe and the ALB health check (does NOT call AWS)
  GET  /metrics     Prometheus metrics (scraped by Alloy → Grafana Cloud Prometheus, kubernates/logging/)

Every upload and delete leaves TWO traces in Grafana Cloud:
  metrics  pdf_uploads_total{source,result} · pdf_upload_size_bytes · pdf_upload_duration_seconds  → Prometheus
           pdf_deletes_total{result}
  log line "uploaded s3://<bucket>/<key> (<n> bytes, <source>)"                                    → Loki
           "deleted s3://<bucket>/<key> (<n> bytes)"
"""

import datetime
import json
import logging
import os
import re
import threading
import time
import urllib.request
import uuid

import boto3
from botocore.exceptions import BotoCoreError, ClientError
from flask import Flask, Response, jsonify, redirect, render_template_string, request, url_for
from prometheus_client import CONTENT_TYPE_LATEST, CollectorRegistry, Counter, Gauge, Histogram, generate_latest
from prometheus_client import multiprocess

# ---------- settings (env variables set by the Helm chart, values.yaml → deployment.yaml) ----------
BUCKET = os.environ["S3_BUCKET"]                        # e.g. omverma-pdf-uploads-430013478045 (required)
PREFIX = os.environ.get("S3_PREFIX", "uploads/")        # the IAM policy only allows this "folder"
REGION = os.environ.get("AWS_REGION", "ap-south-1")
MAX_MB = int(os.environ.get("MAX_UPLOAD_MB", "10"))     # bigger files → 413 error
SLACK_WEBHOOK_URL = os.environ.get("SLACK_WEBHOOK_URL", "")   # from Secret pdf-uploader-slack; empty → no Slack messages

# one line per event on stderr → kubectl logs → Alloy → Loki → Grafana (kubernates/logging/)
# pid = which gunicorn worker wrote the line (2 workers → the startup check below appears twice)
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s [pid %(process)d] %(message)s")
log = logging.getLogger("pdf-uploader")

app = Flask(__name__)
app.config["MAX_CONTENT_LENGTH"] = MAX_MB * 1024 * 1024  # Flask rejects bigger requests itself

# One client per process. Credentials come from the IRSA token (see the top of this file).
s3 = boto3.client("s3", region_name=REGION)
sts = boto3.client("sts", region_name=REGION)

SELFCHECK_DIR = f"{PREFIX}_selfcheck/"   # marker objects of the startup check (hidden from the file list)

# ---------- Prometheus metrics ----------
# gunicorn runs 2 worker PROCESSES; each counts its own uploads. With PROMETHEUS_MULTIPROC_DIR set (Dockerfile)
# every worker writes its numbers to files there, and /metrics adds them up → one correct total per pod.
UPLOADS = Counter("pdf_uploads_total", "PDF upload attempts",
                  ["source", "result"])   # source: upload|simulate · result: ok|no_file|not_pdf|too_large|s3_error
UPLOAD_BYTES = Histogram("pdf_upload_size_bytes", "Size of PDFs stored in S3", ["source"],
                         buckets=(1_000, 10_000, 100_000, 500_000, 1_000_000, 2_000_000, 5_000_000, 10_000_000))
UPLOAD_SECONDS = Histogram("pdf_upload_duration_seconds", "Time of the S3 PutObject call", ["source"],
                           buckets=(0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10))
S3_CHECK_OK = Gauge("pdf_uploader_s3_check_ok", "1 = the startup S3 self-check passed, 0 = it failed",
                    multiprocess_mode="livemin")   # 0 if ANY live worker failed its check
DELETES = Counter("pdf_deletes_total", "PDF delete attempts",
                  ["result"])             # ok | not_found | bad_key | s3_error
for _src in ("upload", "simulate"):                # start every series at 0, so increase() sees the first event
    for _res in ("ok", "no_file", "not_pdf", "too_large", "s3_error"):
        UPLOADS.labels(_src, _res)
for _res in ("ok", "not_found", "bad_key", "s3_error"):
    DELETES.labels(_res)


def s3_self_check() -> None:
    """At startup, prove in the LOGS that this pod can use the bucket – before any user uploads.

    Does the same 3 things the app needs, with the IRSA role (no keys):
      list uploads/  (s3:ListBucket)  ·  put a marker  (s3:PutObject)  ·  head it  (s3:GetObject)
    Log lines to look for (kubectl logs, or Grafana → "S3 access check"):
      INFO  S3 access check OK: identity=arn:aws:sts::…:assumed-role/om-eks-pdf-uploader-dev/… …
      ERROR S3 access check FAILED at <step>: … AccessDenied …
    A failure does NOT stop the app (S3 may come back); /whoami and the upload errors tell the rest.
    """
    step = "sts:GetCallerIdentity"
    try:
        arn = sts.get_caller_identity()["Arn"]
        step = "s3:ListBucket"
        s3.list_objects_v2(Bucket=BUCKET, Prefix=PREFIX, MaxKeys=1)
        step = "s3:PutObject"
        key = f"{SELFCHECK_DIR}{os.environ.get('HOSTNAME', 'local')}.txt"   # one marker per pod, overwritten
        now = datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")
        s3.put_object(Bucket=BUCKET, Key=key, Body=f"self-check {now}\n".encode(), ContentType="text/plain")
        step = "s3:GetObject (head)"
        head = s3.head_object(Bucket=BUCKET, Key=key)
        log.info("S3 access check OK: identity=%s bucket=%s list=ok put=ok head=ok key=%s sse=%s",
                 arn, BUCKET, key, head.get("ServerSideEncryption"))
        S3_CHECK_OK.set(1)
    except (ClientError, BotoCoreError) as e:
        log.error("S3 access check FAILED at %s: bucket=%s role=%s error=%s",
                  step, BUCKET, os.environ.get("AWS_ROLE_ARN"), e)
        S3_CHECK_OK.set(0)


s3_self_check()   # runs once per gunicorn worker when it loads app.py


def _post_slack(text: str) -> None:
    try:
        req = urllib.request.Request(SLACK_WEBHOOK_URL, data=json.dumps({"text": text}).encode(),
                                     headers={"Content-Type": "application/json"})
        urllib.request.urlopen(req, timeout=5).read()
    except Exception as e:                                # Slack down must never break an upload/delete
        log.warning("slack notify failed: %s", e)


def notify_slack(text: str) -> None:
    """Send one message to the Slack incoming webhook, in the background (the user does not wait for Slack)."""
    if SLACK_WEBHOOK_URL:
        threading.Thread(target=_post_slack, args=(text,), daemon=True).start()


def safe_name(name: str) -> str:
    """Keep only harmless characters of the original file name (no paths, no spaces)."""
    name = os.path.basename(name or "file.pdf")
    name = re.sub(r"[^A-Za-z0-9._-]", "_", name)[:100]
    return name if name.lower().endswith(".pdf") else name + ".pdf"


def put_pdf(data: bytes, filename: str, source: str) -> dict:
    """Upload PDF bytes to s3://BUCKET/uploads/YYYY/MM/DD/<uuid>-<name>.pdf and return the details."""
    now = datetime.datetime.now(datetime.timezone.utc)
    key = f"{PREFIX}{now:%Y/%m/%d}/{uuid.uuid4().hex[:8]}-{safe_name(filename)}"
    start = time.perf_counter()
    try:
        s3.put_object(
            Bucket=BUCKET,
            Key=key,
            Body=data,
            ContentType="application/pdf",
            Metadata={"source": source, "original-name": safe_name(filename)},  # shown in the S3 console
        )
    except (ClientError, BotoCoreError):
        UPLOADS.labels(source, "s3_error").inc()   # the error handler at the bottom logs it and answers 502
        raise
    UPLOAD_SECONDS.labels(source).observe(time.perf_counter() - start)
    UPLOAD_BYTES.labels(source).observe(len(data))
    UPLOADS.labels(source, "ok").inc()
    # ⚠️ the Grafana dashboards parse this exact text – change them too if you change it
    log.info("uploaded s3://%s/%s (%d bytes, %s)", BUCKET, key, len(data), source)
    notify_slack(f":arrow_up: PDF uploaded: `s3://{BUCKET}/{key}` ({len(data)} bytes, {source})")
    return {"bucket": BUCKET, "key": key, "size_bytes": len(data), "uri": f"s3://{BUCKET}/{key}"}


def make_sample_pdf(text: str) -> bytes:
    """Build a tiny valid one-page PDF by hand (no extra library needed)."""
    text = text.replace("\\", "").replace("(", "").replace(")", "")[:80]
    stream = f"BT /F1 18 Tf 72 720 Td ({text}) Tj ET".encode()
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] "
        b"/Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>",
        b"<< /Length " + str(len(stream)).encode() + b" >>\nstream\n" + stream + b"\nendstream",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ]
    out = b"%PDF-1.4\n"
    offsets = []
    for i, body in enumerate(objects, start=1):
        offsets.append(len(out))
        out += f"{i} 0 obj\n".encode() + body + b"\nendobj\n"
    xref = len(out)
    out += f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode()
    out += b"".join(f"{o:010d} 00000 n \n".encode() for o in offsets)
    out += f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode()
    return out


def wants_html() -> bool:
    """Browser form → show the web page again. curl / scripts → JSON."""
    return request.accept_mimetypes.best == "text/html"


def list_pdfs(limit: int = 50) -> list:
    resp = s3.list_objects_v2(Bucket=BUCKET, Prefix=PREFIX, MaxKeys=1000)
    items = [o for o in resp.get("Contents", []) if not o["Key"].startswith(SELFCHECK_DIR)]
    items = sorted(items, key=lambda o: o["LastModified"], reverse=True)[:limit]
    return [
        {"key": o["Key"], "size_bytes": o["Size"], "last_modified": o["LastModified"].isoformat()}
        for o in items
    ]


# ---------- routes ----------
@app.get("/healthz")
def healthz():
    return "ok", 200


@app.get("/metrics")
def metrics():
    """The numbers of ALL gunicorn workers of this pod, summed (multiprocess mode, see the metrics above)."""
    registry = CollectorRegistry()
    multiprocess.MultiProcessCollector(registry)
    return Response(generate_latest(registry), mimetype=CONTENT_TYPE_LATEST)


@app.get("/whoami")
def whoami():
    ident = sts.get_caller_identity()
    return jsonify(
        account=ident["Account"],
        arn=ident["Arn"],                                # …:assumed-role/om-eks-pdf-uploader/botocore-session-…
        role_from_env=os.environ.get("AWS_ROLE_ARN"),     # injected by EKS because of the ServiceAccount annotation
        bucket=BUCKET,
    )


@app.post("/upload")
def upload():
    f = request.files.get("file")
    if f is None or f.filename == "":
        UPLOADS.labels("upload", "no_file").inc()
        return jsonify(error="send a PDF in the form field 'file'"), 400
    data = f.read()
    if not data.startswith(b"%PDF-"):                     # check the content, not just the name
        UPLOADS.labels("upload", "not_pdf").inc()
        log.warning("rejected upload %s: not a PDF", safe_name(f.filename))
        return jsonify(error="not a PDF (file must start with %PDF-)"), 415
    result = put_pdf(data, f.filename, source="upload")
    if wants_html():
        return redirect(url_for("index", uploaded=result["key"]))
    return jsonify(result), 201


@app.post("/simulate")
def simulate():
    """Simulate a user upload: generate a PDF in memory and send it to S3."""
    count = max(1, min(int(request.args.get("count", 1)), 20))
    now = datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")
    results = [
        put_pdf(make_sample_pdf(f"Simulated upload {i + 1}/{count} at {now}"),
                f"simulated-{i + 1}.pdf", source="simulate")
        for i in range(count)
    ]
    if wants_html():
        return redirect(url_for("index", uploaded=results[-1]["key"]))
    return jsonify(uploaded=results), 201


@app.get("/files")
def files():
    return jsonify(bucket=BUCKET, prefix=PREFIX, files=list_pdfs())


@app.get("/download")
def download():
    key = request.args.get("key", "")
    if not key.startswith(PREFIX):
        return jsonify(error=f"key must start with {PREFIX}"), 400
    url = s3.generate_presigned_url("get_object", Params={"Bucket": BUCKET, "Key": key}, ExpiresIn=300)
    return redirect(url)


@app.post("/delete")
def delete():
    """Delete one PDF. head_object first: S3's delete answers 204 even for a missing key, so we check it exists."""
    key = request.values.get("key", "")
    if not key.startswith(PREFIX) or key.startswith(SELFCHECK_DIR) or ".." in key:
        DELETES.labels("bad_key").inc()
        return jsonify(error=f"key must be a file under {PREFIX}"), 400
    try:
        size = s3.head_object(Bucket=BUCKET, Key=key)["ContentLength"]
    except ClientError as e:
        if e.response.get("Error", {}).get("Code") in ("404", "NoSuchKey", "NotFound"):
            DELETES.labels("not_found").inc()
            log.warning("delete: s3://%s/%s not found", BUCKET, key)
            return jsonify(error="no such file", key=key), 404
        DELETES.labels("s3_error").inc()
        raise                                             # → aws_error below: log + 502
    try:
        s3.delete_object(Bucket=BUCKET, Key=key)
    except (ClientError, BotoCoreError):
        DELETES.labels("s3_error").inc()
        raise
    DELETES.labels("ok").inc()
    # ⚠️ the Grafana Cloud dashboard parses this exact text
    log.info("deleted s3://%s/%s (%d bytes)", BUCKET, key, size)
    notify_slack(f":wastebasket: PDF deleted: `s3://{BUCKET}/{key}` ({size} bytes)")
    if wants_html():
        return redirect(url_for("index", deleted=key))
    return jsonify(deleted=key, bucket=BUCKET, size_bytes=size), 200


@app.errorhandler(413)
def too_big(_):
    if request.path == "/upload":
        UPLOADS.labels("upload", "too_large").inc()
        log.warning("rejected upload: larger than %d MB", MAX_MB)
    return jsonify(error=f"file larger than {MAX_MB} MB"), 413


@app.errorhandler(ClientError)
@app.errorhandler(BotoCoreError)
def aws_error(e):
    log.exception("AWS call failed")
    return jsonify(error="AWS call failed", detail=str(e)), 502


PAGE = """<!doctype html>
<html><head><meta charset="utf-8"><title>PDF uploader</title>
<style>
 body{font-family:system-ui,sans-serif;max-width:860px;margin:40px auto;padding:0 16px;color:#222}
 form{margin:12px 0;padding:16px;border:1px solid #ddd;border-radius:8px}
 table{border-collapse:collapse;width:100%} td,th{padding:6px 8px;border-bottom:1px solid #eee;text-align:left;font-size:14px}
 .ok{background:#e8f6ec;padding:8px 12px;border-radius:6px} code{background:#f3f3f3;padding:1px 4px;border-radius:4px}
 .del{background:#fdecea} td form{margin:0;padding:0;border:0} .delbtn{color:#b42318;background:none;border:1px solid #f1b8b2;border-radius:4px;cursor:pointer}
</style></head><body>
<h1>PDF uploader → S3</h1>
<p>Bucket <code>{{ bucket }}</code> · pod <code>{{ pod }}</code> · access through IAM role <code>{{ role }}</code></p>
{% if uploaded %}<p class="ok">Uploaded <code>{{ uploaded }}</code></p>{% endif %}
{% if deleted %}<p class="ok del">Deleted <code>{{ deleted }}</code></p>{% endif %}
<form action="/upload" method="post" enctype="multipart/form-data">
  <b>Upload a PDF</b> (max {{ max_mb }} MB)<br><br>
  <input type="file" name="file" accept="application/pdf" required> <button>Upload</button>
</form>
<form action="/simulate" method="post"><b>Simulate</b>: the app makes a sample PDF and uploads it
  <button>Simulate upload</button></form>
<h2>Latest uploads</h2>
<table><tr><th>Key</th><th>Size</th><th>Uploaded (UTC)</th><th></th></tr>
{% for f in files %}<tr><td><a href="/download?key={{ f.key|urlencode }}">{{ f.key }}</a></td>
<td>{{ f.size_bytes }} B</td><td>{{ f.last_modified[:19] }}</td>
<td><form action="/delete" method="post" onsubmit="return confirm('Delete this PDF from S3 for good?')">
<input type="hidden" name="key" value="{{ f.key }}"><button class="delbtn">Delete</button></form></td></tr>
{% else %}<tr><td colspan="4">No PDFs yet</td></tr>{% endfor %}
</table></body></html>"""


@app.get("/")
def index():
    return render_template_string(
        PAGE,
        bucket=BUCKET,
        pod=os.environ.get("HOSTNAME", "?"),
        role=(os.environ.get("AWS_ROLE_ARN") or "none (no IRSA!)").split("/")[-1],
        uploaded=request.args.get("uploaded"),
        deleted=request.args.get("deleted"),
        files=list_pdfs(),
        max_mb=MAX_MB,
    )
