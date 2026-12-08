# Plan: the four missing pieces for a production server in Kernite

> **Status (2026-12-08): all five steps are done.** Step 0 and the primitives in `d7aa35d`, step 1-2 in `f29bdab`, step 3 in `22a3e26`, step 4 (SHA-1/Base64 in `std/crypto.kn`, `std/ws.kn`, `tests/unit/ws_test.kn`) and step 5 (docs) in the following commits. Deviations from the text below: `WsConn` also carries `frag`/`frag_op` for continuation reassembly; `ws_frame_parse` returns a `WsFrameHead` and `ws_frame_payload` unmasks separately; `ws_upgrade (1 sock) (read req)` was added for servers that already parsed the request; `ws_shutdown` performs the close handshake; `net_tcp_accept` returns a blocking socket even from a non-blocking listener.

Goal: write a real long-running network server (the `de-server` of Desktop
Empires: WebSocket clients, Steam Web API calls over HTTPS, SQLite-like
persistence through `std/db`, run under systemd) in pure Kernite. Everything
stays within the project rules: pure `.kn` code, zero `extern` to third-party C
libraries, strict C99 (`-std=c99 -Wall -Werror -pedantic -O2`), ASan+UBSan
clean, `leaks --atExit` at 0 and a byte-identical bootstrap fixed point.

The four pieces requested are (1) `poll(2)`-based concurrency with
non-blocking sockets, (2) service primitives (`getenv`, `SIGTERM`/`SIGINT`),
(3) a real HTTPS run against `api.steampowered.com` with system roots and
(4) WebSockets (RFC 6455). While designing (1) a prerequisite surfaced, so
the plan has five steps.

## 0. Prerequisite: `DynBuf` of linear elements

