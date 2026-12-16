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

OUT_DIR = os.path.join(
    os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))),
    "build",
    "acp_eval",
)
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
    # Removing a group may unparent children; loop until 0 layers remain.
    for _ in range(4):
        sc = mcp_tool(info, "get_scene", {"preview": False})
        data = json.loads("".join(c.get("text", "") for c in sc["content"] if c.get("type") == "text"))
        ids = [l["id"] for l in data.get("layers", []) if l.get("id", 0) > 0]
        if not ids:
            break
        # Remove leaves first so parent-child ordering never leaves orphans.
        parents = {l.get("parent", 0) for l in data.get("layers", [])}
        leaves = [i for i in ids if i not in parents] or ids
        mcp_tool(info, "apply_ops", {"ops": [{"op": "remove", "layer": i} for i in leaves], "preview": False})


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
        return [
            {
                "op": "update", "layer": mark, "props": {"rotate_loop": "cycle"},
                "keys": [
                    {"name": "rotate", "at": 0.0, "value": 0.0, "ease": "Bezier 0.65 0 0.35 1"},
                    {"name": "rotate", "at": 0.8, "value": -120.0, "ease": "Bezier 0.65 0 0.35 1"},
                    {"name": "rotate", "at": 1.6, "value": -240.0, "ease": "Bezier 0.65 0 0.35 1"},
                    {"name": "rotate", "at": 2.4, "value": -360.0},
                ],
            },
            {
                "op": "update", "layers": arrows, "stagger": 0.12,
                "props": {"heads": "end", "head_shape": "arrow", "head_size": 3.2, "trim_begin_loop": "cycle", "trim_loop": "cycle"},
                "keys": [
                    {"name": "trim_begin", "at": 0.0, "value": 0.0, "ease": "Bezier 0.65 0 0.35 1"},
                    {"name": "trim_begin", "at": 0.4, "value": 0.14, "ease": "Bezier 0.65 0 0.35 1"},
                    {"name": "trim_begin", "at": 0.8, "value": 0.0},
                    {"name": "trim", "at": 0.0, "value": 0.06, "ease": "Bezier 0.65 0 0.35 1"},
                    {"name": "trim", "at": 0.4, "value": 0.0, "ease": "Bezier 0.65 0 0.35 1"},
                    {"name": "trim", "at": 0.8, "value": 0.06},
                ],
            },
        ]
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


