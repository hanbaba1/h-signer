#!/usr/bin/env python3
"""H签名在线自签安装网站。

上传自己的 .p12 + .mobileprovision + 证书密码，服务器用 zsign 签名
H签名容器 IPA（或用户上传的 IPA），然后给出 itms-services 安装链接，
点一下直接装到手机桌面。证书文件签名后立即删除，签好的 IPA 1 小时后删除。
"""
import os
import plistlib
import re
import secrets
import shutil
import subprocess
import time
import zipfile
from pathlib import Path
from xml.sax.saxutils import escape

from flask import Flask, jsonify, request, send_file, abort

APP_DIR = Path(__file__).resolve().parent
CONTAINER_IPA = APP_DIR / "HSigner.ipa"
ZSIGN = APP_DIR / "zsign"
JOBS = Path(os.environ.get("JOBS_DIR", "/tmp/hsign-jobs"))
ACCESS_CODE = os.environ.get("SIGN_ACCESS_CODE", "")
JOB_TTL = 3600
# Always sign the newest container release, not the copy baked into the
# Docker image at build time (that copy goes stale on every new build).
CONTAINER_IPA_URL = os.environ.get(
    "CONTAINER_IPA_URL",
    "https://github.com/hanbaba1/HSigner/releases/latest/download/HSigner.ipa")
CONTAINER_CACHE = Path(os.environ.get(
    "CONTAINER_CACHE", "/tmp/hsign-container/HSigner-latest.ipa"))
CONTAINER_CACHE_TTL = 600

app = Flask(__name__)
app.config["MAX_CONTENT_LENGTH"] = 600 * 1024 * 1024
JOBS.mkdir(parents=True, exist_ok=True)

