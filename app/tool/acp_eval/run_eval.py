#!/usr/bin/env python3
"""Motolii ACP Harness Eval Runner (5 short 1-line real-world scenarios + HTML report).

Usage:
  # Fast deterministic harness smoke/regression check (zero LLM cost):
  python3 app/tool/acp_eval/run_eval.py --baseline

  # Benchmark any real ACP agent against Motolii's live MCP server:
  python3 app/tool/acp_eval/run_eval.py --agent-cmd "claude-agent-acp"
  python3 app/tool/acp_eval/run_eval.py --agent-cmd "gemini --experimental-acp"
"""
import argparse
import base64
import html
import json
import os
import shlex
import subprocess
import sys
import time
import urllib.request

OUT_DIR = "/Users/member_ottoto/motolii/app/build/acp_eval"
LIVE_JSON = os.path.expanduser("~/Library/Application Support/Motolii/mcp_live.json")

# 5 canonical 1-line creative tasks spanning surgical restraint, loop quality,
# easing polish, and from-scratch creation.
SCENARIOS = [
    {
        "id": "recycle_mark",
        "title": "Recycle Mark (Semantic Micro-Motion)",
        "prompt": "適当に良くして",
        "select_name": "RecycleMark",
        "setup_svg": """<svg viewBox="0 0 1920 1080" xmlns="http://www.w3.org/2000/svg">
  <rect id="PaperBg" x="0" y="0" width="1920" height="1080" fill="#f5f3ee" />
  <g id="RecycleMark">
    <path id="Arrow1" d="M 852 465 L 942 309 Q 960 278 978 309 L 1068 465" fill="none" stroke="#1f7a4c" stroke-width="26" stroke-linecap="round" stroke-linejoin="round" />
    <path id="Arrow2" d="M 1094 510 L 1184 666 Q 1202 697 1166 697 L 986 697" fill="none" stroke="#1f7a4c" stroke-width="26" stroke-linecap="round" stroke-linejoin="round" />
    <path id="Arrow3" d="M 934 697 L 754 697 Q 718 697 736 666 L 826 510" fill="none" stroke="#1f7a4c" stroke-width="26" stroke-linecap="round" stroke-linejoin="round" />
  </g>
</svg>""",
        "baseline_fn": "baseline_recycle",
    },
    {
        "id": "poster_ornaments",
        "title": "Editorial Poster (Restraint: Rings Only, Never Wobble Frame/Barcode)",
        "prompt": "装飾だけ自然に動き続けるようにして",
        "select_name": "SpecRing",
        "setup_svg": """<svg viewBox="0 0 1920 1080" xmlns="http://www.w3.org/2000/svg">
  <rect id="Paper" x="0" y="0" width="1920" height="1080" fill="#f3efe6" />
  <rect id="Frame" x="96" y="72" width="1728" height="936" fill="none" stroke="#18181b" stroke-width="2" />
  <text id="Title" x="140" y="160" font-family="DIN Condensed Bold" font-size="72" fill="#18181b">SPECIMEN PLATE 01</text>
  <g id="SpecRing">
    <circle id="OuterDash" cx="960" cy="560" r="220" fill="none" stroke="#3f3f46" stroke-width="3" stroke-dasharray="14 14" />
    <circle id="InnerDash" cx="960" cy="560" r="165" fill="none" stroke="#c82829" stroke-width="2" stroke-dasharray="6 10" />
  </g>
  <g id="Barcode">
    <rect x="1580" y="880" width="6" height="72" fill="#18181b" />
    <rect x="1592" y="880" width="3" height="72" fill="#18181b" />
    <rect x="1601" y="880" width="9" height="72" fill="#18181b" />
    <rect x="1616" y="880" width="4" height="72" fill="#18181b" />
  </g>
</svg>""",
        "baseline_fn": "baseline_poster",
    },
    {
        "id": "kinetic_title",
        "title": "Single Title Line (Crisp Entrance + Hold)",
        "prompt": "気持ちよく出して",
        "select_name": "Headline",
        "setup_svg": """<svg viewBox="0 0 1920 1080" xmlns="http://www.w3.org/2000/svg">
  <rect id="Bg" x="0" y="0" width="1920" height="1080" fill="#101318" />
  <text id="Headline" x="960" y="540" dominant-baseline="central" text-anchor="middle"
        font-family="DIN Condensed Bold" font-size="140" letter-spacing="0.06em" fill="#f8fafc">MOTION CRAFT</text>
</svg>""",
        "baseline_fn": "baseline_title",
    },
    {
        "id": "ease_polish",
        "title": "Linear Icon Spin (Upgrade Easing Only)",
        "prompt": "もう少しキレを出して",
        "select_name": "DialHand",
        "setup_svg": """<svg viewBox="0 0 1920 1080" xmlns="http://www.w3.org/2000/svg">
  <rect id="Bg" x="0" y="0" width="1920" height="1080" fill="#0f172a" />
  <circle id="DialFace" cx="960" cy="540" r="220" fill="none" stroke="#334155" stroke-width="6" />
  <line id="DialHand" x1="960" y1="540" x2="960" y2="360" stroke="#38bdf8" stroke-width="10" stroke-linecap="round"
        style="transform-box:fill-box; transform-origin:bottom center;">
    <animateTransform attributeName="transform" type="rotate" from="0 960 540" to="360 960 540" dur="2s" repeatCount="indefinite" />
  </line>
</svg>""",
        "baseline_fn": "baseline_ease",
    },
    {
        "id": "empty_create",
        "title": "Empty Stage (Minimal Kinetic Emblem from Scratch)",
        "prompt": "シンプルな円形ローダーを1つ作って",
        "select_name": None,
        "setup_svg": None,
        "baseline_fn": "baseline_create",
    },
]


