# Docker image for the Student Records app (Python + Flask + gunicorn).
#
# Laptop: docker build -t student-app:1.0 .       (then: kind load docker-image student-app:1.0 --name learn)
# AWS:    built + pushed to ECR automatically by .github/workflows/student-app-ci.yml (tag = commit id)
#
# Start from official Python 3.12, "slim" = smaller Debian image without extra tools.
FROM python:3.12-slim
# All following commands run in /app (created automatically).
WORKDIR /app

# 1) install libraries
#    requirements.txt is copied ALONE first: Docker caches this layer, so libraries are only
#    re-installed when requirements.txt changes – not on every code change (faster builds).
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# 2) copy the app
COPY app.py .
COPY templates/ templates/
COPY static/ static/

# run as a normal user, not root
# (if someone breaks into the app, they are not root inside the container)
RUN useradd --create-home appuser
USER appuser

# the app listens on 8000 (Service targetPort 8000, readinessProbe port 8000)
EXPOSE 8000
# --preload: create the table once before starting 2 workers
# gunicorn = production web server for Python; 2 workers = 2 processes answering requests in parallel
# --bind 0.0.0.0:8000 = listen on all network interfaces; --access-logfile - = log every request to stdout (kubectl logs)
CMD ["gunicorn", "--preload", "--workers", "2", "--bind", "0.0.0.0:8000", "--access-logfile", "-", "app:app"]