PAGE = """<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>H签名 - 在线自签安装</title>
<style>
  *{box-sizing:border-box;-webkit-tap-highlight-color:transparent}
  body{margin:0;font-family:-apple-system,"PingFang SC",sans-serif;background:#f2f2f7;color:#111}
  .wrap{max-width:520px;margin:0 auto;padding:28px 16px 40px}
  .icon{width:92px;height:92px;border-radius:22px;margin:10px auto 14px;display:flex;
    align-items:center;justify-content:center;color:#fff;font-size:52px;font-weight:800;
    background:linear-gradient(160deg,#24306e,#3f6fd8);box-shadow:0 8px 24px rgba(40,70,180,.35)}
  h1{text-align:center;font-size:34px;margin:0 0 6px}
  .sub{text-align:center;color:#333;margin:0 0 22px}
  .card{background:#fff;border-radius:26px;padding:18px;box-shadow:0 2px 14px rgba(0,0,0,.06)}
  .tabs{display:flex;background:#eef0f4;border-radius:999px;padding:5px;margin-bottom:16px}
  .tabs div{flex:1;text-align:center;padding:11px 0;border-radius:999px;font-size:16px}
  .tabs .on{background:#0a84ff;color:#fff;font-weight:600}
  .hint{color:#666;font-size:15px;margin:4px 2px 16px}
  .row{display:flex;gap:12px}
  .filebox{flex:1;background:#eef0f4;border-radius:20px;padding:20px 8px;text-align:center;
    cursor:pointer;min-height:118px;display:flex;flex-direction:column;justify-content:center;gap:5px}
  .filebox .t{font-weight:700;font-size:16px;word-break:break-all}
  .filebox .s{color:#777;font-size:13px;word-break:break-all}
  .filebox.done{background:#e3f0ff}
  input[type=file]{display:none}
  .pw{flex:1;background:#eef0f4;border:0;border-radius:999px;padding:16px 18px;font-size:16px;width:100%}
  .btn{flex:1;background:#0a84ff;color:#fff;border:0;border-radius:999px;padding:16px 0;
    font-size:19px;font-weight:700;cursor:pointer}
  .btn:disabled{background:#9ec9f5}
  .mt{margin-top:12px}
  details{margin-top:14px;color:#555;font-size:14px}
  summary{cursor:pointer;padding:6px 2px}
  #status{margin-top:16px;font-size:15px;line-height:1.6;white-space:pre-wrap}
  #installBtn{display:none;width:100%;margin-top:14px;background:#30b455;color:#fff;border:0;
    border-radius:999px;padding:17px 0;font-size:20px;font-weight:700;text-align:center;text-decoration:none}
  .foot{text-align:center;color:#999;font-size:12px;margin-top:22px;line-height:1.7}
</style></head><body>
<div class="wrap">
  <img class="icon" src="https://raw.githubusercontent.com/hanbaba1/HSigner/main/Gnoix/Assets.xcassets/AppIcon.appiconset/icon-1024.png" alt="H签名">
  <h1>H签名</h1>
  <p class="sub">多容器免签运行 · 在线自签安装</p>
  <div class="card">
    <div class="tabs"><div>定制安装</div><div>共享安装</div><div class="on">自签安装</div></div>
    <p class="hint">上传你自己的证书文件 → 自签安装 H签名到桌面。</p>
    <div class="row">
      <label class="filebox" id="p12box">
        <div style="font-size:26px">🔒</div><div class="t">.p12 文件</div>
        <div class="s" id="p12name">点击选择文件</div>
        <input type="file" id="p12" accept=".p12">
      </label>
      <label class="filebox" id="provbox">
        <div style="font-size:26px">📄</div><div class="t">.mobileprovision</div>
        <div class="s" id="provname">点击选择文件</div>
        <input type="file" id="prov" accept=".mobileprovision">
      </label>
    </div>
    <div class="row mt">
      <input class="pw" type="password" id="password" placeholder="输入证书密码">
      <button class="btn" id="go">安装</button>
    </div>
    <details>
      <summary>高级：签我自己的 IPA（不填就装 H签名容器）</summary>
      <div class="row mt">
        <label class="filebox" id="ipabox">
          <div class="t">.ipa 文件</div><div class="s" id="ipaname">点击选择文件（可选）</div>
          <input type="file" id="ipa" accept=".ipa">
        </label>
      </div>
      <div class="row mt" id="coderow" style="display:none">
        <input class="pw" type="text" id="code" placeholder="访问码">
      </div>
    </details>
    <div id="status"></div>
    <a id="installBtn" href="#">点这里安装到桌面</a>
    <p class="hint" style="margin-top:16px">已有证书可直接上传 P12 和描述文件。证书只用来签名，签完立即从服务器删除；签好的文件 1 小时后删除。</p>
  </div>
  <p class="foot">H签名 by hanzhenghang<br>签名引擎：开源 zsign</p>
</div>
<script>
const $=id=>document.getElementById(id);
function bind(input,name,box){$(input).addEventListener('change',e=>{
  const f=e.target.files[0]; if(f){$(name).textContent=f.name;$(box).classList.add('done');}});}
bind('p12','p12name','p12box');bind('prov','provname','provbox');bind('ipa','ipaname','ipabox');
if(new URLSearchParams(location.search).get('code')!==null){$('coderow').style.display='flex';}
$('go').addEventListener('click',async()=>{
  const p12=$('p12').files[0],prov=$('prov').files[0];
  const st=$('status'),btn=$('installBtn');
  btn.style.display='none';
  if(!p12||!prov){st.textContent='p12 和描述文件都要选。';return;}
  const fd=new FormData();
  fd.append('p12',p12);fd.append('prov',prov);
  fd.append('password',$('password').value);
  if($('ipa').files[0])fd.append('ipa',$('ipa').files[0]);
  const code=$('code').value||new URLSearchParams(location.search).get('code')||'';
  if(code)fd.append('code',code);
  $('go').disabled=true;st.textContent='正在签名，稍等一下…（第一次打开服务器唤醒要约 1 分钟）';
  try{
    const r=await fetch('/sign',{method:'POST',body:fd});
    const d=await r.json();
    if(!r.ok||d.error){st.textContent='签名失败：'+(d.error||r.status);return;}
    st.textContent='签名完成：'+d.name+'（'+d.bundle_id+'）\\n点下面绿色按钮，弹出提示选「安装」。';
    btn.href=d.install_url;btn.style.display='block';
  }catch(e){st.textContent='网络出错，再试一次。';}
  finally{$('go').disabled=false;}
});
</script></body></html>
"""


