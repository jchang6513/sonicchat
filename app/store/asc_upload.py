# /// script
# requires-python = ">=3.10"
# dependencies = ["pyjwt[crypto]", "requests"]
# ///
"""把 app/store/ 的產品資訊與截圖上傳到 App Store Connect。

用法：
  ASC_KEY_ID=XXXX ASC_ISSUER_ID=xxxx-... ASC_KEY_PATH=~/.appstoreconnect/AuthKey_XXXX.p8 \
    uv run app/store/asc_upload.py

API 不支援的部分（要在網頁上手動做）：App 隱私權問卷、送審按鈕、審查聯絡人。
"""
import hashlib, os, re, sys, time
from pathlib import Path

import jwt, requests

BUNDLE = "com.jchang6513.sonicchat"
HERE = Path(__file__).resolve().parent
API = "https://api.appstoreconnect.apple.com/v1"
LOCALES = {"zh-Hant": HERE / "metadata/zh-Hant.md", "en-US": HERE / "metadata/en-US.md"}
SHOTS = sorted(HERE.glob("screenshot-*.png"))
URLS = dict(
    supportUrl="https://github.com/jchang6513/sonicchat/issues",
    marketingUrl="https://jchang6513.github.io/sonicchat/",
    privacyPolicyUrl="https://jchang6513.github.io/sonicchat/privacy.html",
)
REVIEW_NOTES = (
    "SonicChat sends messages between devices as sound, so testing needs two devices: "
    "two iPhones, or one iPhone plus a computer browser at https://jchang6513.github.io/sonicchat/ . "
    "Place them close together with volume up, type a message on one and tap send; the other receives it. "
    "No login is required. The microphone is used only for real-time decoding."
)


def token():
    key = Path(os.path.expanduser(os.environ["ASC_KEY_PATH"])).read_text()
    now = int(time.time())
    claims = {"iat": now, "exp": now + 1100, "aud": "appstoreconnect-v1"}
    if os.environ.get("ASC_ISSUER_ID"):
        claims["iss"] = os.environ["ASC_ISSUER_ID"]  # 團隊金鑰
    else:
        claims["sub"] = "user"  # 個人金鑰
    return jwt.encode(
        claims,
        key, algorithm="ES256", headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"},
    )


S = requests.Session()


def call(method, path, **kw):
    url = path if path.startswith("http") else API + path
    r = S.request(method, url, headers={"Authorization": "Bearer " + token()}, timeout=60, **kw)
    if r.status_code >= 400:
        sys.exit(f"{method} {path} -> {r.status_code}\n{r.text}")
    return r.json() if r.content else {}


def body(type_, attrs=None, id_=None, rel=None):
    d = {"type": type_}
    if id_: d["id"] = id_
    if attrs: d["attributes"] = attrs
    if rel: d["relationships"] = {k: {"data": {"type": t, "id": i}} for k, (t, i) in rel.items()}
    return {"data": d}


def parse(md: Path):
    """把 metadata/*.md 依「## 標題」切段。"""
    secs, cur = {}, None
    for line in md.read_text().splitlines():
        if line.startswith("## "):
            cur = line[3:].split("（")[0].split(" (")[0].strip(); secs[cur] = []
        elif cur:
            secs[cur].append(line)
    return {k: "\n".join(v).strip() for k, v in secs.items()}


def field(m, *names):
    for n in names:
        if n in m: return m[n]
    raise KeyError(names)