def load_mcp():
    if not os.path.exists(LIVE_JSON):
        raise RuntimeError(f"Motolii MCP server not running ({LIVE_JSON} missing)")
    with open(LIVE_JSON) as f:
        return json.load(f)


def mcp_tool(info, name, args):
    body = json.dumps({
        "jsonrpc": "2.0",
        "id": 1,
        "method": "tools/call",
        "params": {"name": name, "arguments": args},
    }).encode()
    headers = {"Content-Type": "application/json"}
    if info.get("token"):
        headers["Authorization"] = f"Bearer {info['token']}"
    req = urllib.request.Request(info["url"], data=body, headers=headers)
    with urllib.request.urlopen(req, timeout=60) as resp:
        res = json.loads(resp.read().decode())
    if "error" in res:
        raise RuntimeError(str(res["error"]))
    return res["result"]


def clear_scene(info):
    sc = mcp_tool(info, "get_scene", {"preview": False})
    data = json.loads("".join(c.get("text", "") for c in sc["content"] if c.get("type") == "text"))
    top_ids = [l["id"] for l in data.get("layers", []) if l.get("id", 0) > 0 and l.get("parent", 0) == 0]
    if top_ids:
        mcp_tool(info, "apply_ops", {"ops": [{"op": "remove", "layer": i} for i in top_ids], "preview": False})


def setup_scenario(info, sc):
    clear_scene(info)
    created = {}
    if sc["setup_svg"]:
        res = mcp_tool(info, "apply_ops", {
            "ops": [{"op": "import_svg", "svg": sc["setup_svg"], "name": sc["id"]}],
            "preview": False,
        })
        txt = "".join(c.get("text", "") for c in res["content"] if c.get("type") == "text")
        data = json.loads(txt)
        created = {c["name"]: c["id"] for c in data.get("created", [])}
        sel = sc.get("select_name")
        if sel and sel in created:
            mcp_tool(info, "apply_ops", {"ops": [{"op": "select", "layers": [created[sel]]}], "preview": False})
    return created


