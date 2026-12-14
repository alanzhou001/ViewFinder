"""Inspect anonymous geometric candidates by default. --live spends one DeepSeek call."""
import argparse
import http.client
import json
import os
from pathlib import Path
import re
import ssl
import sys
import time


SYSTEM = ('比较同一主体的裁切候选。数值均为百分比，anchorX 为主体锚点横坐标，'
          'left、right、top、bottom 是主体框四周留白，areaKept 为保留的原取景面积。'
          'rightSpace 优先右侧留白，leftSpace 优先左侧留白，balance 优先左右均衡，context 优先保留环境。'
          '兼顾主体完整、边缘余量和画面利用率。只能从输入 id 选择一个，无法判断选 abstain。'
          '仅返回一个 json 对象，例如 {"choice":"A"} 或 {"choice":"abstain"}。')


def unique(pairs):
    result = dict(pairs)
    if len(pairs) != len(result):
        raise ValueError()
    return result


def checked(data):
    if type(data) is not dict or set(data) != {"preference", "candidates"}:
        raise ValueError()
    if data["preference"] not in ("rightSpace", "leftSpace", "balance", "context"):
        raise ValueError()
    options = data["candidates"]
    if type(options) is not list or len(options) not in (2, 3):
        raise ValueError()
    keys = {"anchorX", "left", "right", "top", "bottom", "areaKept"}
    seen = set()
    for label, item in zip("ABC", options):
        if type(item) is not dict or set(item) != keys | {"id"} or item["id"] != label:
            raise ValueError()
        if not all(type(item[k]) is int and 0 <= item[k] <= 100 for k in keys):
            raise ValueError()
        x = item["anchorX"]
        if x not in (33, 50, 67) or x in seen or not item["areaKept"]:
            raise ValueError()
        if not item["left"] <= x <= 100 - item["right"] or max(item["top"], item["bottom"]) > 50:
            raise ValueError()
        seen.add(x)
    return {"model": "deepseek-flash", "stream": False, "thinking": {"type": "disabled"},
            "response_format": {"type": "json_object"}, "max_tokens": 48,
            "messages": [{"role": "system", "content": SYSTEM},
                         {"role": "user", "content": json.dumps(data, separators=(",", ":"), sort_keys=True)}]}


def selection(raw, options):
    result, = json.loads(raw, object_pairs_hook=unique)["choices"]
    if result["finish_reason"] != "stop":
        raise ValueError()
    body = result["message"]["content"]
    if type(body) is not str or len(body.encode()) > 256:
        raise ValueError()
    match = re.fullmatch(r'[ \t\r\n]*\{[ \t\r\n]*"choice"[ \t\r\n]*:[ \t\r\n]*"(A|B|C|abstain)"[ \t\r\n]*\}[ \t\r\n]*', body)
    if not match or match[1] not in ["abstain", *(option["id"] for option in options)]:
        raise ValueError()
    return match[1]


def run():
    parser = argparse.ArgumentParser(description="只比较预先提取的匿名候选。默认离线，--live 会向 DeepSeek 发送一次请求，可能扣费。")
    parser.add_argument("candidates", type=Path)
    parser.add_argument("--live", action="store_true")
    args = parser.parse_args()
    with args.candidates.open("rb") as file:
        source = file.read(4097)
    if len(source) > 4096:
        raise ValueError()
    data = json.loads(source, object_pairs_hook=unique)
    body = checked(data)
    if not args.live:
        print(json.dumps(body, ensure_ascii=False, indent=2))
        return 0
    key = os.environ.get("DEEPSEEK_API_KEY", "")
    if not re.fullmatch(r'[\x21-\x7e]{12,256}', key):
        print("缺少可用的 DEEPSEEK_API_KEY，未请求。", file=sys.stderr)
        return 2
    start = time.monotonic()
    client = http.client.HTTPSConnection("api.deepseek.com", timeout=5, context=ssl.create_default_context())
    try:
        client.request("POST", "/chat/completions", json.dumps(body).encode(),
                       {"Content-Type": "application/json", "Authorization": "Bearer " + key})
        result = client.getresponse()
        if result.status != 200:
            print(f"上游 HTTP {result.status}，不重试。", file=sys.stderr)
            return 3
        raw = result.read(65537)
        if len(raw) > 65536:
            raise ValueError()
        choice = selection(raw, data["candidates"])
        elapsed = time.monotonic() - start
        if elapsed >= 5:
            print("已超出 5 秒，仅保留本地判断。", file=sys.stderr)
            return 4
        print(json.dumps({"choice": choice, "elapsed_ms": round(elapsed * 1000)}))
        return 0
    finally:
        client.close()


if __name__ == "__main__":
    try:
        sys.exit(run())
    except (OSError, http.client.HTTPException, ValueError, TypeError, KeyError, RecursionError):
        print("输入、连接或回包未通过检查，不重试。", file=sys.stderr)
        sys.exit(1)
