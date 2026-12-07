#!/usr/bin/env python3
"""Smoke test for tools/kernc_mcp.py: speaks MCP over stdio like a client.

Usage: KERNC=build/stage2 python3 tools/kernc_mcp_smoke.py
Exits 0 when every check passes and prints the first failure otherwise.
"""

import json
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SERVER = os.path.join(ROOT, "tools", "kernc_mcp.py")


def main():
    proc = subprocess.Popen([sys.executable, SERVER], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            text=True, cwd=ROOT)
    next_id = [0]

    def call(method, params=None):
        next_id[0] += 1
        msg = {"jsonrpc": "2.0", "id": next_id[0], "method": method}
        if params is not None:
            msg["params"] = params
        proc.stdin.write(json.dumps(msg) + "\n")
        proc.stdin.flush()
        reply = json.loads(proc.stdout.readline())
        assert reply.get("id") == next_id[0], reply
        return reply

    def tool(name, **args):
        r = call("tools/call", {"name": name, "arguments": args})
        assert "result" in r, r
        return r["result"]["content"][0]["text"], r["result"]["isError"]

    def expect(cond, what):
        if not cond:
            print("FAIL: " + what)
            proc.kill()
            sys.exit(1)

    init = call("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                               "clientInfo": {"name": "smoke", "version": "0"}})
    expect(init["result"]["protocolVersion"] == "2025-06-18", "initialize: %s" % init)
    proc.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n")
    names = sorted(t["name"] for t in call("tools/list")["result"]["tools"])
    expect(names == ["kernc_build", "kernc_check", "kernc_doc", "kernc_explain", "kernc_fmt", "kernc_sig", "kernc_test"],
           "tools/list: %s" % names)

    text, err = tool("kernc_check", source="(fn main (params) (ret U32) (body (return (add32 1 2))))")
    expect(not err and json.loads(text)["ok"] is True, "check ok: %s" % text)
    text, err = tool("kernc_check", source="(fn main (params) (ret U32) (body (return (add32 1))))")
    diag = json.loads(text)["diagnostics"][0]
    expect(err and diag["code"] == "E0301" and diag["expected"] is not None, "check error: %s" % text)

    text, err = tool("kernc_sig", path="std/str.kn", prefix="str_parse")
    expect(not err and "(fn str_parse_u32 (params (w s Str)) (ret (Res U32)))" in text, "sig: %s" % text)
    text, err = tool("kernc_doc", path="std/result.kn", prefix="err_code_str")
    expect(not err and ";" in text and "err_code_str" in text, "doc: %s" % text)
    text, err = tool("kernc_explain", code="E0601")
    expect(not err and "E0601" in text, "explain: %s" % text)

    text, err = tool("kernc_fmt", source="(fn main (params)(ret U32)\n(body   (return 0)))")
    expect(not err and text == "(fn main (params) (ret U32)\n  (body (return 0)))\n", "fmt: %r" % text)
    text, err = tool("kernc_build", source="(fn main (params) (ret U32) (body (return 7)))")
    expect(not err and "int main(void)" in text, "build: %s" % text[:200])

    text, err = tool("kernc_test", path="tests/unit/std_str_test.kn")
    expect(not err and "9 passed, 0 failed" in text, "test pass: %s" % text)
    text, err = tool("kernc_test", source="(fn test_no (params) (ret Bool) (body (return false)))")
    expect(err and "test_no ... FAIL" in text, "test fail: %s" % text)

    r = call("tools/call", {"name": "nope", "arguments": {}})
    expect("error" in r, "unknown tool: %s" % r)
    r = call("no/such/method")
    expect(r.get("error", {}).get("code") == -32601, "unknown method: %s" % r)
    leftovers = [f for f in os.listdir(ROOT) if f.startswith(".kernc_mcp_")]
    expect(not leftovers, "temporary files left behind: %s" % leftovers)

    proc.stdin.close()
    proc.wait(timeout=10)
    print("mcp smoke: all checks passed")


if __name__ == "__main__":
    main()
