#!/usr/bin/env python3
"""MCP server for qttc (Model Context Protocol, stdio transport).

Exposes the compiler to AI agents as tools: qttc_check, qttc_sig, qttc_doc,
qttc_explain, qttc_fmt, qttc_build and qttc_test. Standard library only; it
runs the qttc binary and returns its output.

Configuration (environment):
  QTTC  path to the compiler (default: build/stage2 next to this repository)
  CC    C compiler used by qttc_test (default: cc)

Register it with an MCP client, for example:
  {"command": "python3", "args": ["/path/to/qtt-lang/tools/qttc_mcp.py"]}

Every tool that takes a program accepts either `path` (a .qtt file) or
`source` (the text of one). A `source` is written to a temporary file in
`base_dir` (default: the server's working directory) so that relative
imports resolve, and removed afterwards.
"""

import json
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
QTTC = os.environ.get("QTTC", os.path.join(ROOT, "build", "stage2"))
CC = os.environ.get("CC", "cc")
PROTOCOL_VERSIONS = ["2025-06-18", "2025-03-26", "2024-11-05"]
TIMEOUT = 60

PROGRAM = {
    "path": {"type": "string", "description": "Path of a .qtt file."},
    "source": {"type": "string", "description": "Text of a .qtt program (used when path is not given)."},
    "base_dir": {"type": "string", "description": "Directory that relative imports of `source` resolve against."},
}
PREFIX = {"prefix": {"type": "string", "description": "Only declarations whose name starts with this prefix."}}

TOOLS = [
    {
        "name": "qttc_check",
        "description": "Type, linearity and borrow check a qtt-lang program. Returns JSON: "
                       "{ok, error_count, diagnostics: [{code, file, range, message, expected, found, hint}]}.",
        "inputSchema": {"type": "object", "properties": dict(PROGRAM)},
    },
    {
        "name": "qttc_sig",
        "description": "List every fn/def/theorem/struct/enum/extern of a file and its imports with parameter "
                       "modes, bodies omitted. Works on files that do not type-check.",
        "inputSchema": {"type": "object", "properties": dict(PROGRAM, **PREFIX)},
    },
    {
        "name": "qttc_doc",
        "description": "Like qttc_sig, plus the ; comment block above each declaration.",
        "inputSchema": {"type": "object", "properties": dict(PROGRAM, **PREFIX)},
    },
    {
        "name": "qttc_explain",
        "description": "Explain an error code (E0001..E0801): title and the usual fix. Use \"all\" to list every code.",
        "inputSchema": {"type": "object", "properties": {"code": {"type": "string"}}, "required": ["code"]},
    },
    {
        "name": "qttc_fmt",
        "description": "Return the program in canonical layout (qttc fmt). With write=true and a path, "
                       "rewrite the file in place instead.",
        "inputSchema": {"type": "object", "properties": dict(PROGRAM, write={"type": "boolean"})},
    },
    {
        "name": "qttc_build",
        "description": "Compile a program to C99. Returns the C source, or the diagnostics as JSON on failure.",
        "inputSchema": {"type": "object", "properties": dict(PROGRAM)},
    },
    {
        "name": "qttc_test",
        "description": "Run the top-level (fn test_x (params) (ret Bool)) functions of a file (it must not define "
                       "main): builds the runner with qttc test, compiles it with the C compiler and returns "
                       "the per-test ok/FAIL lines and the summary.",
        "inputSchema": {"type": "object", "properties": dict(PROGRAM)},
    },
]


class ToolError(Exception):
    pass


def run(args, cwd=None):
    try:
        p = subprocess.run(args, capture_output=True, text=True, timeout=TIMEOUT, cwd=cwd)
    except FileNotFoundError:
        raise ToolError("cannot run %s (set QTTC to the compiler path; build it with ./bootstrap.sh)" % args[0])
    except subprocess.TimeoutExpired:
        raise ToolError("%s timed out after %d s" % (os.path.basename(args[0]), TIMEOUT))
    return p.returncode, p.stdout, p.stderr


class Program:
    """A .qtt file given by path, or a temporary file holding `source`."""

    def __init__(self, args):
        self.temp = None
        if args.get("path"):
            self.path = args["path"]
            if not os.path.isfile(self.path):
                raise ToolError("no such file: %s" % self.path)
        elif "source" in args:
            base = args.get("base_dir") or os.getcwd()
            fd, self.temp = tempfile.mkstemp(prefix=".qttc_mcp_", suffix=".qtt", dir=base)
            with os.fdopen(fd, "w") as f:
                f.write(args["source"])
            self.path = self.temp
        else:
            raise ToolError("give either path or source")

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        if self.temp and os.path.exists(self.temp):
            os.remove(self.temp)