def main():
    app = call("GET", "/apps", params={"filter[bundleId]": BUNDLE})["data"][0]
    aid = app["id"]; print("app", aid, app["attributes"]["name"])

    # App 資訊：名稱、副標題、隱私權政策網址、類別
    info = [i for i in call("GET", f"/apps/{aid}/appInfos")["data"]
            if i["attributes"].get("appStoreState") != "READY_FOR_SALE"][0]
    call("PATCH", f"/appInfos/{info['id']}", json=body("appInfos", id_=info["id"], rel={
        "primaryCategory": ("appCategories", "SOCIAL_NETWORKING"),
        "secondaryCategory": ("appCategories", "UTILITIES")}))
    have = {l["attributes"]["locale"]: l["id"] for l in call("GET", f"/appInfos/{info['id']}/appInfoLocalizations")["data"]}
    meta = {loc: parse(p) for loc, p in LOCALES.items()}
    for loc, m in meta.items():
        attrs = {"name": field(m, "名稱", "Name"), "subtitle": field(m, "副標題", "Subtitle"),
                 "privacyPolicyUrl": URLS["privacyPolicyUrl"]}
        if loc in have:
            call("PATCH", f"/appInfoLocalizations/{have[loc]}", json=body("appInfoLocalizations", attrs, have[loc]))
        else:
            call("POST", "/appInfoLocalizations", json=body("appInfoLocalizations", {"locale": loc, **attrs},
                 rel={"appInfo": ("appInfos", info["id"])}))
        print("appInfo", loc, "ok")

    # 版本：描述、關鍵字、宣傳文字、網址、版權、建置版本
    ver = call("GET", f"/apps/{aid}/appStoreVersions", params={"filter[platform]": "IOS"})["data"][0]
    vid = ver["id"]; print("version", ver["attributes"]["versionString"], ver["attributes"]["appStoreState"])
    call("PATCH", f"/appStoreVersions/{vid}", json=body("appStoreVersions", {"copyright": "2026 YIWEI CHANG"}, vid))
    builds = call("GET", "/builds", params={"filter[app]": aid, "sort": "-uploadedDate", "limit": 1})["data"]
    if builds and builds[0]["attributes"]["processingState"] == "VALID":
        call("PATCH", f"/appStoreVersions/{vid}/relationships/build", json={"data": {"type": "builds", "id": builds[0]["id"]}})
        print("build", builds[0]["attributes"]["version"], "attached")
    else:
        print("build not ready:", builds and builds[0]["attributes"]["processingState"])

    vlocs = {l["attributes"]["locale"]: l["id"] for l in call("GET", f"/appStoreVersions/{vid}/appStoreVersionLocalizations")["data"]}
    for loc, m in meta.items():
        attrs = {"description": field(m, "描述", "Description"), "keywords": field(m, "關鍵字", "Keywords"),
                 "promotionalText": field(m, "宣傳文字", "Promotional Text"),
                 "supportUrl": URLS["supportUrl"], "marketingUrl": URLS["marketingUrl"]}
        if loc in vlocs:
            call("PATCH", f"/appStoreVersionLocalizations/{vlocs[loc]}", json=body("appStoreVersionLocalizations", attrs, vlocs[loc]))
        else:
            vlocs[loc] = call("POST", "/appStoreVersionLocalizations", json=body("appStoreVersionLocalizations",
                              {"locale": loc, **attrs}, rel={"appStoreVersion": ("appStoreVersions", vid)}))["data"]["id"]
        print("version text", loc, "ok")
        upload_shots(vlocs[loc])

    # 審查備註（聯絡人資料請在網頁上填）
    rd = call("GET", f"/appStoreVersions/{vid}/appStoreReviewDetail").get("data")
    attrs = {"notes": REVIEW_NOTES, "demoAccountRequired": False}
    if rd:
        call("PATCH", f"/appStoreReviewDetails/{rd['id']}", json=body("appStoreReviewDetails", attrs, rd["id"]))
    else:
        call("POST", "/appStoreReviewDetails", json=body("appStoreReviewDetails", attrs,
             rel={"appStoreVersion": ("appStoreVersions", vid)}))
    print("review notes ok")


def upload_shots(vloc_id):
    sets = call("GET", f"/appStoreVersionLocalizations/{vloc_id}/appScreenshotSets")["data"]
    s = next((x for x in sets if x["attributes"]["screenshotDisplayType"] == "APP_IPHONE_67"), None)
    if s is None:
        s = call("POST", "/appScreenshotSets", json=body("appScreenshotSets", {"screenshotDisplayType": "APP_IPHONE_67"},
                 rel={"appStoreVersionLocalization": ("appStoreVersionLocalizations", vloc_id)}))["data"]
    for old in call("GET", f"/appScreenshotSets/{s['id']}/appScreenshots")["data"]:
        call("DELETE", f"/appScreenshots/{old['id']}")
    for p in SHOTS:
        data = p.read_bytes()
        shot = call("POST", "/appScreenshots", json=body("appScreenshots", {"fileName": p.name, "fileSize": len(data)},
                    rel={"appScreenshotSet": ("appScreenshotSets", s["id"])}))["data"]
        for op in shot["attributes"]["uploadOperations"]:
            chunk = data[op["offset"]:op["offset"] + op["length"]]
            r = requests.request(op["method"], op["url"], data=chunk,
                                 headers={h["name"]: h["value"] for h in op["requestHeaders"]}, timeout=120)
            r.raise_for_status()
        call("PATCH", f"/appScreenshots/{shot['id']}", json=body("appScreenshots",
             {"uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}, shot["id"]))
        print("  screenshot", p.name)


if __name__ == "__main__":
    main()