**Problem.** `(DynBuf T)` rejects linear `T` ("DynBuf element type must be a
non-linear runtime value type"). A `Socket` is linear, and so is any struct
holding a buffer. Without a container of linear values a server cannot keep
N open connections at all, whatever the polling API looks like. The only
alternative would be an escape hatch (`net_into_fd` / `net_from_fd`) that
turns ownership into plain integers and would silently void the linearity
guarantee the language is about.

**Design.** Allow linear element types in `DynBuf` and restrict the
operations so an element can neither be duplicated nor dropped silently:

| Operation | Non-linear `T` | Linear `T` |
|---|---|---|
| `(dbuf_new T cap)` | ok | ok (the buffer is linear anyway) |
| `(dbuf_push b v)` | copies `v` | **moves** `v` (consumes the variable, like a `(1 x T)` argument) |
| `(dbuf_pop b)` | copy of the last | **moves** the last out (bind with `(let (1 x) ...)`) |
| `(dbuf_take b i)` *(new)* | swap-remove, returns element `i`, O(1) | same, moves it out |
| `(dbuf_get b i)` | copy | **rejected** (E0601: would duplicate a linear value; use `dbuf_take`) |
| `(dbuf_set b i v)` | overwrite | **rejected** (the old element would leak) |
| `(dbuf_clear b)`, `(dbuf_trunc b n)` | ok | **rejected** (elements would leak) |
| `(dbuf_len b)` | ok | ok |
| `(dbuf_free b)` | `free(data)` | `if (len) KN_TRAP(); free(data)` : a non-empty buffer of linear values is a bug |

`dbuf_take` is the "swap-remove" idiom: it moves the last element into slot
`i`. Iterating a table of connections from the last index to the first keeps
every not-yet-visited index stable, which is exactly what an event loop
needs (take `i`, work, push back or drop). The runtime trap in `dbuf_free`
is the only non-static check; it mirrors the existing `KN_TRAP()` policy for
`dbuf_get` out of range. A `(DynBuf T)` is already linear, so nesting
(`(DynBuf (DynBuf U8))`) and `(DynBuf Socket)` fall out of the rule.

Compiler changes: `dbuf_new` type check, `dbuf_push` argument mode (0 = move
when the element is linear), `dbuf_get`/`dbuf_set`/`dbuf_clear`/`dbuf_trunc`
rejection, `dbuf_free` emission, new `dbuf_take` expression plus its C helper
(`_take`, bounds-checked), docs (`AGENTS.md`, README) and the fixed point.

## 1. Non-blocking sockets and `poll(2)`

**Primitives** (in `selfhost/`, emitted only when used; `poll` and `fcntl` are
POSIX.1-2001, already implied by the `_POSIX_C_SOURCE 200112L` the socket
primitives define; new headers `<poll.h>` and `<fcntl.h>`):

| Primitive | Type | C |
|---|---|---|
| `(net_set_nonblocking s on)` | `Socket Bool -> Bool` | `fcntl(F_SETFL, O_NONBLOCK)` |
| `(net_fd s)` | `Socket -> U32` | the descriptor number (`0xFFFFFFFF` if invalid); a non-owning handle only meaningful to `net_poll` |
| `(net_poll fds events timeout_ms)` | `(read (DynBuf U32)) (inout (DynBuf U32)) U32 -> U32` | `poll()`; `events[i]` is the wanted mask in and the ready mask out (1 readable, 2 writable, 4 error/hangup/invalid). Returns the ready count; 0 on timeout or `EINTR`; `0xFFFFFFFF` on error or when the lengths differ; `timeout_ms = 0xFFFFFFFF` waits forever |
| `(net_send_some s data off)` | `Socket (read (DynBuf U8)) U32 -> U32` | one `send()` from offset `off`; bytes written, `0xFFFFFFFE` would block, `0xFFFFFFFF` error/closed |
| `net_recv_buf`, `net_udp_recv_from` | unchanged signature | now return `0xFFFFFFFE` on `EAGAIN`/`EWOULDBLOCK` (would block, or the `SO_RCVTIMEO` timeout expired) instead of the generic `0xFFFFFFFF` |
| `net_tcp_accept` | clears `O_NONBLOCK` on the accepted socket (BSD inherits it) | on a non-blocking listener an invalid `Socket` also means "nothing pending"; the accepted socket is always blocking, call `tcp_set_nonblocking` yourself |

`net_fd` does not break linearity: the integer cannot be read from, written
to or closed; `net_poll` only observes readiness.

**`std/net.kn` API** (single-threaded event loop, no shared state, so no data
races by construction):

```
(struct PollSet linear (fds (DynBuf U32)) (events (DynBuf U32)))
poll_new / poll_free / poll_clear
(poll_add (inout p) (read s Socket) want) -> U32     ; index; want = poll_in | poll_out
(poll_wait (inout p) timeout_ms) -> (Res U32)        ; ready count, Ok 0 on timeout/EINTR
(poll_readable (read p) i) (poll_writable ...) (poll_hangup ...) (poll_ready ...) -> Bool
(tcp_set_nonblocking (inout s) on) -> ResUnit
(tcp_set_timeout_ms ...)                             ; existing net_set_timeout_ms
(enum NbIo (NbDone U32) (NbAgain) (NbClosed) (NbErr ErrCode))
(tcp_recv_nb (inout s) (inout out) max) -> NbIo      ; NbDone n / NbClosed on EOF / NbAgain
(tcp_send_nb (inout s) (read data) off) -> NbIo      ; NbDone bytes_sent
(tcp_accept_nb (inout l)) -> (Res Socket)            ; Err ErrEof = nothing pending
tcp_recv_chunk / udp_recv_from                       ; map 0xFFFFFFFE to Err ErrTimeout (new ErrCode)
```

Connections are kept by the application in a `(DynBuf Conn)` where `Conn`
is its own linear struct (socket, read buffer, write queue, protocol state),
using step 0. `examples/poll_echo_server.kn` shows the idiom: rebuild the
`PollSet` from the table, wait, iterate the table backwards with
`dbuf_take`, process, push back or close.

Tests: `tests/unit/poll_test.kn` (in-process loopback: one non-blocking
listener, several clients connected at once, echo served by one loop, `poll`
timeout, hangup detection, `NbAgain` on an empty non-blocking socket) plus
linearity negatives for the new `DynBuf` rules.

## 2. Service primitives: environment and signals

**Primitives:**

| Primitive | Type | Notes |
|---|---|---|
| `(os_getenv name out)` | `(read (DynBuf U8)) (inout (DynBuf U8)) -> Bool` | ISO C99 `getenv`; appends the value, false when unset |
| `(os_signal_watch mask)` | `U32 -> Bool` | `sigaction` (POSIX) for bit 1 `SIGINT`, 2 `SIGTERM`, 4 `SIGHUP`; bit 8 ignores `SIGPIPE` (a server writing to a closed socket must not die). The handler only ORs its bit into a `static volatile sig_atomic_t` |
| `(os_signal_pending)` | `-> U32` | the mask so far, not cleared |
| `(os_signal_take)` | `-> U32` | returns and clears the mask |
| `(os_signal_raise which)` | `U32 -> Bool` | ISO C99 `raise`, for tests and self-restart |

Handlers do nothing but set a flag; the server loop checks it after every
`poll_wait`. `net_poll` returns 0 on `EINTR` so a signal wakes the loop
immediately. The blocking primitives keep retrying on `EINTR` (so a
blocking server must use a timeout or `poll` to notice).

**`std/env.kn`:** `env_get`, `env_get_str`, `env_has`, `env_get_or`,
`env_get_u32`, `env_get_bool`; `sig_int`/`sig_term`/`sig_hup`/`sig_pipe_ignore`
constants, `sig_watch`, `sig_watch_shutdown` (INT+TERM+ignore PIPE),
`sig_pending`, `sig_shutdown_requested`, `sig_take`, `sig_raise`. Test:
`tests/unit/env_test.kn` (`PATH`, unset name, numeric/boolean parsing, raise
`SIGTERM` and observe the flag, take clears it).

## 3. Real HTTPS against `api.steampowered.com`

`https_get` with `certpool_add_system_roots` already succeeds against
`https://api.steampowered.com/ISteamWebAPIUtil/GetServerInfo/v1/` (HTTP 200,
`x509 = 0`, 128 roots from `/etc/ssl/cert.pem`, about 0.9 s). The work is to
make that verifiable and to close the gaps a service hits:

* a `tests/live/` program that performs the Steam call (and a couple of
  reference TLS 1.3 hosts), run by `tests/run_tests.sh` only when
  `KERNITE_LIVE=1` (network tests are opt-in so the suite stays
  deterministic), also run once under ASan+UBSan and `leaks`;
* `certpool_add_system_roots` also honours `SSL_CERT_FILE` (step 2's
  `os_getenv`) and `/etc/ssl/ca-bundle.pem` (openSUSE);
* `https_get_system`/`https_request` convenience for callers without a pool;
* whatever the live run reveals (none expected: the handshake, SNI,
  Content-Length/chunked and gzip paths are already exercised).

## 4. WebSockets: `std/ws.kn` (RFC 6455)

Dependencies: `std/http` (handshake messages), `std/crypto` (new SHA-1 for
`Sec-WebSocket-Accept`, CSPRNG for client masks and keys; Base64 moves from
`std/x509` to `std/crypto` so `ws` does not pull the PKI stack), `std/net`.

Handshake: `ws_accept_key`, `ws_client_request` (random 16-byte key),
`ws_check_server_response`, `ws_server_check_request`, `ws_server_response`.
Frame codec (pure, buffer-to-buffer): `ws_frame_write (inout out) opcode fin
(read payload) masked mask_key`, `ws_frame_parse (read buf) off (inout
payload) -> WsParse` (`WsNeedMore` / `WsFrame hdr consumed` / `WsBad`), with
7/16/64-bit lengths (64-bit limited to the caller's maximum), RSV = 0,
masking rules per side, control frames at most 125 bytes and never
fragmented, continuation reassembly, UTF-8 validation of text (1007).

Connection: `(struct WsConn linear (sock Socket) (rbuf (DynBuf U8)) (is_client
Bool) (close_sent Bool) (close_received Bool))`, `ws_connect` (ws://host:port
over `std/net`), `ws_accept` (takes a freshly accepted `Socket`),
`ws_send_text` / `ws_send_binary` / `ws_send_ping` / `ws_send_pong` /
`ws_send_close code reason`, `ws_recv (inout c) max_len -> (Res WsEvent)`
(blocking; auto-pong; answers Close once), and the event-loop entry points
`ws_feed (inout c) (read bytes)` + `ws_next (inout c) max_len -> (Res (Opt
WsEvent))` so a poll loop can drive many connections. `(enum WsEvent linear
(WsText (DynBuf U8)) (WsBinary (DynBuf U8)) (WsPing (DynBuf U8)) (WsPong (DynBuf
U8)) (WsClosed U32))`. `ws_close` frees everything.

Tests: `tests/unit/ws_test.kn`: the RFC 6455 §4.2.2 accept-key vector, every
§5.7 example frame (unmasked/masked "Hello", fragmented text, 256-byte and
64 KiB binary), masking round trips, protocol-error rejections, a loopback
client/server exchange (text, binary, ping/pong, close handshake) and SHA-1
test vectors.

## Order and verification

0. `DynBuf` of linear elements + `dbuf_take` (compiler) and the primitives of
   steps 1 and 2 (compiler); regenerate the seed in two stages and verify
   the fixed point with `./bootstrap.sh`. One commit.
1. `std/net.kn` poll API, `examples/poll_echo_server.kn`, `poll_test.kn`.
2. `std/env.kn`, `env_test.kn`.
3. Live HTTPS program and `run_tests.sh` opt-in group, `SSL_CERT_FILE`.
4. SHA-1 and Base64 in `std/crypto.kn`, `std/ws.kn`, `ws_test.kn`.
5. `std/README.md`, `README.md`, `AGENTS.md`, `llms.txt`.

Every step: `tests/run_tests.sh` on `build/stage2`, the same suite with
ASan+UBSan (compiler and programs instrumented), strict warnings
(`-Wextra -Wconversion -Wsign-conversion -Wstrict-prototypes
-Wold-style-definition -Werror`) and `leaks --atExit` on the new runners.
Commits are local only (no push).

## Non-goals (for now)

Threads (the loop is single-threaded by design), `kqueue`/`epoll` (`poll` is
portable and enough for thousands of sockets), IPv6, TLS over WebSocket
(`wss://` needs a transport abstraction over `TlsConn`; the frame codec and
handshake are transport-independent and ready for it), permessage-deflate,
HTTP keep-alive and TLS 1.2.