def build_harness_prompt_blocks(info, sc, supports_image=False):
    """Mirrors Motolii's real ownedFor() lean routed context (static guide first,
    then compact scene outline + downscaled stage image when non-empty)."""
    scene_res = mcp_tool(info, "get_scene", {"preview": bool(supports_image and sc["setup_svg"])})
    txt = "".join(c.get("text", "") for c in scene_res["content"] if c.get("type") == "text")
    scene = json.loads(txt)
    layers = scene.get("layers", [])
    sel = set(scene.get("selected", []))
    comp = scene.get("comp", {})

    if not layers:
        guide = "\n".join([
            'Live MCP "motolii" connected. FAST 1-SHOT LOOP: do NOT shell out to python/grep or read SKILL files / `get_host_reference` first. Build in ONE compact `apply_ops` call (`op:"import_svg"` or native `group`); ensure high contrast against the stage background (or include a `<rect>` background inside `<svg>`). Animated edits automatically return a labeled 2x2 contact sheet + 5f ONION-SKIN + `motionMetrics`. If warnings are empty and the sheet looks clean, finish in 1 turn (reply in 1 short sentence); fix once only if a warning or visual defect appears.',
            '- Preferred creation: `{"op":"import_svg","svg":"<svg viewBox=\\"0 0 1920 1080\\">...</svg>"}` natively compiles `<g>` pivots, `<use>`, gradients, `<clipPath>`/`<mask>`, CSS `@keyframes` (`infinite`/`alternate`/`steps()`/negative delay/selectors), and SMIL (`keySplines`, `<animateMotion>` with `<mpath>` + `rotate="auto"`). Or use native `op:"group"` and flat `props`.',
            '- Units: origin (0,0) center, +x RIGHT, +y UP, `rotate` CCW deg, `fill:"none"` = hollow, `trim` 0=full / 1=hidden, `<prop>_loop` (`cycle`|`pingpong`|`offset`). Keep motion restrained, intentional, and editable.',
        ])
    else:
        guide = "\n".join([
            'Live MCP "motolii" connected. FAST 1-SHOT LOOP: the scene tree, selected subtree, and stage preview are ALREADY below — do NOT run python/grep or read SKILL/scene.json files. Send ONE compact `apply_ops` immediately. Motolii returns a 2x2 contact sheet (bottom-right = 5f ONION-SKIN trajectory) + `motionMetrics` (`movingAreaPct`, `orbitDrift`, `warnings`). If warnings are empty and the onion-skin looks clean, FINISH immediately (reply in 1 short sentence); only do 1 quick fix `op:"update"` if a warning or visual flaw appears.',
            '=== Quiet Craftsman / Surgical Restraint ===',
            "- Preserve the user's existing layout, colors, and structure. Never add unrequested backgrounds, cards, frames, or filler.",
            '- Touch ONLY minimal semantically meaningful parts — keep printed structure (frames, corners, barcodes, body text) rock-solid. Excel at what is tedious by hand: semantic micro-motion, staggered phase offsets, chasing `trim`/`trim_begin`/`trim_offset`, crisp Bezier easing, and native `<prop>_loop` (`cycle` | `pingpong` | `offset`). Leave clean human-editable native keyframes.',
            '- Edit pattern (single or batch-staggered): {"ops":[{"op":"update","layer":2,"props":{"rotate_loop":"cycle"},"keys":[{"name":"rotate","at":0,"value":0,"ease":"Bezier 0.65 0 0.35 1"},{"name":"rotate","at":2.4,"value":-360}]},{"op":"update","layers":[3,4,5],"stagger":0.12,"props":{"trim_loop":"cycle"},"keys":[{"name":"trim","at":0,"value":0.06,"ease":"Bezier 0.65 0 0.35 1"},{"name":"trim","at":0.4,"value":0},{"name":"trim","at":0.8,"value":0.06}]}],"notice":"Done"}',
            '- Units: origin (0,0) center, +x RIGHT, +y UP, `rotate` CCW deg (negative = CW), `trim` 0=full / 1=hidden (draw-on 1->0). Use `pivot` if a joint is off-center.',
        ])

    outline = []
    for idx, l in enumerate(layers):
        mark = "* " if l["id"] in sel else ""
        kind = f'{l.get("kind","")}:{l.get("shape","")}' if l.get("shape") else l.get("kind", "")
        parent = f' parent={l["parent"]}' if l.get("parent", 0) > 0 else ""
        r = l.get("rect")
        box = f' box=[{r["left"]}..{r["right"]}, {r["bottom"]}..{r["top"]}]' if r else ""
        fill = f' fill={l["fill"]}' if l.get("fill") else ""
        txt_val = f' text="{l["text"][:24]}"' if l.get("text") else ""
        anim = f' animated={",".join(l["animated"])}' if l.get("animated") else ""
        outline.append(f'- {mark}#{idx+1} [{l["id"]}] "{l["name"]}" ({kind}){parent} pos=({l.get("x",0):.2f},{l.get("y",0):.2f}){box}{fill}{txt_val}{anim}')

    sit = [
        f'- Comp: {int(comp.get("width",1920))}x{int(comp.get("height",1080))} @ {scene.get("fps",60)}fps, playhead {scene.get("time",0):.2f}s.',
        f'- Stage Frame: x={comp.get("left",-2.57)}..+{comp.get("right",2.57)}, y={comp.get("bottom",-1.44)}..+{comp.get("top",1.44)}.',
        'Current scene layers (TOP #1 = front-most, * = selected):' if outline else 'Scene is currently empty (0 layers).',
        *outline,
    ]
    blocks = [
        {"type": "text", "text": guide},
        {"type": "text", "text": "\n".join(sit)},
    ]
    if supports_image and layers:
        imgs = [c for c in scene_res["content"] if c.get("type") == "image"]
        if imgs:
            blocks.append({"type": "image", "data": imgs[0]["data"], "mimeType": imgs[0].get("mimeType", "image/png")})
    blocks.append({"type": "text", "text": sc["prompt"]})
    return blocks


