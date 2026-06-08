FROM python:3.13-slim

# Non-root from the start (and the deployment enforces it via securityContext).
RUN useradd --create-home --uid 10001 vigil
WORKDIR /app

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY src/ src/
ENV PYTHONPATH=/app/src

USER 10001
EXPOSE 8000
CMD ["uvicorn", "vigil.app:app", "--host", "0.0.0.0", "--port", "8000"]
