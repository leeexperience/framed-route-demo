#!/usr/bin/env python3
"""WebConsole UI acceptance for framed routes, driven through headless Firefox.

Every step uses the real UI (forms, buttons), then checks MongoDB directly.
Usage (as the normal user, WebConsole running):
  ./ui_acceptance.py subscriber   create/edit/cap/invalid/remove on a throwaway subscriber
  ./ui_acceptance.py profile      create/edit/cap on a profile, then a subscriber created from it
  ./ui_acceptance.py lab-set      add FRAMED_CIDR to the lab subscriber through the edit page
  ./ui_acceptance.py lab-clear    remove the lab subscriber's framed route through the edit page
  ./ui_acceptance.py all          subscriber + profile
Results: RESULTS_ROOT/<ts>-ui-<mode>/ (summary.txt, screenshots, DB snapshots).
"""
import datetime
import json
import os
import subprocess
import sys
import time
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from webdriver import Driver, WebDriverError, button, by_name  # noqa: E402


def load_env():
    out = subprocess.run(["bash", "-c", f"source {HERE}/lab.env; set -o posix; set"],
                         capture_output=True, text=True, check=True).stdout
    env = {}
    for line in out.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            env[k] = v.strip("'")
    return env


E = load_env()
URL = E["WEBCONSOLE_URL"]
PLMN = E["SERVING_PLMN"]
ROUTE = E["FRAMED_CIDR"]
ROUTE2 = E["FRAMED_CIDR_2"]
LIMIT_MSG = "The current SMF (V1) supports only one IPv4 framed route per DNN."
TEST_SUPI = E.get("UI_TEST_SUPI", "imsi-208930000000002")
TEST_SUPI_FROM_PROFILE = E.get("UI_TEST_SUPI_FROM_PROFILE", "imsi-208930000000003")
TEST_PROFILE = E.get("UI_TEST_PROFILE", "framed-route-test")

MODE = sys.argv[1] if len(sys.argv) > 1 else "all"
R = os.path.join(E["RESULTS_ROOT"], datetime.datetime.now().strftime("%Y%m%d-%H%M%S") + f"-ui-{MODE}")
os.makedirs(R, exist_ok=True)
PASS = FAIL = 0


def res(tid, ok, desc, detail=""):
    global PASS, FAIL
    line = f"{'PASS' if ok else 'FAIL'}  {tid}  {desc}" + ("" if ok or not detail else f"  -- {detail}")
    PASS += ok
    FAIL += not ok
    print(line, flush=True)
    with open(os.path.join(R, "summary.txt"), "a") as f:
        f.write(line + "\n")


# --- MongoDB / API helpers --------------------------------------------------------
def mongo(js):
    out = subprocess.run(["mongosh", "--quiet", E["MONGO_DB"], "--eval", js], capture_output=True, text=True)
    if out.returncode != 0:
        raise RuntimeError(out.stderr)
    return out.stdout.strip()


def sm_dnn(supi, sd, dnn):
    """dnnConfigurations[dnn] of the subscriber's smData for slice sd, as dict (or None)."""
    js = (f"const d=db['subscriptionData.provisionedData.smData'].findOne({{ueId:'{supi}', 'singleNssai.sd':'{sd}'}});"
          f"print(EJSON.stringify(d ? d.dnnConfigurations['{dnn}'] : null))")
    return json.loads(mongo(js))


def profile_dnn(name, idx, dnn):
    js = (f"const d=db.profileData.findOne({{profileName:'{name}'}});"
          f"print(EJSON.stringify(d ? d.SessionManagementSubscriptionData[{idx}].dnnConfigurations['{dnn}'] : null))")
    return json.loads(mongo(js))


def snapshot(tag, js):
    with open(os.path.join(R, f"db-{tag}.json"), "w") as f:
        f.write(mongo(js) + "\n")


def snap_sub(tag, supi):
    snapshot(tag, f"print(EJSON.stringify(db['subscriptionData.provisionedData.smData']"
                  f".find({{ueId:'{supi}'}},{{_id:0}}).toArray(), null, 2))")


