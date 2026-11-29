#!/usr/bin/env python3
"""三端原型 Chrome CDP 自动化视觉交互验证。

用法: python3 cdp_verify.py <platform> <html_abs_path> <out_dir> <port>
通过 CDP 打开单文件 HTML，按端执行真实点击/键盘交互，逐屏截图并做 DOM 断言。
"""
import asyncio, json, os, sys, base64, urllib.request
import websockets

PLATFORM, HTML, OUT, PORT = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
os.makedirs(OUT, exist_ok=True)

class CDP:
    def __init__(self, ws): self.ws = ws; self.n = 0; self.events = []
    async def send(self, method, params=None):
        self.n += 1; mid = self.n
        await self.ws.send(json.dumps({"id": mid, "method": method, "params": params or {}}))
        while True:
            msg = json.loads(await self.ws.recv())
            if msg.get("id") == mid:
                if "error" in msg: raise RuntimeError(f"{method}: {msg['error']}")
                return msg.get("result", {})
            self.events.append(msg)
    async def js(self, expr):
        r = await self.send("Runtime.evaluate", {"expression": expr, "returnByValue": True, "awaitPromise": True})
        return r.get("result", {}).get("value")
    async def shot(self, name):
        r = await self.send("Page.captureScreenshot", {"format": "png"})
        with open(os.path.join(OUT, name), "wb") as f:
            f.write(base64.b64decode(r["data"]))
    async def click(self, sel):
        return await self.js(f"(()=>{{const e=document.querySelector({json.dumps(sel)});if(!e)return 'MISSING';e.click();return 'OK'}})()")
    async def clickText(self, text):
        return await self.js(f"(()=>{{const es=[...document.querySelectorAll('button,[role=button],.nav-item,.tab,.chip,.rail-item')];const e=es.find(x=>x.textContent.includes({json.dumps(text)}));if(!e)return 'MISSING';e.click();return 'OK'}})()")
    async def visible(self, sel):
        return await self.js(f"(()=>{{const e=document.querySelector({json.dumps(sel)});return !!e&&e.offsetParent!==null}})()")

async def main():
    # 找到页面 target 的 webSocketDebuggerUrl
    targets = json.loads(urllib.request.urlopen(f"http://127.0.0.1:{PORT}/json").read())
    page = next(t for t in targets if t.get("type") == "page")
    async with websockets.connect(page["webSocketDebuggerUrl"], max_size=None) as ws:
        c = CDP(ws)
        await c.send("Page.enable"); await c.send("Runtime.enable")
        await c.send("Emulation.setDeviceMetricsOverride", {
            "width": 1280 if PLATFORM == "pc" else (390 if PLATFORM == "mobile" else 1920),
            "height": 800 if PLATFORM == "pc" else (844 if PLATFORM == "mobile" else 1080),
            "deviceScaleFactor": 1, "mobile": PLATFORM == "mobile"})
        await c.send("Page.navigate", {"url": "file://" + HTML})
        await asyncio.sleep(2.5)
        results = []

        async def step(name, action, assertion=None):
            act = await action()
            vis = None
            if assertion: vis = await c.visible(assertion)
            await c.shot(name + ".png")
            results.append({"step": name, "action": act, "assert_visible": vis})
            print(f"[{PLATFORM}] {name}: action={act} visible={vis}")

        async def click_first(*sels):
            for s in sels:
                if await c.visible(s):
                    return await c.click(s)
            return await c.clickText("数据状态")

        if PLATFORM == "pc":
            await step("01-discover", lambda: c.js("document.querySelectorAll('.nav-item')[0]?.click()||'noop'"), "#continueBand")
            await step("02-category", lambda: c.clickText("分类"), "#categoryGrid")
            await step("03-ranking", lambda: c.clickText("榜单"), "#rankTracks")
            await step("04-data-state", lambda: c.click("#dataModeBtn"), ".source-strip")
            await step("05-theme", lambda: c.js("(()=>{const b=document.querySelector('#themeBtn')||[...document.querySelectorAll('button')].find(x=>x.textContent.includes('主题'));if(b){b.click();return 'OK'}return 'MISSING'})()"))
        elif PLATFORM == "mobile":
            await step("01-discover", lambda: c.js("document.querySelectorAll('.tab')[0]?.click()||'noop'"), "#channels")
            await step("02-ranking", lambda: c.clickText("榜单"), "#bandRow")
            await step("03-data-state", lambda: click_first("#dataModeBtn"), "body")
            await step("04-detail", lambda: c.clickText("和离后"), "body")
        else:  # tv
            await step("01-home", lambda: c.js("'loaded'"), "#continueRail")
            await step("02-ranking", lambda: c.js("(()=>{const e=[...document.querySelectorAll('*')].find(x=>x.textContent.trim()==='榜单'&&x.children.length===0);if(e){e.click();return 'OK'}return 'MISSING'})()"), "#rankGrid")
            await step("03-data-state", lambda: c.js("(()=>{const b=document.querySelector('#dataModeBtn')||[...document.querySelectorAll('button')].find(x=>x.textContent.includes('数据状态'));if(b){b.click();return 'OK'}return 'MISSING'})()"), "body")

        # DOM 真值断言
        dom = {
            "title": await c.js("document.title"),
            "bodyLen": await c.js("document.body.innerText.length"),
            "hasNuoNuo": await c.js("document.body.innerText.includes('糯糯下山')"),
            "hasHeLi": await c.js("document.body.innerText.includes('和离后')"),
            "badFabrication": await c.js("['重回1990','重生九零','总裁夫人马甲掉了','飙升榜','2.3亿','上新日历'].filter(x=>document.body.innerText.includes(x))"),
            "scriptCount": await c.js("document.scripts.length"),
        }
        results.append({"dom": dom})
        with open(os.path.join(OUT, "result.json"), "w") as f: json.dump(results, f, ensure_ascii=False, indent=2)
        print("[DOM]", json.dumps(dom, ensure_ascii=False))

asyncio.run(main())
