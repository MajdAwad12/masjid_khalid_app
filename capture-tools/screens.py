"""Capture only public pages of an externally installed, unmodified Simulator app."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import re

APP = Path(sys.argv[1])
OUT = Path(sys.argv[2]).resolve()
BUNDLE = "com.masjidkhalidbinwaleed.masjidKhalidApp"
REV = "0e46f4e312a7d8fa210639329769bff9e8a184ae"
SIM = ["xcrun", "simctl"]
SCREENS = [
    ("01-home", None, "مواقيت الصلاة"),
    ("02-prayer-times", None, "العشاء"),
    ("03-announcements", "آخر الأخبار", "مخارج"),
    ("04-courses", "الدورات", "تحفيظ القرآن"),
    ("05-activities", "الأنشطة والرحلات", "عروس البلاد"),
    ("06-homework", "الوظائف البيتية", "مراجعة سورة البقرة"),
]
def cmd(args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)

def q(s):
    return json.dumps(s, ensure_ascii=False)

def capture(udid, category, name, tab, target, work):
    steps = ["appId: "+BUNDLE, "---"]
    if name == "01-home":
        steps += ["- launchApp:", "    permissions:", "      all: deny"]
    if tab:
        # Navigate by the next tab's accessible name, with no registration taps.
        steps += ["- tapOn:", "    text: "+q("(?s).*"+tab+".*")]
    selector = q("(?s).*"+target+".*")
    if name == "01-home":
        steps += ["- extendedWaitUntil:", "    visible: "+selector, "    timeout: 35000"]
    else:
        steps += ["- scrollUntilVisible:", "    element:", "      text: "+selector,
                  "    direction: DOWN", "    timeout: 40000", "    visibilityPercentage: 65"]
    steps += ["- waitForAnimationToEnd", "- takeScreenshot: "+q(name)]
    flow = work / (name+".yaml")
    flow.write_text("\n".join(steps)+"\n", encoding="utf-8")
    dest = work / ("result-"+name)
    dest.mkdir()
    command = ["maestro","--device",udid,"test","--test-output-dir",str(dest),str(flow)]
    try:
        # Do not publish automation traces, accessibility trees or diagnostic screenshots.
        cmd(command,cwd=work,stdout=subprocess.DEVNULL,stderr=subprocess.STDOUT,timeout=210)
        matches = list(work.rglob(name+".png"))
        if not matches:
            native = dest / (name+".png")
            cmd(SIM+["io",udid,"screenshot",str(native)])
            matches=[native]
        if len(matches)!=1: raise ValueError("ambiguous screenshot")
        data=matches[0].read_bytes()
        assert data[:8]==b"\x89PNG\r\n\x1a\n"
        size=tuple(int.from_bytes(data[i:i+4],"big") for i in (16,20))
        assert size in ({"iphone":{(1179,2556),(1206,2622)},"ipad-13":{(2064,2752),(2048,2732)}}[category])
        final = OUT / (category+"-"+name+".png")
        with final.open("xb") as f: f.write(data)
        return dict(file=final.name, pixels=size, sha256=hashlib.sha256(data).hexdigest(), status="candidate")
    except (subprocess.SubprocessError, ValueError, AssertionError) as e:
        print(category, name, "capture withheld:",type(e).__name__,flush=True)
        return dict(screen=name,status="withheld")

def capture_ipad(udid, work):
    reader = work / "read-frame"
    frame = work / "frame.png"
    cmd(["xcrun", "swiftc", str(Path(__file__).with_name("read-frame.swift")), "-o", str(reader)])
    cmd(SIM + ["launch", udid, BUNDLE])
    time.sleep(12)
    clear_frames = 0
    for attempt in range(20):
        cmd(SIM + ["io", udid, "screenshot", str(frame)])
        rows = json.loads(subprocess.check_output([str(reader), str(frame)]))
        words = [row["text"] for row in rows]
        button = next((row for row in rows if re.search(r"don.?t\s*allow", row["text"], re.I)), None)
        if button or any(re.search(r"notification|would like", w, re.I) for w in words):
            clear_frames = 0
            print("Dismissing the system notification alert", flush=True)
            # Use only a real, detected denial button. If Vision missed its
            # label, address the system button through its accessibility text.
            action = ('    point: "' + str(round(button["x"] * 100)) + '%,' +
                      str(round(button["y"] * 100)) + '%"') if button else '    text: "(?i)Don.t Allow"\n    optional: true'
            target = work / "dismiss.yaml"
            target.write_text("appId: " + BUNDLE + "\n---\n- tapOn:\n" + action + "\n", encoding="utf-8")
            subprocess.run(["maestro", "--device", udid, "test", str(target)], cwd=work,
                           stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT, timeout=180)
        else:
            times = set(re.findall(r"(?<!\d)\d{1,2}:\d{2}(?!\d)", " ".join(words)))
            clear_frames = clear_frames + 1 if len(times) >= 4 else 0
            print("Home frame", attempt + 1, "distinct times", len(times), flush=True)
            if clear_frames >= 2:
                data = frame.read_bytes()
                size = tuple(int.from_bytes(data[i:i+4], "big") for i in (16, 20))
                assert data[:8] == b"\x89PNG\r\n\x1a\n" and size == (2064, 2752)
                name = "ipad-13-01-home.png"
                (OUT / name).write_bytes(data)
                return dict(file=name, pixels=size, sha256=hashlib.sha256(data).hexdigest(), status="candidate")
        time.sleep(4)
    raise RuntimeError("No unobstructed, populated iPad Home screen verified")

def main():
    devices=json.loads(subprocess.check_output(SIM+["list","devices","available","-j"]))["devices"]
    types=json.loads(subprocess.check_output(SIM+["list","devicetypes","-j"]))["devicetypes"]
    runtime=next(r for r in devices if r.endswith(".iOS-26-5"))
    report=dict(source=REV, version="1.0.1", build="5", origin="iOS Simulator, debug build of release source", runtime=runtime, xcode="26.6 (17F113)", flutter="3.50.0",devices={})
    for category,model in [("ipad-13","iPad Pro 13-inch (M5)")]:
        udid=next((d["udid"] for d in devices[runtime] if d["name"]==model),None)
        if not udid:
            dtype=next(d["identifier"] for d in types if d["name"]==model)
            udid=subprocess.check_output(SIM+["create","Store capture "+model,dtype,runtime],text=True).strip()
        result=report["devices"][category]=dict(model=model,screens=[])
        tmp=Path(tempfile.mkdtemp())
        try:
            if not any(d.get("udid")==udid and d.get("state")=="Booted" for d in devices[runtime]):
                cmd(SIM+["boot",udid])
            cmd(SIM+["bootstatus",udid,"-b"])
            cmd(SIM+["install",udid,str(APP)])
            result["screens"].append(capture_ipad(udid,tmp))
        finally:
            (OUT/"provenance.json").write_text(json.dumps(report,indent=2),encoding="utf-8")
            subprocess.run(SIM+["shutdown",udid],check=False)
if __name__=="__main__":
    main()