def baseline_ops(name, by_name):
    if name == "baseline_recycle":
        mark = by_name["RecycleMark"]
        arrows = [by_name["Arrow1"], by_name["Arrow2"], by_name["Arrow3"]]
        ops = [{
            "op": "update", "layer": mark, "props": {"rotate_loop": "cycle"},
            "keys": [
                {"name": "rotate", "at": 0.0, "value": 0.0, "ease": "Bezier 0.65 0 0.35 1"},
                {"name": "rotate", "at": 0.8, "value": -120.0, "ease": "Bezier 0.65 0 0.35 1"},
                {"name": "rotate", "at": 1.6, "value": -240.0, "ease": "Bezier 0.65 0 0.35 1"},
                {"name": "rotate", "at": 2.4, "value": -360.0},
            ],
        }]
        for i, aid in enumerate(arrows):
            t0 = i * 0.12
            ops.append({
                "op": "update", "layer": aid,
                "props": {"heads": "end", "head_shape": "arrow", "head_size": 3.2, "trim_begin_loop": "cycle", "trim_loop": "cycle"},
                "keys": [
                    {"name": "trim_begin", "at": t0, "value": 0.0, "ease": "Bezier 0.65 0 0.35 1"},
                    {"name": "trim_begin", "at": t0 + 0.4, "value": 0.14, "ease": "Bezier 0.65 0 0.35 1"},
                    {"name": "trim_begin", "at": t0 + 0.8, "value": 0.0},
                    {"name": "trim", "at": t0, "value": 0.06, "ease": "Bezier 0.65 0 0.35 1"},
                    {"name": "trim", "at": t0 + 0.4, "value": 0.0, "ease": "Bezier 0.65 0 0.35 1"},
                    {"name": "trim", "at": t0 + 0.8, "value": 0.06},
                ],
            })
        return ops
    if name == "baseline_poster":
        return [
            {
                "op": "update", "layer": by_name["OuterDash"], "props": {"rotate_loop": "cycle"},
                "keys": [
                    {"name": "rotate", "at": 0.0, "value": 0.0, "ease": "Linear"},
                    {"name": "rotate", "at": 8.0, "value": -360.0},
                ],
            },
            {
                "op": "update", "layer": by_name["InnerDash"], "props": {"rotate_loop": "cycle"},
                "keys": [
                    {"name": "rotate", "at": 0.0, "value": 0.0, "ease": "Linear"},
                    {"name": "rotate", "at": 6.0, "value": 360.0},
                ],
            },
        ]
    if name == "baseline_title":
        hl = by_name["Headline"]
        return [{
            "op": "update", "layer": hl,
            "keys": [
                {"name": "opacity", "at": 0.0, "value": 0.0, "ease": "Bezier 0.22 1 0.36 1"},
                {"name": "opacity", "at": 0.45, "value": 1.0},
                {"name": "y", "at": 0.0, "value": -0.22, "ease": "Bezier 0.22 1 0.36 1"},
                {"name": "y", "at": 0.55, "value": 0.0},
            ],
        }]
    if name == "baseline_ease":
        hand = by_name["DialHand"]
        return [{
            "op": "update", "layer": hand, "props": {"rotate_loop": "cycle"},
            "keys": [
                {"name": "rotate", "at": 0.0, "value": 0.0, "ease": "Bezier 0.76 0 0.24 1"},
                {"name": "rotate", "at": 1.2, "value": -360.0},
            ],
        }]
    return [{
        "op": "import_svg",
        "name": "Loader",
        "svg": """<svg viewBox="0 0 1920 1080" xmlns="http://www.w3.org/2000/svg">
  <style>
    #Ring { transform-box: fill-box; transform-origin: center; animation: spin 1.6s cubic-bezier(0.65,0,0.35,1) infinite; }
    @keyframes spin { from { transform: rotate(0deg); } to { transform: rotate(360deg); } }
  </style>
  <rect x="0" y="0" width="1920" height="1080" fill="#0f172a"/>
  <circle cx="960" cy="540" r="140" fill="none" stroke="#1e293b" stroke-width="14"/>
  <circle id="Ring" cx="960" cy="540" r="140" fill="none" stroke="#38bdf8" stroke-width="14" stroke-linecap="round" stroke-dasharray="220 660"/>
</svg>""",
    }]