def output(rc, out, err):
    text = (out + err).strip()
    return text if text else "(no output, exit code %d)" % rc


def tool_check(args):
    with Program(args) as prog:
        rc, out, err = run([QTTC, "check", "--json", prog.path])
    return (out or err).strip(), rc != 0


def tool_list(cmd, args):
    with Program(args) as prog:
        argv = [QTTC, cmd, prog.path]
        if args.get("prefix"):
            argv.append(args["prefix"])
        rc, out, err = run(argv)
    return output(rc, out, err), rc != 0


def tool_explain(args):
    rc, out, err = run([QTTC, "explain", str(args.get("code", ""))])
    return output(rc, out, err), rc != 0


def tool_fmt(args):
    if args.get("write"):
        if not args.get("path"):
            raise ToolError("write=true needs a path")
        rc, out, err = run([QTTC, "fmt", "-w", args["path"]])
        return (output(rc, out, err) if rc else "formatted %s" % args["path"]), rc != 0
    with Program(args) as prog:
        rc, out, err = run([QTTC, "fmt", prog.path])
    return (out if rc == 0 else output(rc, out, err)), rc != 0


def tool_build(args):
    with Program(args) as prog:
        rc, out, err = run([QTTC, "build", "--json", prog.path])
    return (out if rc == 0 else output(rc, out, err)), rc != 0


def tool_test(args):
    with Program(args) as prog, tempfile.TemporaryDirectory(prefix="qttc_mcp_") as tmp:
        c_file = os.path.join(tmp, "runner.c")
        exe = os.path.join(tmp, "runner")
        rc, out, err = run([QTTC, "test", prog.path, "-o", c_file])
        if rc != 0:
            return output(rc, out, err), True
        rc, out, err = run([CC, "-std=c99", "-O1", c_file, "-o", exe])
        if rc != 0:
            return "C compiler failed:\n" + output(rc, out, err), True
        rc, out, err = run([exe])
    text = output(rc, out, err)
    if rc not in (0, 1):
        text += "\n(runner stopped with exit code %d: the last test named above trapped)" % rc
    return text, rc != 0


HANDLERS = {
    "qttc_check": tool_check,
    "qttc_sig": lambda a: tool_list("sig", a),
    "qttc_doc": lambda a: tool_list("doc", a),
    "qttc_explain": tool_explain,
    "qttc_fmt": tool_fmt,
    "qttc_build": tool_build,
    "qttc_test": tool_test,
}


def handle(msg):
    method = msg.get("method")
    params = msg.get("params") or {}
    if method == "initialize":
        asked = params.get("protocolVersion")
        version = asked if asked in PROTOCOL_VERSIONS else PROTOCOL_VERSIONS[0]
        return {
            "protocolVersion": version,
            "capabilities": {"tools": {"listChanged": False}},
            "serverInfo": {"name": "qttc", "version": "0.1.0"},
            "instructions": "qtt-lang compiler tools. Read AGENTS.md in the repository for the language rules; "
                            "use qttc_check after every edit and qttc_explain for error codes.",
        }
    if method == "ping":
        return {}
    if method == "tools/list":
        return {"tools": TOOLS}
    if method == "tools/call":
        name = params.get("name")
        if name not in HANDLERS:
            raise LookupError("unknown tool: %s" % name)
        try:
            text, is_error = HANDLERS[name](params.get("arguments") or {})
        except ToolError as e:
            text, is_error = str(e), True
        return {"content": [{"type": "text", "text": text}], "isError": is_error}
    raise NotImplementedError(method)


def main():
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except ValueError:
            reply = {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "parse error"}}
            sys.stdout.write(json.dumps(reply) + "\n")
            sys.stdout.flush()
            continue
        if "id" not in msg:
            continue  # notifications (initialized, cancelled, ...) need no reply
        reply = {"jsonrpc": "2.0", "id": msg["id"]}
        try:
            reply["result"] = handle(msg)
        except NotImplementedError as e:
            reply["error"] = {"code": -32601, "message": "method not found: %s" % e}
        except LookupError as e:
            reply["error"] = {"code": -32602, "message": str(e)}
        except Exception as e:  # keep serving after an unexpected failure
            reply["error"] = {"code": -32603, "message": "internal error: %s" % e}
        sys.stdout.write(json.dumps(reply) + "\n")
        sys.stdout.flush()


if __name__ == "__main__":
    main()