def cleanup_jobs():
    now = time.time()
    for job in JOBS.iterdir():
        try:
            if now - job.stat().st_mtime > JOB_TTL:
                shutil.rmtree(job, ignore_errors=True)
        except OSError:
            pass


def ipa_info(path: Path):
    with zipfile.ZipFile(path) as z:
        candidates = [n for n in z.namelist()
                      if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
        if not candidates:
            raise ValueError("IPA 里找不到 Info.plist")
        info = plistlib.loads(z.read(sorted(candidates, key=len)[0]))
    return {
        "name": info.get("CFBundleDisplayName") or info.get("CFBundleName") or "App",
        "bundle_id": info.get("CFBundleIdentifier", ""),
        "version": info.get("CFBundleShortVersionString", "1.0"),
    }


def latest_container_ipa() -> Path:
    """Newest H签名 release IPA, cached 10 min; baked-in copy on any failure."""
    try:
        if (CONTAINER_CACHE.exists()
                and time.time() - CONTAINER_CACHE.stat().st_mtime < CONTAINER_CACHE_TTL
                and ipa_info(CONTAINER_CACHE)["name"] == "H签名"):
            return CONTAINER_CACHE
    except Exception:
        pass
    try:
        import urllib.request
        CONTAINER_CACHE.parent.mkdir(parents=True, exist_ok=True)
        tmp = CONTAINER_CACHE.with_suffix(".part")
        req = urllib.request.Request(
            CONTAINER_IPA_URL, headers={"User-Agent": "HSigner-web"})
        with urllib.request.urlopen(req, timeout=120) as resp, open(tmp, "wb") as fh:
            shutil.copyfileobj(resp, fh, length=1024 * 256)
        if ipa_info(tmp)["name"] != "H签名":
            raise ValueError("downloaded IPA is not H签名")
        tmp.replace(CONTAINER_CACHE)
        return CONTAINER_CACHE
    except Exception:
        return CONTAINER_IPA


def provision_app_id(path: Path):
    data = path.read_bytes()
    start = data.find(b"<?xml")
    end = data.find(b"</plist>")
    if start < 0 or end < 0:
        return ""
    try:
        prov = plistlib.loads(data[start:end + len(b"</plist>")])
        return prov.get("Entitlements", {}).get("application-identifier", "")
    except Exception:
        return ""


@app.get("/")
def index():
    return PAGE


@app.get("/health")
def health():
    return jsonify(ok=True, container=CONTAINER_IPA.exists())


@app.post("/sign")
def sign():
    cleanup_jobs()
    if ACCESS_CODE and request.form.get("code", "") != ACCESS_CODE:
        return jsonify(error="访问码不对"), 403
    p12 = request.files.get("p12")
    prov = request.files.get("prov")
    if not p12 or not prov:
        return jsonify(error="p12 和描述文件都要上传"), 400
    password = request.form.get("password", "")

    token = secrets.token_urlsafe(18)
    job = JOBS / token
    job.mkdir(parents=True)
    try:
        p12_path = job / "cert.p12"
        prov_path = job / "profile.mobileprovision"
        p12.save(p12_path)
        prov.save(prov_path)

        uploaded = request.files.get("ipa")
        if uploaded and uploaded.filename:
            src_ipa = job / "input.ipa"
            uploaded.save(src_ipa)
        else:
            src_ipa = latest_container_ipa()
            if not src_ipa.exists():
                return jsonify(error="服务器上还没有容器 IPA"), 500

        try:
            info = ipa_info(src_ipa)
        except Exception:
            return jsonify(error="这个 IPA 读不了，换一个试试"), 400

        out_ipa = job / "app.ipa"
        (job / "tmp").mkdir(exist_ok=True)
        args = [str(ZSIGN), "-f", "-k", str(p12_path), "-m", str(prov_path),
                "-o", str(out_ipa), "-t", str(job / "tmp")]
        if password:
            args += ["-p", password]
        # Explicit (non-wildcard) profile: bundle id must match the profile.
        app_id = provision_app_id(prov_path)
        explicit = app_id.split(".", 1)[1] if "." in app_id else ""
        if explicit and "*" not in explicit and explicit != info["bundle_id"]:
            args += ["-b", explicit]
            info["bundle_id"] = explicit
        args.append(str(src_ipa))

        proc = subprocess.run(args, capture_output=True, text=True, timeout=600)
        # Certificate material is deleted right after signing, win or lose.
        p12_path.unlink(missing_ok=True)
        prov_path.unlink(missing_ok=True)
        if src_ipa.parent == job:
            src_ipa.unlink(missing_ok=True)
        shutil.rmtree(job / "tmp", ignore_errors=True)
        if proc.returncode != 0 or not out_ipa.exists():
            clean = re.sub(r"\x1b\[[0-9;]*m", "", proc.stdout + proc.stderr)
            lines = [ln.strip() for ln in clean.splitlines() if ln.strip()]
            hint = lines[-1] if lines else "未知错误"
            shutil.rmtree(job, ignore_errors=True)
            return jsonify(error=f"证书/描述文件/密码可能对不上（{hint[:120]}）"), 400

        (job / "meta.json").write_text(
            __import__("json").dumps(info, ensure_ascii=False), encoding="utf-8")
        base = "https://" + request.host
        manifest_url = f"{base}/d/{token}/manifest.plist"
        from urllib.parse import quote
        install_url = ("itms-services://?action=download-manifest&url="
                       + quote(manifest_url, safe=""))
        return jsonify(name=info["name"], bundle_id=info["bundle_id"],
                       version=info["version"], install_url=install_url)
    except subprocess.TimeoutExpired:
        shutil.rmtree(job, ignore_errors=True)
        return jsonify(error="签名超时，再试一次"), 504
    except Exception as exc:  # noqa: BLE001
        shutil.rmtree(job, ignore_errors=True)
        return jsonify(error=f"服务器出错：{exc}"), 500


@app.get("/d/<token>/manifest.plist")
def manifest(token):
    job = JOBS / token
    meta_file = job / "meta.json"
    if not meta_file.exists() or not (job / "app.ipa").exists():
        abort(404)
    import json
    info = json.loads(meta_file.read_text(encoding="utf-8"))
    base = "https://" + request.host
    plist = f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>items</key><array><dict>
<key>assets</key><array><dict>
<key>kind</key><string>software-package</string>
<key>url</key><string>{escape(base)}/d/{escape(token)}/app.ipa</string>
</dict></array>
<key>metadata</key><dict>
<key>bundle-identifier</key><string>{escape(info['bundle_id'])}</string>
<key>bundle-version</key><string>{escape(str(info['version']))}</string>
<key>kind</key><string>software</string>
<key>title</key><string>{escape(info['name'])}</string>
</dict></dict></array></dict></plist>"""
    return app.response_class(plist, mimetype="text/xml")


@app.get("/d/<token>/app.ipa")
def download(token):
    path = JOBS / token / "app.ipa"
    if not path.exists():
        abort(404)
    return send_file(path, mimetype="application/octet-stream",
                     as_attachment=True, download_name="app.ipa",
                     conditional=True)


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=int(os.environ.get("PORT", "8080")))