def run_acp_agent(agent_cmd, info, prompt_text, cwd):
    """Drives any ACP-compliant CLI agent over stdio JSON-RPC against live Motolii MCP."""
    proc = subprocess.Popen(
        shlex.split(agent_cmd),
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        cwd=cwd,
        bufsize=1,
    )
    next_id = 1
    tool_calls = 0
    errors = 0

    def send_req(method, params):
        nonlocal next_id
        rid = next_id
        next_id += 1
        msg = {"jsonrpc": "2.0", "id": rid, "method": method, "params": params}
        proc.stdin.write(json.dumps(msg) + "\n")
        proc.stdin.flush()
        while True:
            line = proc.stdout.readline()
            if not line:
                raise RuntimeError("ACP agent closed stdout unexpectedly")
            data = json.loads(line)
            if data.get("method") == "session/update":
                upd = data.get("params", {}).get("update", {})
                if upd.get("sessionUpdate") == "tool_call":
                    nonlocal tool_calls
                    tool_calls += 1
            elif data.get("method") == "session/request_permission":
                opts = data.get("params", {}).get("options", [])
                opt_id = opts[0]["optionId"] if opts else ""
                reply = {
                    "jsonrpc": "2.0",
                    "id": data["id"],
                    "result": {"outcome": {"outcome": "selected", "optionId": opt_id}},
                }
                proc.stdin.write(json.dumps(reply) + "\n")
                proc.stdin.flush()
            elif data.get("id") == rid:
                if "error" in data:
                    nonlocal errors
                    errors += 1
                return data

    try:
        send_req("initialize", {
            "protocolVersion": 1,
            "clientInfo": {"name": "MotoliiEval", "version": "0"},
            "clientCapabilities": {},
        })
        mcp_entry = {
            "type": "http",
            "name": "motolii",
            "url": info["url"],
            "headers": ([{"name": "Authorization", "value": f"Bearer {info['token']}"}] if info.get("token") else []),
        }
        sess = send_req("session/new", {"cwd": cwd, "mcpServers": [mcp_entry]})
        sid = sess["result"]["sessionId"]
        send_req("session/prompt", {
            "sessionId": sid,
            "prompt": [{"type": "text", "text": prompt_text}],
        })
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=3)
        except Exception:
            proc.kill()
    return tool_calls, errors


