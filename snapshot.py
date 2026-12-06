"""Запуск из чистой копии. Требуются Python 3 и Docker Compose v2."""
import os
from pathlib import Path
import secrets
import subprocess
import tempfile
import time
import urllib.request

root = Path(__file__).resolve().parent
os.chdir(root)
state = root / ".snapshot"
state.mkdir(mode=0o700, exist_ok=True)
env_file = state / "runtime.env"
keys = ("SECRET_KEY", "NATS_TOKEN", "OIDC_CLIENT_SECRET", "ANALYST_PASSWORD", "RESIDENT_PASSWORD")
if not env_file.exists():
    with tempfile.NamedTemporaryFile(mode="w", dir=state, delete=False, encoding="ascii") as tmp:
        for key in keys:
            tmp.write(f"{key}={secrets.token_urlsafe(36)}\n")
    try:
        try:
            os.link(tmp.name, env_file)
        except FileExistsError:
            pass
    finally:
        os.unlink(tmp.name)
settings = dict(line.split("=", 1) for line in env_file.read_text().splitlines() if line)
if any(not settings.get(key) for key in keys):
    raise SystemExit("Повреждён файл .snapshot/runtime.env. Восстановите его для существующего тома.")
cmd = ["docker", "compose", "-p", "soc-snapshot", "--env-file", str(env_file), "-f", "snapshot/compose.yaml"]
print("docker compose up --build -d --wait", flush=True)
subprocess.run(cmd + ["up", "--build", "-d", "--wait", "--wait-timeout", "240"],
               check=True, env={**os.environ, **settings})
for host, path in [("auth.city.localhost", "/realms/city/.well-known/openid-configuration"),
                   ("soc.city.localhost", "/health")]:
    req = urllib.request.Request("http://127.0.0.1:8080" + path, headers={"Host": host+":8080"})
    for _ in range(120):
        try:
            with urllib.request.urlopen(req, timeout=3) as response:
                if response.status == 200:
                    print(f"{host}{path} -> HTTP 200")
                    break
        except OSError:
            time.sleep(1)
    else:
        raise SystemExit("Сервис не ответил: "+host)
print("SOC: http://soc.city.localhost:8080/ | учётные записи analyst и resident; пароли в .snapshot/runtime.env")