def api(method, path):
    tok = json.load(urllib.request.urlopen(urllib.request.Request(
        URL + "/api/login", method="POST", headers={"Content-Type": "application/json"},
        data=json.dumps({"username": E["WEBCONSOLE_USER"], "password": E["WEBCONSOLE_PASS"]}).encode())))["access_token"]
    req = urllib.request.Request(URL + path, method=method, headers={"Token": tok})
    try:
        with urllib.request.urlopen(req) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()


def routes(dnncfg):
    return [r.get("ipv4Mask") for r in (dnncfg or {}).get("ipv4FrameRouteList", [])] if dnncfg else None


# --- UI helpers ----------------------------------------------------------------------
def box(i, dnn="internet"):
    return f"//div[@id='framed-routes-{i}-{dnn}']"


def route_input(i, row, dnn="internet"):
    return by_name(f"SnssaiConfigurations.{i}.dnnConfigurations.{dnn}.ipv4FrameRouteList.{row}.ipv4Mask")


def login(d):
    d.get(URL + "/login")
    d.fill(by_name("email"), E["WEBCONSOLE_USER"])
    d.fill(by_name("password"), E["WEBCONSOLE_PASS"])
    d.click(button("Sign In"))
    end = time.time() + 15
    while "/login" in d.url() and time.time() < end:
        time.sleep(0.25)
    res("UI0", "/login" not in d.url(), f"login as {E['WEBCONSOLE_USER']}", d.url())


ALERTS = []


def wait_url(d, suffix, timeout=20):
    """Wait for navigation; an alert dialog means the save failed (recorded, then accepted)."""
    end = time.time() + timeout
    while time.time() < end:
        a = d.alert_text()
        if a is not None:
            ALERTS.append(a)
            print(f"      alert: {a}", flush=True)
            with open(os.path.join(R, "alerts.txt"), "a") as f:
                f.write(a + "\n")
            d.alert_accept()
            return False
        if d.url().rstrip("/").endswith(suffix):
            return True
        time.sleep(0.25)
    return False


def shot(d, name, el=None):
    """Viewport screenshot, plus an element screenshot when el (xpath) is given."""
    d.screenshot(os.path.join(R, name + ".png"))
    if el:
        try:
            d.screenshot_el(el, os.path.join(R, name + "-box.png"))
        except WebDriverError:
            pass


def add_route(d, i, row, value):
    d.click(button("+FRAMED ROUTE", box(i)))
    d.fill(route_input(i, row), value)


