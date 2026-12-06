import os, html
from pathlib import Path
from playwright.sync_api import sync_playwright
env = dict(line.split("=", 1) for line in Path(".snapshot/runtime.env").read_text().splitlines())
out = Path(os.environ["OUT"])
base = "http://soc.city.localhost:8080"
with sync_playwright() as pw:
    chrome = pw.chromium.launch(channel="chrome", args=["--no-sandbox"])
    for user, path in [("resident","/reports"),("analyst","/panel")]:
        ctx = chrome.new_context(viewport={"width":1440,"height":920})
        page = ctx.new_page()
        page.goto(base+path)
        page.locator("#username").fill(user)
        page.locator("#password").fill(env[user.upper()+"_PASSWORD"])
        page.locator("#kc-login").click()
        page.wait_for_url(base+path,timeout=30000)
        assert page.reload().status == 200
        print("OIDC", user, path, "HTTP 200")
        if user == "resident":
            page.locator("textarea").fill("Тест чистого запуска района")
            page.get_by_role("button",name="Отправить сообщение").click()
            page.wait_for_url("**/reports/*")
            assert "Тест чистого запуска района" in page.locator("body").inner_text()
            print("POST /reports -> новая запись, детальная страница HTTP 200")
        else:
            assert page.goto(base+"/reports/queue").status==200
            assert "Тест чистого запуска района" in page.locator("body").inner_text()
            print("GET /reports/queue -> HTTP 200, сообщение жителя найдено")
            assert page.goto(base+"/panel?district=grid&event=snapshot.check").status==200
            assert page.locator("table").get_by_text("snapshot.check",exact=True).count()==1
            page.screenshot(path=str(out/"02-panel.png"))
        ctx.close()
    page=chrome.new_page(viewport={"width":1440,"height":900})
    raw=(out/"checks.txt").read_text()
    page.set_content("<meta charset=utf-8><style>body{background:#121923;color:#ecf0f3;padding:28px;font:18px monospace}pre{white-space:pre-wrap;line-height:1.55}</style><h2>City SOC / Clean clone</h2><pre>"+html.escape(raw)+"</pre>")
    page.screenshot(path=str(out/"01-clean-start.png"),full_page=True)
    chrome.close()
