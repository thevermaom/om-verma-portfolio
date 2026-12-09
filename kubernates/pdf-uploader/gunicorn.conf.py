# gunicorn settings (read automatically: gunicorn loads ./gunicorn.conf.py from the working directory /app).
#
# Why a config file: Prometheus metrics with 2 worker processes.
#   Each worker counts its own uploads and writes the numbers to files in PROMETHEUS_MULTIPROC_DIR (Dockerfile ENV).
#   GET /metrics (app.py) reads ALL those files and adds them up, so whichever worker answers, the totals are right.
#   The folder must be EMPTY when gunicorn starts (old files = old numbers) → on_starting below.
import os
import shutil

from prometheus_client import multiprocess

bind = "0.0.0.0:8000"
workers = 2
timeout = 60              # time for big uploads
accesslog = "-"           # access log to stdout → kubectl logs → Alloy → Loki


def on_starting(server):
    """Runs once in the gunicorn master, before any worker starts: start with an empty metrics folder."""
    path = os.environ["PROMETHEUS_MULTIPROC_DIR"]
    shutil.rmtree(path, ignore_errors=True)
    os.makedirs(path, exist_ok=True)


def child_exit(server, worker):
    """A worker stopped (restart / crash): its "live" gauges (pdf_uploader_s3_check_ok) must not count any more."""
    multiprocess.mark_process_dead(worker.pid)