# --- scenarios -------------------------------------------------------------------------
def scenario_subscriber(d):
    supi, sd = TEST_SUPI, E["SNSSAI_SD"]
    if mongo(f"print(db['subscriptionData.provisionedData.smData'].countDocuments({{ueId:'{supi}'}}))") != "0":
        snap_sub("S0-preexisting", supi)
        api("DELETE", f"/api/subscriber/{supi}/{PLMN}")
    # S1 create with one route on slice 0 (sd 010203)
    d.get(URL + "/subscriber/create")
    d.fill(by_name("ueId"), supi)
    add_route(d, 0, 0, ROUTE)
    shot(d, "S1-create-form", box(0))
    d.click(button("CREATE"))
    ok = wait_url(d, "/subscriber")
    snap_sub("S1-after-create", supi)
    got, other = routes(sm_dnn(supi, sd, "internet")), sm_dnn(supi, "112233", "internet")
    res("S1", ok and got == [ROUTE], f"create subscriber {supi} via UI -> smData ipv4FrameRouteList={got}")
    res("S1b", other is not None and "ipv4FrameRouteList" not in other,
        "DNN without routes has no ipv4FrameRouteList field (omitted, not [])", json.dumps(other))

    # S2 detail page shows the route
    d.get(URL + f"/subscriber/{supi}/{PLMN}")
    try:
        d.wait(f"//td[contains(@class,'framed-routes')][contains(.,'{ROUTE}')]")
        ok = True
    except WebDriverError:
        ok = False
    shot(d, "S2-detail", "//td[contains(@class,'framed-routes')]/..")
    res("S2", ok, f"detail page lists {ROUTE}")

    # S3 edit another field; route must survive
    d.get(URL + f"/subscriber/create/{supi}/{PLMN}")
    loaded = d.value(route_input(0, 0))
    d.fill(by_name("SnssaiConfigurations.0.dnnConfigurations.internet.sessionAmbr.uplink"), "300 Mbps")
    d.fill(by_name("SnssaiConfigurations.0.dnnConfigurations.internet.default5qi"), "8")
    d.click(button("UPDATE"))
    ok = wait_url(d, f"/subscriber/{supi}/{PLMN}")
    snap_sub("S3-after-edit", supi)
    cfg = sm_dnn(supi, sd, "internet")
    res("S3", ok and loaded == ROUTE and routes(cfg) == [ROUTE] and cfg["sessionAmbr"]["uplink"] == "300 Mbps"
        and cfg["5gQosProfile"]["5qi"] == 8,
        f"edit AMBR+5QI via UI keeps route (form loaded {loaded!r}; db routes={routes(cfg)}, "
        f"uplink={cfg['sessionAmbr']['uplink']}, 5qi={cfg['5gQosProfile']['5qi']})")

    # S4 cap: a second route blocks saving
    d.get(URL + f"/subscriber/create/{supi}/{PLMN}")
    d.value(route_input(0, 0))
    add_route(d, 0, 1, ROUTE2)
    d.click(button("UPDATE"))
    time.sleep(2)
    try:
        msg = d.text(f"{box(0)}//*[@role='alert']")
    except WebDriverError:
        msg = None
    shot(d, "S4-cap-blocked", box(0))
    still_edit = "/subscriber/create/" in d.url()
    got = routes(sm_dnn(supi, sd, "internet"))
    res("S4", msg == LIMIT_MSG and still_edit and got == [ROUTE],
        f"second route blocked: message {msg!r}, stayed on form={still_edit}, db unchanged={got}")

    # S5 invalid CIDR is rejected with a hint (row 1 removed first)
    d.click(f"({box(0)}//button[normalize-space()='DELETE'])[2]")
    d.fill(route_input(0, 0), "192.168.10.5/24")
    d.click(button("UPDATE"))
    time.sleep(2)
    try:
        hint = d.text(f"{box(0)}//p[contains(@class,'Mui-error')]")
    except WebDriverError:
        hint = None
    shot(d, "S5-invalid-cidr", box(0))
    got = routes(sm_dnn(supi, sd, "internet"))
    res("S5", hint is not None and "did you mean 192.168.10.0/24" in hint and got == [ROUTE],
        f"non-canonical CIDR rejected: {hint!r}, db unchanged={got}")

    # S6 remove the route through the UI -> field omitted
    d.get(URL + f"/subscriber/create/{supi}/{PLMN}")
    d.value(route_input(0, 0))
    d.click(f"({box(0)}//button[normalize-space()='DELETE'])[1]")
    d.wait_gone(route_input(0, 0))
    d.click(button("UPDATE"))
    ok = wait_url(d, f"/subscriber/{supi}/{PLMN}")
    snap_sub("S6-after-remove", supi)
    cfg = sm_dnn(supi, sd, "internet")
    res("S6", ok and "ipv4FrameRouteList" not in cfg and cfg["sessionAmbr"]["uplink"] == "300 Mbps",
        "removing the route via UI drops the field and keeps the other edits")

    code, _ = api("DELETE", f"/api/subscriber/{supi}/{PLMN}")
    res("S7", code in (200, 204), f"cleanup: deleted test subscriber {supi} (HTTP {code})")