def run_acp_agent(agent_cmd, info, sc, cwd, model_id="", effort_id=""):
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
    tool_trace = []
    errors = 0
    ttft = None
    prompt_t0 = None
    reply_chunks = []

    def send_req(method, params, track_turn=False):
        nonlocal next_id, ttft, errors
        rid = next_id
        next_id += 1
        msg = {"jsonrpc": "2.0", "id": rid, "method": method, "params": params}
        proc.stdin.write(json.dumps(msg) + "\n")
        proc.stdin.flush()
        while True:
            line = proc.stdout.readline()
            if not line:
                err_tail = proc.stderr.read() if proc.stderr else ""
                raise RuntimeError(f"ACP agent closed stdout unexpectedly: {err_tail[-400:]}")
            line = line.strip()
            if not line or not line.startswith("{"):
                continue
            data = json.loads(line)
            if data.get("method") == "session/update":
                upd = data.get("params", {}).get("update", {})
                su = upd.get("sessionUpdate", "")
                if track_turn and ttft is None and prompt_t0 is not None and su in ("agent_message_chunk", "agent_thought_chunk", "tool_call"):
                    ttft = time.time() - prompt_t0
                if su == "tool_call":
                    title = upd.get("title") or upd.get("kind") or "tool"
                    tool_trace.append(title)
                elif su == "agent_message_chunk":
                    content = upd.get("content") or {}
                    if isinstance(content, dict) and content.get("type") == "text":
                        reply_chunks.append(content.get("text", ""))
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
                    errors += 1
                return data

    try:
        init_res = send_req("initialize", {
            "protocolVersion": 1,
            "clientInfo": {"name": "MotoliiEval", "version": "0"},
            "clientCapabilities": {},
        })
        pc = (init_res.get("result") or {}).get("agentCapabilities", {}).get("promptCapabilities", {})
        supports_image = bool(pc.get("image"))
        mcp_entry = {
            "type": "http",
            "name": "motolii",
            "url": info["url"],
            "headers": ([{"name": "Authorization", "value": f"Bearer {info['token']}"}] if info.get("token") else []),
        }
        sess = send_req("session/new", {"cwd": cwd, "mcpServers": [mcp_entry]})
        sid = sess["result"]["sessionId"]
        opts = sess.get("result", {}).get("configOptions", [])
        if model_id:
            for opt in opts:
                if opt.get("category") == "model" or opt.get("id") == "model":
                    r = send_req("session/set_config_option", {"sessionId": sid, "configId": opt["id"], "value": model_id})
                    opts = (r.get("result") or {}).get("configOptions", opts)
                    break
        if effort_id:
            for opt in opts:
                if opt.get("category") == "thought_level" or "effort" in str(opt.get("id", "")).lower():
                    send_req("session/set_config_option", {"sessionId": sid, "configId": opt["id"], "value": effort_id})
                    break
        blocks = build_harness_prompt_blocks(info, sc, supports_image=supports_image)
        prompt_t0 = time.time()
        send_req("session/prompt", {"sessionId": sid, "prompt": blocks}, track_turn=True)
        turn_elapsed = time.time() - prompt_t0
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=3)
        except Exception:
            proc.kill()
    return {
        "tools": len(tool_trace),
        "tool_trace": tool_trace,
        "errors": errors,
        "ttft": ttft,
        "turn_elapsed": turn_elapsed,
        "reply": "".join(reply_chunks).strip(),
    }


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
            {f"<span>TTFT: <b>{r['ttft']:.2f}s</b></span>" if r.get('ttft') is not None else ""}
            <span>Tools: <b>{r['tools']}</b></span>
            <span>Moving area: <b>{metrics.get('movingAreaPct', '—')}%</b></span>
            <span>Orbit drift: <b>{len(metrics.get('orbitDrift', []))}</b></span>
          </div>
          {f'<div class="trace">Tools: {html.escape(" → ".join(r["tool_trace"]))}</div>' if r.get("tool_trace") else ""}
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
  .meta {{ display: flex; gap: 16px; font-size: 12px; color: #9ca3af; margin: 10px 0 6px; flex-wrap: wrap; }}
  .meta b {{ color: #f3f4f6; }}
  .trace {{ font-size: 11px; color: #a5b4fc; margin-bottom: 8px; font-family: ui-monospace, monospace; }}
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
    ap.add_argument("--agent-cmd", default="", help="ACP agent CLI command (e.g. 'opencode acp')")
    ap.add_argument("--model", default="", help="Optional ACP model config value")
    ap.add_argument("--effort", default="", help="Optional ACP thought_level/effort value (e.g. low)")
    ap.add_argument("--only", default="", help="Comma-separated scenario IDs to run")
    args = ap.parse_args()
    if not args.baseline and not args.agent_cmd:
        args.baseline = True

    os.makedirs(OUT_DIR, exist_ok=True)
    info = load_mcp()
    results = []
    want = {s.strip() for s in args.only.split(",") if s.strip()} if args.only else None

    for sc in SCENARIOS:
        if want and sc["id"] not in want:
            continue
        by_name = setup_scenario(info, sc)
        t0 = time.time()
        ok = True
        warnings = []
        metrics = {}
        tools = 0
        tool_trace = []
        ttft = None
        img_path = None

        if args.baseline:
            ops = baseline_ops(sc["baseline_fn"], by_name)
            res = mcp_tool(info, "apply_ops", {"ops": ops, "notice": sc["id"]})
            tools = 1
            tool_trace = ["apply_ops"]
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
            elapsed = time.time() - t0
        else:
            own_dir = os.path.expanduser("~/Library/Application Support/Motolii")
            run = run_acp_agent(args.agent_cmd, info, sc, own_dir, model_id=args.model, effort_id=args.effort)
            tools = run["tools"]
            tool_trace = run["tool_trace"]
            ttft = run["ttft"]
            elapsed = run["turn_elapsed"]
            ok = run["errors"] == 0
            # Capture deterministic 5f onion-skin after agent finishes
            r_on = mcp_tool(info, "render_frame", {"onion": True, "from": 0.0, "to": 2.0, "steps": 5})
            imgs = [c for c in r_on["content"] if c.get("type") == "image"]
            if imgs:
                img_path = os.path.join(OUT_DIR, f"{sc['id']}_agent_onion.png")
                with open(img_path, "wb") as f:
                    f.write(base64.b64decode(imgs[0]["data"]))

        results.append({
            "id": sc["id"],
            "title": sc["title"],
            "prompt": sc["prompt"],
            "ok": ok,
            "elapsed": elapsed,
            "ttft": ttft,
            "tools": tools,
            "tool_trace": tool_trace,
            "warnings": warnings,
            "motionMetrics": metrics,
            "img": img_path,
        })
        ttft_s = f" ttft={ttft:.2f}s" if ttft is not None else ""
        reply_s = "" if args.baseline else f" reply={run['reply'][:120]!r}"
        print(f"[{sc['id']}] ok={ok} tools={tools}{ttft_s} elapsed={elapsed:.2f}s trace={tool_trace} metrics={metrics} warnings={warnings}{reply_s}", flush=True)

    report = build_report(results, "baseline" if args.baseline else args.agent_cmd)
    print("Report written:", report)


if __name__ == "__main__":
    main()
