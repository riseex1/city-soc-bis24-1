# Район «Городской SOC». Образ собирается командой: docker compose up --build -d
FROM python:3.12.16-slim@sha256:5b5fe805d367f8f5a359ded6ab2652b7f9a206453ee6ee789c0045ba6ec15016

# Непривилегированный пользователь (урок ЛР0): процесс в контейнере — не root
RUN groupadd --gid 10001 appuser && useradd --gid 10001 --uid 10001 --create-home --shell /usr/sbin/nologin appuser

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY citykit ./citykit
COPY app ./app
COPY --chmod=0555 start.sh /usr/local/bin/start-soc
RUN install -d -m 0700 -o appuser -g appuser /data

USER 10001:10001
ENV DATA_DIR=/data PYTHONUNBUFFERED=1
EXPOSE 8000
HEALTHCHECK --interval=15s --timeout=3s \
  CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/health', timeout=2)"
# Один процесс и 4 потока: подключение к Транспорту одно на район.
ENTRYPOINT ["/usr/local/bin/start-soc"]
CMD ["gunicorn", "--workers", "1", "--threads", "4", "--bind", "0.0.0.0:8000", "app:create_app()"]