def scenario_profile(d):
    name, sd = TEST_PROFILE, E["SNSSAI_SD"]
    api("DELETE", f"/api/profile/{name}")
    # P1 create profile with route on slice 0
    d.get(URL + "/profile/create")
    d.fill(by_name("profileName"), name)
    add_route(d, 0, 0, ROUTE)
    shot(d, "P1-create-form", box(0))
    d.click(button("CREATE"))
    ok = wait_url(d, "/profile")
    snapshot("P1-after-create", f"print(EJSON.stringify(db.profileData.findOne({{profileName:'{name}'}},{{_id:0}}),null,2))")
    got = routes(profile_dnn(name, 0, "internet"))
    res("P1", ok and got == [ROUTE], f"create profile {name} via UI -> profileData route={got}")

    # P2 detail page
    d.get(URL + f"/profile/{name}")
    try:
        d.wait(f"//td[contains(@class,'framed-routes')][contains(.,'{ROUTE}')]")
        ok = True
    except WebDriverError:
        ok = False
    shot(d, "P2-detail", "//td[contains(@class,'framed-routes')]/..")
    res("P2", ok, f"profile detail page lists {ROUTE}")

    # P3 edit another field
    d.get(URL + f"/profile/create/{name}")
    loaded = d.value(route_input(0, 0))
    d.fill(by_name("SnssaiConfigurations.0.dnnConfigurations.internet.sessionAmbr.uplink"), "400 Mbps")
    d.click(button("UPDATE"))
    ok = wait_url(d, f"/profile/{name}")
    cfg = profile_dnn(name, 0, "internet")
    res("P3", ok and loaded == ROUTE and routes(cfg) == [ROUTE] and cfg["sessionAmbr"]["uplink"] == "400 Mbps",
        f"edit profile AMBR keeps route (db routes={routes(cfg)}, uplink={cfg['sessionAmbr']['uplink']})")

    # P4 cap on profile
    d.get(URL + f"/profile/create/{name}")
    d.value(route_input(0, 0))
    add_route(d, 0, 1, ROUTE2)
    d.click(button("UPDATE"))
    time.sleep(2)
    try:
        msg = d.text(f"{box(0)}//*[@role='alert']")
    except WebDriverError:
        msg = None
    shot(d, "P4-cap-blocked", box(0))
    got = routes(profile_dnn(name, 0, "internet"))
    res("P4", msg == LIMIT_MSG and "/profile/create/" in d.url() and got == [ROUTE],
        f"profile second route blocked: {msg!r}, db unchanged={got}")

    # P5 subscriber created from the profile inherits the route
    supi = TEST_SUPI_FROM_PROFILE
    api("DELETE", f"/api/subscriber/{supi}/{PLMN}")
    d.get(URL + "/subscriber/create")
    d.click("//div[@role='combobox' and @aria-labelledby='profile-select-label'] | //label[@id='profile-select-label']/following-sibling::div//div[@role='combobox']")
    d.click(f"//li[normalize-space()='{name}']")
    loaded = d.value(route_input(0, 0))
    d.fill(by_name("ueId"), supi)
    shot(d, "P5-subscriber-from-profile", box(0))
    d.click(button("CREATE"))
    ok = wait_url(d, "/subscriber")
    snap_sub("P5-subscriber-from-profile", supi)
    got = routes(sm_dnn(supi, sd, "internet"))
    res("P5", ok and loaded == ROUTE and got == [ROUTE],
        f"subscriber {supi} created from profile has route={got} (form loaded {loaded!r})")

    for path in (f"/api/subscriber/{supi}/{PLMN}", f"/api/profile/{name}"):
        code, _ = api("DELETE", path)
        res("P6", code in (200, 204), f"cleanup DELETE {path} (HTTP {code})")


def lab_slice_index():
    js = (f"const d=db.subscriptionData.provisionedData.smData;"
          f"print(d.find({{ueId:'{E['SUPI']}', servingPlmnId:'{PLMN}'}}).toArray().length)")
    return int(mongo(js))


