# Docker image for the PDF uploader (Flask + gunicorn + boto3 + prometheus_client).
#
# Build + push to ECR (repository made by terraform/eks-s3-upload):
#   see kubernates/pdf-uploader/README.md, step 2
FROM python:3.12-slim
WORKDIR /app

# libraries first (cached layer – only re-installed when requirements.txt changes)
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app.py gunicorn.conf.py ./

# run as a normal user with a fixed UID (the pod's securityContext checks runAsNonRoot)
RUN useradd --uid 10001 --create-home appuser
USER 10001

# where the 2 gunicorn workers write their metric files (emptied at start by gunicorn.conf.py; /tmp is writable)
ENV PROMETHEUS_MULTIPROC_DIR=/tmp/prometheus

EXPOSE 8000
# 2 workers, port 8000, 60 s timeout, access log to stdout: all in gunicorn.conf.py
CMD ["gunicorn", "app:app"]
