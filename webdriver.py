"""Minimal W3C WebDriver client (stdlib only) for geckodriver + headless Firefox."""
import base64
import json
import os
import subprocess
import time
import urllib.error
import urllib.request

ELEM = "element-6066-11e4-a52e-4f735466cecf"


class WebDriverError(RuntimeError):
    pass


class Driver:
    def __init__(self, geckodriver: str, port: int, log_path: str):
        self.base = f"http://127.0.0.1:{port}"
        self.log = open(log_path, "w")
        self.proc = subprocess.Popen([geckodriver, "--port", str(port)], stdout=self.log, stderr=self.log)
        for _ in range(50):
            try:
                urllib.request.urlopen(self.base + "/status", timeout=1)
                break
            except Exception:
                time.sleep(0.2)
        caps = {"capabilities": {"alwaysMatch": {"browserName": "firefox",
                "moz:firefoxOptions": {"args": ["-headless", "-width", "1400", "-height", "2000"]}}}}
        self.sid = self._req("POST", "/session", caps, session=False)["sessionId"]

    # -- transport ---------------------------------------------------------------
    def _req(self, method, path, body=None, session=True):
        url = self.base + (f"/session/{self.sid}" if session else "") + path
        data = json.dumps(body if body is not None else {}).encode() if method == "POST" else None
        req = urllib.request.Request(url, data=data, method=method, headers={"Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                return json.load(r).get("value")
        except urllib.error.HTTPError as e:
            v = json.load(e).get("value", {})
            raise WebDriverError(f"{v.get('error')}: {v.get('message')}") from None

    def quit(self):
        try:
            self._req("DELETE", "")
        finally:
            self.proc.terminate()
            self.proc.wait(10)
            self.log.close()

    # -- navigation / elements -----------------------------------------------------
    def get(self, url):
        self._req("POST", "/url", {"url": url})

    def url(self):
        return self._req("GET", "/url")

    def find_all(self, xpath):
        return [e[ELEM] for e in self._req("POST", "/elements", {"using": "xpath", "value": xpath})]

    def wait(self, xpath, timeout=15, visible=True):
        end = time.time() + timeout
        while time.time() < end:
            els = self.find_all(xpath)
            if els and (not visible or self._req("GET", f"/element/{els[0]}/displayed")):
                return els[0]
            time.sleep(0.25)
        raise WebDriverError(f"timeout waiting for {xpath}")

    def wait_gone(self, xpath, timeout=15):
        end = time.time() + timeout
        while time.time() < end:
            if not self.find_all(xpath):
                return
            time.sleep(0.25)
        raise WebDriverError(f"still present: {xpath}")

    def click(self, xpath, timeout=15):
        el = self.wait(xpath, timeout)
        self.js("arguments[0].scrollIntoView({block:'center'})", el)
        self._req("POST", f"/element/{el}/click")
        return el

    def fill(self, xpath, text):
        """Replace an input's value as a user would (select all, type)."""
        el = self.click(xpath)
        self._req("POST", f"/element/{el}/clear")
        self._req("POST", f"/element/{el}/value", {"text": text})
        # blur so react-hook-form (mode: onBlur) sees the change
        self.js("arguments[0].blur()", el)
        return el

    def value(self, xpath):
        return self._req("GET", f"/element/{self.wait(xpath)}/property/value")

    def text(self, xpath):
        return self._req("GET", f"/element/{self.wait(xpath)}/text")

    def js(self, script, *args):
        return self._req("POST", "/execute/sync",
                         {"script": script, "args": [{ELEM: a} if isinstance(a, str) and len(a) > 20 and "-" in a else a for a in args]})

    def alert_text(self):
        try:
            return self._req("GET", "/alert/text")
        except WebDriverError:
            return None

    def alert_accept(self):
        self._req("POST", "/alert/accept")

    def screenshot_el(self, xpath, path):
        el = self.wait(xpath)
        self.js("arguments[0].scrollIntoView({block:'center'})", el)
        with open(path, "wb") as f:
            f.write(base64.b64decode(self._req("GET", f"/element/{el}/screenshot")))
        return path

    def screenshot(self, path):
        with open(path, "wb") as f:
            f.write(base64.b64decode(self._req("GET", "/screenshot")))
        return path


def by_name(name):
    return f"//input[@name='{name}']"


def button(text, within=""):
    return f"{within}//button[normalize-space()='{text}']"