def scenario_lab(d, action):
    supi, sd = E["SUPI"], E["SNSSAI_SD"]
    snap_sub(f"L0-before-{action}", supi)
    d.get(URL + f"/subscriber/create/{supi}/{PLMN}")
    # find the slice index whose SD field equals the lab SD
    idx = None
    for i in range(8):
        try:
            if d.value(by_name(f"SnssaiConfigurations.{i}.sd")) == sd:
                idx = i
                break
        except WebDriverError:
            break
    if idx is None:
        res("L0", False, f"slice sd={sd} not found on edit page")
        return
    existing = d.find_all(route_input(idx, 0))
    if action == "set":
        # extra rows (e.g. left by the two-prefix negative test) are removed in the UI first
        if d.find_all(route_input(idx, 1)):
            loaded = [d.value(f"({box(idx)}//input)[{k + 1}]") for k in range(len(d.find_all(f"{box(idx)}//input")))]
            try:
                msg = d.text(f"{box(idx)}//*[@role='alert']")
            except WebDriverError:
                msg = None
            shot(d, "L0-over-limit-loaded", box(idx))
            res("L0", msg == LIMIT_MSG, f"over-limit data loads all rows {loaded} and shows {msg!r}")
        while d.find_all(route_input(idx, 1)):
            n = len(d.find_all(f"{box(idx)}//input"))
            d.click(f"({box(idx)}//button[normalize-space()='DELETE'])[{n}]")
            time.sleep(0.3)
        if existing:
            d.fill(route_input(idx, 0), ROUTE)
        else:
            d.click(button("+FRAMED ROUTE", box(idx)))
            d.fill(route_input(idx, 0), ROUTE)
    else:
        if existing:
            d.click(f"({box(idx)}//button[normalize-space()='DELETE'])[1]")
            d.wait_gone(route_input(idx, 0))
    shot(d, f"L1-{action}-form", box(idx))
    d.click(button("UPDATE"))
    ok = wait_url(d, f"/subscriber/{supi}/{PLMN}")
    shot(d, f"L2-{action}-detail")
    snap_sub(f"L2-after-{action}", supi)
    got = routes(sm_dnn(supi, sd, E["DNN"]))
    want = [ROUTE] if action == "set" else []
    res("L1", ok and (got or []) == want, f"lab subscriber {supi}: {action} via UI -> db routes={got}")


def scenario_probe(d, expect_framed):
    """Read-only: does this WebConsole build show the framed-route UI? (env-mode.sh check)"""
    supi = E["SUPI"]
    pages = [("detail", f"/subscriber/{supi}/{PLMN}"), ("edit", f"/subscriber/create/{supi}/{PLMN}"),
             ("create", "/subscriber/create")]
    for tag, path in pages:
        d.get(URL + path)
        d.wait("//*[normalize-space()='internet' or contains(normalize-space(),'Data Network')]", timeout=20, visible=False)
        time.sleep(1.5)
        shown = bool(d.find_all("//*[contains(normalize-space(text()),'Framed Route')]"))
        shot(d, f"V-{tag}")
        res(f"V.{tag}", shown == expect_framed,
            f"{tag} page {'shows' if shown else 'has no'} 'Framed Routes' (expected {'yes' if expect_framed else 'no'})")


def main():
    gd = Driver(E["GECKODRIVER"], int(E["GECKODRIVER_PORT"]), os.path.join(R, "geckodriver.log"))
    try:
        login(gd)
        if MODE in ("subscriber", "all"):
            scenario_subscriber(gd)
        if MODE in ("profile", "all"):
            scenario_profile(gd)
        if MODE in ("lab-set", "lab-clear"):
            scenario_lab(gd, MODE.split("-")[1])
        if MODE in ("probe-stock", "probe-framed"):
            scenario_probe(gd, MODE == "probe-framed")
    except Exception as e:  # record and fail, keep evidence
        try:
            shot(gd, "ERROR")
        except Exception:
            pass
        res("ERR", False, f"{type(e).__name__}: {e}")
    finally:
        gd.quit()
    print(f"TOTAL: {PASS} passed, {FAIL} failed  ({R})")
    with open(os.path.join(R, "summary.txt"), "a") as f:
        f.write(f"TOTAL: {PASS} passed, {FAIL} failed\n")
    sys.exit(1 if FAIL else 0)


if __name__ == "__main__":
    main()
