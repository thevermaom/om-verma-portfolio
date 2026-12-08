# Docker image for the PDF uploader (Flask + gunicorn + boto3).
#
# Build + push to ECR (repository made by terraform/eks-s3-upload):
#   see kubernates/pdf-uploader/README.md, step 2
FROM python:3.12-slim
WORKDIR /app

# libraries first (cached layer – only re-installed when requirements.txt changes)
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app.py .

# run as a normal user with a fixed UID (the pod's securityContext checks runAsNonRoot)
RUN useradd --uid 10001 --create-home appuser
USER 10001

EXPOSE 8000
# 2 workers; --timeout 60 gives big uploads time; logs to stdout (kubectl logs)
CMD ["gunicorn", "--workers", "2", "--timeout", "60", "--bind", "0.0.0.0:8000", "--access-logfile", "-", "app:app"]