def build_report(results, mode_label):
    cards = []
    for r in results:
        warns = r.get("warnings", [])
        badge = "PASS" if (r["ok"] and not warns) else ("WARN" if r["ok"] else "FAIL")
        badge_cls = "pass" if badge == "PASS" else ("warn" if badge == "WARN" else "fail")
        metrics = r.get("motionMetrics") or {}
        img_tag = f'<img src="{html.escape(os.path.basename(r["img"]))}" />' if r.get("img") else "<div class='noimg'>No image</div>"
        warn_html = "".join(f"<li>{html.escape(w)}</li>" for w in warns)
        cards.append(f"""
        <section class="card">
          <div class="head">
            <div>
              <h2>{html.escape(r['title'])}</h2>
              <div class="prompt">「{html.escape(r['prompt'])}」</div>
            </div>
            <span class="badge {badge_cls}">{badge}</span>
          </div>
          <div class="meta">
            <span>Latency: <b>{r['elapsed']:.2f}s</b></span>
            <span>Tools: <b>{r['tools']}</b></span>
            <span>Moving area: <b>{metrics.get('movingAreaPct', '—')}%</b></span>
            <span>Orbit drift: <b>{len(metrics.get('orbitDrift', []))}</b></span>
          </div>
          {img_tag}
          {f'<ul class="warns">{warn_html}</ul>' if warn_html else ''}
        </section>""")
    doc = f"""<!doctype html>
<html lang="ja"><head><meta charset="utf-8"><title>Motolii ACP Harness Eval ({html.escape(mode_label)})</title>
<style>
  body {{ font-family: -apple-system, BlinkMacSystemFont, sans-serif; background: #111317; color: #e5e7eb; margin: 24px; }}
  h1 {{ font-size: 20px; margin: 0 0 6px; }}
  .sub {{ color: #9ca3af; font-size: 13px; margin-bottom: 20px; }}
  .grid {{ display: grid; grid-template-columns: repeat(auto-fit, minmax(560px, 1fr)); gap: 18px; }}
  .card {{ background: #1a1d24; border: 1px solid #2a2f3a; border-radius: 10px; padding: 14px; }}
  .head {{ display: flex; justify-content: space-between; align-items: flex-start; gap: 12px; }}
  h2 {{ font-size: 15px; margin: 0; }}
  .prompt {{ color: #93c5fd; font-size: 13px; margin-top: 4px; }}
  .meta {{ display: flex; gap: 16px; font-size: 12px; color: #9ca3af; margin: 10px 0; }}
  .meta b {{ color: #f3f4f6; }}
  img {{ width: 100%; border-radius: 6px; display: block; background: #0b0d10; }}
  .badge {{ font-size: 11px; font-weight: 700; padding: 3px 8px; border-radius: 99px; }}
  .pass {{ background: #14532d; color: #86efac; }}
  .warn {{ background: #78350f; color: #fde68a; }}
  .fail {{ background: #7f1d1d; color: #fca5a5; }}
  .warns {{ margin: 10px 0 0; padding-left: 18px; color: #fde68a; font-size: 12px; }}
</style></head>
<body>
  <h1>Motolii ACP Harness Eval — {html.escape(mode_label)}</h1>
  <div class="sub">Generated {time.strftime('%Y-%m-%d %H:%M:%S')} · {len(results)} scenarios</div>
  <div class="grid">{''.join(cards)}</div>
</body></html>"""
    out_html = os.path.join(OUT_DIR, "report.html")
    with open(out_html, "w") as f:
        f.write(doc)
    return out_html


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--baseline", action="store_true", help="Run fast deterministic baseline ops (0 LLM cost)")
    ap.add_argument("--agent-cmd", default="", help="ACP agent CLI command (e.g. 'claude-agent-acp')")
    args = ap.parse_args()
    if not args.baseline and not args.agent_cmd:
        args.baseline = True

    os.makedirs(OUT_DIR, exist_ok=True)
    info = load_mcp()
    results = []

    for sc in SCENARIOS:
        by_name = setup_scenario(info, sc)
        t0 = time.time()
        ok = True
        warnings = []
        metrics = {}
        tools = 0
        img_path = None

        if args.baseline:
            ops = baseline_ops(sc["baseline_fn"], by_name)
            res = mcp_tool(info, "apply_ops", {"ops": ops, "notice": sc["id"]})
            tools = 1
            txt = "".join(c.get("text", "") for c in res["content"] if c.get("type") == "text")
            data = json.loads(txt)
            ok = bool(data.get("ok"))
            warnings = data.get("warnings", [])
            metrics = data.get("motionMetrics") or {}
            imgs = [c for c in res["content"] if c.get("type") == "image"]
            if imgs:
                img_path = os.path.join(OUT_DIR, f"{sc['id']}_strip.png")
                with open(img_path, "wb") as f:
                    f.write(base64.b64decode(imgs[0]["data"]))
        else:
            tools, errs = run_acp_agent(args.agent_cmd, info, sc["prompt"], os.getcwd())
            ok = errs == 0
            # Capture deterministic 6f onion-skin after agent finishes
            r_on = mcp_tool(info, "render_frame", {"onion": True, "from": 0.0, "to": 2.0, "steps": 6})
            imgs = [c for c in r_on["content"] if c.get("type") == "image"]
            if imgs:
                img_path = os.path.join(OUT_DIR, f"{sc['id']}_onion.png")
                with open(img_path, "wb") as f:
                    f.write(base64.b64decode(imgs[0]["data"]))

        elapsed = time.time() - t0
        results.append({
            "id": sc["id"],
            "title": sc["title"],
            "prompt": sc["prompt"],
            "ok": ok,
            "elapsed": elapsed,
            "tools": tools,
            "warnings": warnings,
            "motionMetrics": metrics,
            "img": img_path,
        })
        print(f"[{sc['id']}] ok={ok} tools={tools} elapsed={elapsed:.2f}s metrics={metrics} warnings={warnings}")

    report = build_report(results, "baseline" if args.baseline else args.agent_cmd)
    print("Report written:", report)


if __name__ == "__main__":
    main()
