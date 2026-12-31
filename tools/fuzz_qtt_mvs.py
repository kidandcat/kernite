#!/usr/bin/env python3
"""Deterministic seed-reproducible fuzzer for Kernite's QTT/MVS kernel and C99 backend.

Exercises four complementary engines:
  - valid:   type-, linearity-, borrow-, and lifetime-correct programs (must pass
             check, build, strict C99 compile, and execute with exit code 0)
  - invalid: adversarial QTT/MVS/escape/defer/generic/logic violations wrapped in
             rich CFG contexts (must be rejected cleanly; rc==0 is a soundness bug)
  - mutate:  AST/S-expr + token + byte mutator over corpus + generated seeds
             (must never crash kernc; surviving mutants must build, compile as
             strict C99, and run safely without ASan/UBSan errors or signals)
  - kernel:  dependent kernel (inductive, universes, imp/metas, Eq/Lt, termination,
             deep normalization, and proof-to-runtime boundary)

Standard library only. Every (mode, index) derives its own SHA-256 sub-seed from
--seed so results are 100% reproducible regardless of --jobs.
"""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import dataclasses
import hashlib
import json
import os
from pathlib import Path
import random
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
from typing import Callable, Optional


REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_KERNC = REPO_ROOT / "build" / "stage2"

# Keywords / dangerous primitives avoided when executing mutated corpus programs
UNSAFE_EXEC_TOKENS = (
    "os_exec",
    "io_open_write",
    "io_open_append",
    "io_open_rw",
    "io_remove",
    "io_rename",
    "io_truncate",
    "io_mkdir",
    "fs_write",
    "fs_remove",
    "fs_rename",
    "net_",
    "tcp_",
    "udp_",
    "https_",
    "http_get",
    "http_post",
    "http_put",
    "http_delete",
    "dns_query",
    "sig_raise",
    "mmap_open",
)

SANITIZER_MARKERS = (
    "AddressSanitizer",
    "UndefinedBehaviorSanitizer",
    "LeakSanitizer",
    "runtime error:",
    "ERROR: ",
    "SUMMARY: AddressSanitizer",
    "SUMMARY: UndefinedBehaviorSanitizer",
    "SEGV on unknown address",
)

C_KEYWORDS = (
    "switch",
    "default",
    "register",
    "volatile",
    "extern",
    "inline",
    "restrict",
    "sizeof",
    "typedef",
    "union",
    "goto",
)

TRAP_EXIT_CODE = 77


def sub_seed(base_seed: int, mode: str, index: int) -> int:
    h = hashlib.sha256(f"{base_seed}:{mode}:{index}".encode("utf-8")).digest()
    return int.from_bytes(h[:8], "big")


def has_sanitizer_error(text: str) -> bool:
    for m in SANITIZER_MARKERS:
        if m in text:
            return True
    return False


def is_crash_rc(rc: int) -> bool:
    return rc < 0 or rc >= 128


def indent_block(lines: list[str], spaces: int) -> str:
    pad = " " * spaces
    return "\n".join(pad + ln if ln else "" for ln in lines)


# =============================================================================
# Shared preamble helpers for generated standalone programs
# =============================================================================

BASE_PREAMBLE = """
(struct Pt (px U32) (py U32))
(struct Pair2 (pa U32) (pb U32))
(struct ResBox linear (rid U32) (rbuf (DynBuf U32)))
(struct DualBuf linear (da (DynBuf U32)) (db (DynBuf U32)))
(enum Tag (TZero) (TOne U32) (TTwo U32 U32))
(enum LinE linear (LEmpty U32) (LBuf (DynBuf U32)) (LBox ResBox))
(struct (GPair A B) (fst A) (snd B))
(enum (GOpt T) (GSome T) (GNone))
(enum (GRes T E) (GOk T) (GErr E))
(struct (Clo E) (env E) (code (Fn ((inout E) U32) U32)))
(const C_LIM U32 8)
(const C_BIG U64 0x0000_0001_0000_0005)
(const C_NEG I32 -7)

(fn resbox_new (params (w id U32) (w v U32)) (ret ResBox)
  (body
    (let (1 b) (dbuf_new U32 4))
    (dbuf_push b v)
    (return (ResBox :rbuf b :rid id))))

(fn resbox_free (params (1 r ResBox)) (ret U32)
  (body
    (unpack r (:rid id :rbuf b))
    (let (w n) (dbuf_len b))
    (var acc U32 id)
    (if (gt32 n 0) (then (assign acc (add32 acc (dbuf_get b 0)))))
    (dbuf_free b)
    (return acc)))

(fn resbox_read_sum (params (read r ResBox)) (ret U32)
  (body
    (var acc U32 (get r rid))
    (let (w n) (dbuf_len (read (field r rbuf))))
    (for (i 0..n)
      (assign acc (add32 acc (dbuf_get (read (field r rbuf)) i))))
    (return acc)))

(fn resbox_push (params (inout r ResBox) (w v U32)) (ret Unit)
  (body
    (dbuf_push (inout (field r rbuf)) v)
    (set! r rid (add32 (get r rid) 1))))

(fn dual_new (params) (ret DualBuf)
  (body
    (return (DualBuf :da (dbuf_new U32 4) :db (dbuf_new U32 4)))))

(fn dual_free (params (1 d DualBuf)) (ret U32)
  (body
    (unpack d (a b))
    (let (w s) (add32 (dbuf_len a) (dbuf_len b)))
    (dbuf_free a)
    (dbuf_free b)
    (return s)))

(fn buf_push_pair (params (inout a (DynBuf U32)) (inout b (DynBuf U32)) (w v U32)) (ret Unit)
  (body
    (dbuf_push a v)
    (dbuf_push b (add32 v 1))))

(fn buf_read_and_push (params (read a (DynBuf U32)) (inout b (DynBuf U32))) (ret U32)
  (body
    (let (w n) (dbuf_len a))
    (dbuf_push b n)
    (return n)))

(fn take_buf (params (1 b (DynBuf U32))) (ret U32)
  (body
    (let (w n) (dbuf_len b))
    (dbuf_free b)
    (return n)))

(fn id_buf (params (1 b (DynBuf U32))) (ret (DynBuf U32))
  (body (return b)))

(fn u32_inc (params (w x U32)) (ret U32)
  (body (return (add32 x 1))))

(fn u32_bump_io (params (inout x U32) (w d U32)) (ret Unit)
  (body (let (w _z) (add32 x d))))

(fn u32_pair_io (params (inout a U32) (inout b U32)) (ret Unit)
  (body (let (w _z) (add32 a b))))

(fn pt_bump (params (inout p Pt) (w dx U32)) (ret Unit)
  (body
    (set! p px (add32 (get p px) dx))
    (set! p py (add32 (get p py) 1))))

(fn clo_step_u32 (params (inout e U32) (w x U32)) (ret U32)
  (body (return (add32 e x))))

(fn clo_step_buf (params (inout b (DynBuf U32)) (w x U32)) (ret U32)
  (body
    (dbuf_push b x)
    (return (dbuf_len b))))

(fn pick_slice (params (w a (Slice U32)) (w b (Slice U32)) (w take_a Bool)) (ret (Slice U32))
  (body
    (if take_a (then (return a)) (else (return b)))))

(fn slice_sum (params (w s (Slice U32))) (ret U32)
  (body
    (var acc U32 0)
    (for (i 0.. (slice_len s))
      (assign acc (add32 acc (slice_get s i))))
    (return acc)))

(fn slicemut_fill (params (w sm (SliceMut U32)) (w v U32)) (ret Unit)
  (body
    (for (i 0.. (slice_len sm))
      (slice_set sm i (add32 v i)))))

(fn slicemut_fill_keep (params (w sm (SliceMut U32)) (w v U32)) (ret (SliceMut U32))
  (body
    (for (i 0.. (slice_len sm))
      (slice_set sm i (add32 v i)))
    (return sm)))

(fn slice_alias_pair (params (w s (Slice U32)) (inout b (DynBuf U32))) (ret U32)
  (body
    (dbuf_push b 1)
    (return (slice_len s))))

(fn sm_alias_pair (params (w sm (SliceMut U32)) (inout b (DynBuf U32))) (ret U32)
  (body
    (dbuf_push b 1)
    (return (slice_len sm))))

(fn res_maybe_fail (params (w x U32)) (ret (GRes U32 U32))
  (body
    (if (eq32 x 0)
      (then (return (GErr 7)))
      (else (return (GOk (add32 x 10)))))))

(fn res_buf_maybe (params (w fail Bool)) (ret (GRes (DynBuf U32) U32))
  (body
    (if fail
      (then (return (GErr 9)))
      (else
        (let (1 b) (dbuf_new U32 4))
        (dbuf_push b 42)
        (return (GOk b))))))

(fn log_ch (params (inout log (DynBuf U8)) (w ch U8)) (ret Unit)
  (body (dbuf_push log ch)))

(fn log_eq_4 (params (read log (DynBuf U8)) (w a U8) (w b U8) (w c U8) (w d U8)) (ret Bool)
  (body
    (if (ne32 (dbuf_len log) 4) (then (return false)))
    (return (andb (eq8 (dbuf_get log 0) a)
            (andb (eq8 (dbuf_get log 1) b)
            (andb (eq8 (dbuf_get log 2) c)
                  (eq8 (dbuf_get log 3) d)))))))

(fn (g_id T) (params (~ x T)) (ret T)
  (body (return x)))

(fn (g_swap A B) (params (~ p (GPair A B))) (ret (GPair B A))
  (body
    (unpack p (a b))
    (return (GPair b a))))

(fn (g_len T) (params (read b (DynBuf T))) (ret U32)
  (body (return (dbuf_len b))))

(fn (g_apply T) (params (w x T) (w f (Fn (T) T))) (ret T)
  (body (return (f x))))

(fn (g_pair_io T) (params (inout a T) (inout b T)) (ret Unit)
  (body (let (w _t) 0)))

(fn (g_w_drop T) (params (w x T)) (ret U32)
  (body (return 0)))

(fn (g_res_val T) (params (~ r (GRes T U32)) (~ d T)) (ret T)
  (body
    (match r
      ((GOk v) (return v))
      ((GErr _) (return d)))))
""".strip()


# =============================================================================
# Engine 1: Valid program generator (type/QTT/MVS/defer/generic/control-flow)
# =============================================================================

def gen_valid(rng: random.Random) -> str:
    # Pick 2 to 5 independent scenario functions composed into main()
    # plus occasional C-keyword / hyphenated local names for c_ident_span hygiene.
    def maybe_ident(base: str) -> str:
        r = rng.random()
        if r < 0.15:
            return f"{base}-{rng.randint(1, 9)}"
        if r < 0.25:
            return f"{rng.choice(C_KEYWORDS)}_{rng.randint(1, 99)}"
        return base

    scenarios: list[tuple[str, str]] = []

    def sc_generics_and_drop_glue(idx: int) -> tuple[str, str]:
        n_items = rng.randint(0, 6)
        k_val = rng.randint(1, 100)
        v_name = maybe_ident("gp")
        use_named = rng.choice([True, False])
        use_explicit = rng.choice([True, False])
        use_fn_val = rng.choice([True, False])
        ctor = (
            f"(GPair :snd {k_val} :fst (dbuf_new U8 4))"
            if use_named
            else f"(GPair (dbuf_new U8 4) {k_val})"
        )
        id_call = f"((g_id U32) {k_val})" if use_explicit else f"(g_id {k_val})"
        fn_line = ""
        fn_check = "true"
        if use_fn_val:
            fn_line = f"""
    (let (w idfn) (@ g_id U32))
    (let (w fval) (g_apply {k_val} idfn))"""
            fn_check = f"(eq32 fval {k_val})"
        body = f"""
(fn sc_{idx} (params) (ret U32)
  (body
    (let (1 {v_name}) {ctor})
    (let (1 sw) (g_swap {v_name}))
    (unpack sw (:fst num :snd bytes))
    (defer (dbuf_free bytes))
    (dbuf_push bytes 'k')
    (let (w b_len) (g_len (read bytes)))
    (let (w idv) {id_call})
    {fn_line}
    (let (w opt_v (GOpt U32)) GNone)
    (let (w opt_s (GOpt U32)) (GSome idv))
    (var osum U32 0)
    (match opt_v
      ((GSome v) (assign osum (add32 osum v)))
      (GNone))
    (match opt_s
      ((GSome v) (assign osum (add32 osum v)))
      (GNone))
    ; Linear DynBuf drop glue (remaining items freed on dbuf_free)
    (let (1 boxes) (dbuf_new ResBox 4))
    (defer (dbuf_free boxes))
    (for (i 0..{n_items})
      (dbuf_push boxes (resbox_new i (add32 i 10))))
    (var popped_ok Bool true)
    (if (gt32 (dbuf_len boxes) 0)
      (then
        (let (1 one) (dbuf_take boxes 0))
        (let (w _rv) (resbox_free one))
        (assign popped_ok (eq32 (dbuf_len boxes) {max(0, n_items - 1)}))))
    ; Generic linear enum GOpt wrapping DynBuf
    (let (1 ob (GOpt (DynBuf U32))) (GSome (dbuf_new U32 2)))
    (match ob
      ((GSome inner)
        (dbuf_push inner 77)
        (let (w _il) (take_buf inner)))
      (GNone))
    (let (w r1 (GRes U64 U32)) (GOk C_BIG))
    (let (w r2 (GRes U64 U32)) (GErr 3))
    (let (w rv1) (g_res_val r1 0))
    (let (w rv2) (g_res_val r2 5))
    (if (andb (eq32 num {k_val})
        (andb (eq32 b_len 1)
        (andb (eq32 osum {k_val})
        (andb {fn_check}
        (andb popped_ok
        (andb (eq64 rv1 C_BIG) (eq64 rv2 5)))))))
      (then (return 0))
      (else (return 1)))))
"""
        return f"sc_{idx}", body

    def sc_defer_lifo_and_try(idx: int) -> tuple[str, str]:
        fail_first = rng.choice([True, False])
        use_loop = rng.choice([True, False])
        a_ch = rng.choice(["'A'", "'P'", "'X'"])
        b_ch = rng.choice(["'B'", "'Q'", "'Y'"])
        c_ch = rng.choice(["'C'", "'R'", "'Z'"])
        d_ch = rng.choice(["'D'", "'S'", "'W'"])
        x_val = 0 if fail_first else rng.randint(1, 20)
        # Helper inside scenario to test defer LIFO on try failure & success
        helper_name = f"sc_{idx}_try"
        # Expected order:
        # fail_first: outer A, inner B -> try fails -> B then A (2 bytes)
        # success: outer A, inner B, after-try C -> C, B, A (3 bytes)
        # plus trailing D before helper? We record D before calling helper so len is 4 or 3!
        exp_len = 3 if fail_first else 4
        loop_snippet = ""
        loop_check = "true"
        if use_loop:
            iters = rng.randint(3, 6)
            skip_i = rng.randint(0, iters - 2)
            stop_i = iters - 1
            loop_snippet = f"""
    (let (1 llog) (dbuf_new U8 16))
    (defer (dbuf_free llog))
    (var lacc U32 0)
    (for (i 0..{iters})
      (let (1 tmp) (dbuf_new U32 2))
      (defer (dbuf_free tmp) (log_ch (inout llog) 'L'))
      (dbuf_push tmp i)
      (if (eq32 i {skip_i}) (then (continue)))
      (if (eq32 i {stop_i}) (then (break)))
      (assign lacc (add32 lacc (dbuf_get tmp 0))))"""
            exp_runs = stop_i + 1
            loop_check = f"(eq32 (dbuf_len llog) {exp_runs})"
        # Check exact LIFO order of log
        if fail_first:
            ord_check = (
                f"(andb (eq32 (dbuf_len log) 3) "
                f"(andb (eq8 (dbuf_get log 0) {d_ch}) "
                f"(andb (eq8 (dbuf_get log 1) {b_ch}) "
                f"(eq8 (dbuf_get log 2) {a_ch}))))"
            )
        else:
            ord_check = (
                f"(andb (eq32 (dbuf_len log) 4) "
                f"(andb (eq8 (dbuf_get log 0) {d_ch}) "
                f"(andb (eq8 (dbuf_get log 1) {c_ch}) "
                f"(andb (eq8 (dbuf_get log 2) {b_ch}) "
                f"(eq8 (dbuf_get log 3) {a_ch})))))"
            )
        body = f"""
(fn {helper_name} (params (w x U32) (inout log (DynBuf U8))) (ret (GRes U32 U32))
  (body
    (let (1 b1) (dbuf_new U32 4))
    (defer (dbuf_free b1) (log_ch (inout log) {a_ch}))
    (dbuf_push b1 1)
    (let (1 b2) (dbuf_new U32 4))
    (defer (dbuf_free b2) (log_ch (inout log) {b_ch}))
    (dbuf_push b2 2)
    (try v (res_maybe_fail x))
    (let (1 b3) (dbuf_new U32 4))
    (defer (dbuf_free b3) (log_ch (inout log) {c_ch}))
    (return (GOk (add32 v (add32 (dbuf_len b1) (dbuf_len b2)))))))

(fn sc_{idx} (params) (ret U32)
  (body
    (let (1 log) (dbuf_new U8 16))
    (defer (dbuf_free log))
    (log_ch (inout log) {d_ch})
    (let (w r) ({helper_name} {x_val} (inout log)))
    (var rok Bool false)
    (match r
      ((GOk v) (assign rok (eq32 v {0 if fail_first else x_val + 12})))
      ((GErr e) (assign rok (andb (eq32 e 7) {'true' if fail_first else 'false'}))))
    ; Test shadowing with defer
    (let (1 sh) (dbuf_new U32 2))
    (defer (dbuf_free sh))
    (dbuf_push sh 1)
    (let (1 sh) (dbuf_new U32 2))
    (defer (dbuf_free sh))
    (dbuf_push sh 2)
    (dbuf_push sh 3)
    ; Test try with linear payload + cleanup
    (let (1 res_lin) (res_buf_maybe {'true' if fail_first else 'false'}))
    (var lin_ok Bool false)
    (match res_lin
      ((GOk lb) (assign lin_ok (eq32 (take_buf lb) 1)))
      ((GErr e) (assign lin_ok (eq32 e 9))))
    {loop_snippet}
    (let (w _exp) {exp_len})
    (if (andb rok (andb lin_ok (andb (eq32 (dbuf_len sh) 2) (andb {ord_check} {loop_check}))))
      (then (return 0))
      (else (return 1)))))
"""
        return f"sc_{idx}", body

    def sc_mvs_borrows_and_at(idx: int) -> tuple[str, str]:
        n = rng.randint(2, 6)
        extra = rng.randint(1, 50)
        bname = maybe_ident("conns")
        body = f"""
(fn sc_{idx} (params) (ret U32)
  (body
    (let (1 {bname}) (dbuf_new ResBox 4))
    (defer (dbuf_free {bname}))
    (for (i 0..{n})
      (dbuf_push {bname} (resbox_new i (add32 i {extra}))))
    ; In-place mutation via (at buf i) and disjoint struct fields
    (for (i 0.. (dbuf_len {bname}))
      (resbox_push (inout (at {bname} i)) 5)
      (dbuf_push (inout (field (at {bname} i) rbuf)) 6))
    (let (w m0) (resbox_read_sum (read (at {bname} 0))))
    ; Scoped dbuf_borrow_mut & nested dbuf_borrow_read with defer inside
    (dbuf_borrow_mut {bname} 0 rx
      (let (1 tmp) (dbuf_new U32 2))
      (defer (dbuf_free tmp))
      (dbuf_push tmp 99)
      (set! rx rid (add32 (get rx rid) (dbuf_get tmp 0))))
    (var rsum U32 0)
    (dbuf_borrow_read {bname} 0 r1
      (dbuf_borrow_read {bname} 1 r2
        (assign rsum (add32 (get r1 rid) (get r2 rid)))))
    ; Disjoint fields of DualBuf in a single call
    (let (1 dual) (dual_new))
    (buf_push_pair (inout (field dual da)) (inout (field dual db)) 10)
    (let (w _rp) (buf_read_and_push (read (field dual da)) (inout (field dual db))))
    (let (w dlen) (dual_free dual))
    ; Explicit closure with linear env
    (let (1 cl) (Clo (dbuf_new U32 4) clo_step_buf))
    (let (w code) (get cl code))
    (let (w cn1) (code (inout (field cl env)) 11))
    (let (w cn2) (code (inout (field cl env)) 22))
    (unpack cl (cenv _cc))
    (dbuf_free cenv)
    ; Expected: m0 = 1 + (extra + 5 + 6), after borrow rx.rid = 1 + 99 = 100, r2.rid = 2
    ; dlen = 1 + 2 = 3, cn1 = 1, cn2 = 2
    (if (andb (eq32 m0 {1 + extra + 11})
        (andb (eq32 rsum 102)
        (andb (eq32 dlen 3)
        (andb (eq32 cn1 1) (eq32 cn2 2)))))
      (then (return 0))
      (else (return 1)))))
"""
        return f"sc_{idx}", body

    def sc_slices_and_split(idx: int) -> tuple[str, str]:
        length = rng.randint(4, 24)
        mid = rng.randint(1, length - 1)
        body = f"""
(fn sc_{idx} (params) (ret U32)
  (body
    (let (1 b1) (dbuf_new U32 {length}))
    (defer (dbuf_free b1))
    (dbuf_resize (inout b1) {length} 0)
    (for (i 0..{length})
      (dbuf_set b1 i (add32 i 1)))
    (let (w s_full) (dbuf_as_slice (read b1)))
    (let (w s_sub) (slice_sub s_full 1 {length - 2}))
    (let (w sum_before) (slice_sum s_sub))
    ; Split mut into disjoint left/right halves with defer inside split
    (let (w sm) (dbuf_as_slice_mut (inout b1)))
    (var lsum U32 0)
    (var rsum U32 0)
    (slice_split_mut sm {mid} left right
      (let (1 scratch) (dbuf_new U32 2))
      (defer (dbuf_free scratch))
      (dbuf_push scratch 10)
      (let (w left2) (slicemut_fill_keep left 10))
      (let (w right2) (slicemut_fill_keep right 100))
      (assign lsum (slice_sum (slice_mut_to_read left2)))
      (assign rsum (slice_sum (slice_mut_to_read right2))))
    ; Mutate b1 AFTER slice_split_mut finishes (old views not used again)
    (dbuf_push b1 777)
    ; Test slice invalidation in a loop when outer slice is NOT used inside loop
    (let (1 b2) (dbuf_new U32 4))
    (defer (dbuf_free b2))
    (dbuf_push b2 5)
    (let (w s2) (dbuf_as_slice (read b2)))
    (let (w first2) (slice_get s2 0))
    (for (k 0..3)
      (if (eq32 k 1) (then (dbuf_push b2 k) (continue)))
      (if (eq32 k 2) (then (dbuf_push b2 k) (break))))
    ; Multi-root pick_slice helper
    (let (w pa) (dbuf_as_slice (read b1)))
    (let (w pb) (dbuf_as_slice (read b2)))
    (let (w pk) (pick_slice pa pb false))
    (let (w pkv) (slice_get pk 0))
    ; Expected sums
    (let (w exp_before) {sum(range(2, length))})
    (let (w exp_l) {sum(10 + i for i in range(mid))})
    (let (w exp_r) {sum(100 + i for i in range(length - mid))})
    (if (andb (eq32 sum_before exp_before)
        (andb (eq32 lsum exp_l)
        (andb (eq32 rsum exp_r)
        (andb (eq32 first2 5)
        (andb (eq32 pkv 5) (eq32 (dbuf_len b2) 3))))))
      (then (return 0))
      (else (return 1)))))
"""
        return f"sc_{idx}", body

    def sc_ints_control_flow_and_arrays(idx: int) -> tuple[str, str]:
        use_break = rng.choice([True, False])
        k_idx = rng.randint(0, 5)
        vname = maybe_ident("acc")
        loop_kind = rng.choice(["while", "for_range", "for_fin"])
        # Build arithmetic edge checks (all total, zero UB)
        body = f"""
(fn sc_{idx} (params) (ret U32)
  (body
    (local arr (Array 4 U32) 0)
    (for (i 4)
      (arr_set arr i (add32 (fin_to_u32 i) 1)))
    (var idx U32 {k_idx})
    (var got U32 0)
    (let (w nidx Nat) (u32_to_nat idx))
    (if_lt (h nidx 4)
      (then (assign got (arr_get arr nidx h)))
      (else (assign got 99)))
    ; Integer edge ops (div/mod trap on 0; shifts and MIN/-1 stay total, zero UB)
    (let (w d0) (div32 42 5))
    (let (w m0) (mod32 42 5))
    (let (w sh_big) (shl32 1 32))
    (let (w sh_r) (shr32 0xFFFF_FFFF 40))
    (let (w min32 I32) -2147483648)
    (let (w neg1 I32) -1)
    (let (w sdiv_ov) (divi32 min32 neg1))
    (let (w smod_ov) (modi32 min32 neg1))
    (let (w sshr_neg) (shri32 -5 40))
    (let (w min64 I64) -9223372036854775808)
    (let (w neg1_64 I64) -1)
    (let (w sdiv64_ov) (divi64 min64 neg1_64))
    (let (w smod64_ov) (modi64 min64 neg1_64))
    (let (w _u16) (add16 (cast U16 65535) 1))
    (let (w _u8) (add8 (cast U8 255) 1))
    (let (w fits_ok) (andb (fits U8 255) (notb (fits U8 256))))
    (let (w _c) (divf64 1.0 0.0))
    ; Control flow with enum match + optional break/continue + nested ANF
    (var {vname} U32 0)
    (var tg Tag TZero)
    (if (eq32 (mod32 idx 2) 0)
      (then (assign tg (TOne 3)))
      (else (assign tg (TTwo 2 4))))
    (match tg
      (TZero (assign {vname} 0))
      ((TOne a) (assign {vname} (mul32 a 2)))
      ((TTwo a b) (assign {vname} (add32 a b))))
    (var cnt U32 0)
    {'(var wi U32 0) (while (lt32 wi 5) (assign wi (add32 wi 1)) (if (eq32 wi 2) (then (continue))) ' + ('(if (eq32 wi 4) (then (break)))' if use_break else '') + ' (assign cnt (add32 cnt 1)))' if loop_kind == 'while' else '(for (j 0..5) (if (eq32 j 1) (then (continue))) ' + ('(if (eq32 j 4) (then (break)))' if use_break else '') + ' (assign cnt (add32 cnt 1)))'}
    ; Mutate var after if_lt in a separate check (no stale proof used)
    (var mv U32 1)
    (let (w nmv Nat) (u32_to_nat mv))
    (if_lt (h2 nmv 4)
      (then
        (assign mv (arr_get arr nmv h2)))
      (else))
    (let (w exp_got) {k_idx + 1 if k_idx < 4 else 99})
    (let (w exp_cnt) {(2 if use_break else 4) if loop_kind == 'while' else (3 if use_break else 4)})
    (if (andb (eq32 got exp_got)
        (andb (eq32 d0 8)
        (andb (eq32 m0 2)
        (andb (eq32 sh_big 0)
        (andb (eq32 sh_r 0)
        (andb (eqi32 sdiv_ov min32)
        (andb (eqi32 smod_ov 0)
        (andb (eqi32 sshr_neg -1)
        (andb (eqi64 sdiv64_ov min64)
        (andb (eqi64 smod64_ov 0)
        (andb fits_ok
        (andb (eq32 {vname} 6) (andb (eq32 mv 2) (eq32 cnt exp_cnt))))))))))))))
      (then (return 0))
      (else (return 1)))))
"""
        return f"sc_{idx}", body

    def sc_lin_enum_and_setf(idx: int) -> tuple[str, str]:
        tag = rng.randint(1, 50)
        use_buf = rng.choice([True, False])
        use_box = rng.choice([True, False])
        if use_box:
            mk = f"(LBox (resbox_new {tag} 7))"
            exp = tag + 7
        elif use_buf:
            mk = "(LBuf (dbuf_new U32 4))"
            exp = 0
        else:
            mk = f"(LEmpty {tag})"
            exp = tag
        body = f"""
(fn sc_{idx} (params) (ret U32)
  (body
    (let (1 e) {mk})
    (var got U32 0)
    (match e
      ((LEmpty v) (assign got v))
      ((LBuf b) (assign got (take_buf b)))
      ((LBox bx) (assign got (resbox_free bx))))
    ; Functional update (setf) on linear struct + mutable field set!
    (let (1 r0) (resbox_new 5 10))
    (let (1 r1) (setf r0 rid 20))
    (set! r1 rid 30)
    (let (w rv) (resbox_free r1))
    ; Generic linear enum GRes matched exhaustively
    (let (1 gr (GRes ResBox U32)) (GOk (resbox_new 1 2)))
    (var grv U32 0)
    (match gr
      ((GOk bx2) (assign grv (resbox_free bx2)))
      ((GErr ec) (assign grv ec)))
    ; Zero-initialized secret + secure_zero on POD / array / dbuf
    (let (1 sbuf) (dbuf_new (Secret U8) 8))
    (defer (dbuf_free sbuf))
    (dbuf_push sbuf (secret_wrap (cast U8 42)))
    (secure_zero sbuf)
    (let (w s7 (Secret U64)) (secret_wrap (cast U64 7)))
    (local sarr (Array 4 (Secret U64)) s7)
    (secure_zero sarr)
    (let (w _s123 (Secret U32)) (secret_wrap 123))
    (var sn (Secret U32) _s123)
    (secure_zero sn)
    (let (w _de) (secret_declassify sn))
    ; Value struct setf + Pt inout
    (let (1 pt) (Pt :py 2 :px 1))
    (pt_bump (inout pt) 9)
    (let (w pt2) (setf pt px 50))
    (if (andb (eq32 got {exp})
        (andb (eq32 rv 40)
        (andb (eq32 grv 3)
        (andb (eq32 (get pt2 px) 50) (eq32 (get pt2 py) 3)))))
      (then (return 0))
      (else (return 1)))))
"""
        return f"sc_{idx}", body

    def sc_thread_scope_and_chan(idx: int) -> tuple[str, str]:
        cap = rng.randint(1, 4)
        nmsg = rng.randint(2, 6)
        body = f"""
(fn sc_{idx} (params) (ret U32)
  (body
    (let (1 data) (dbuf_new U32 8))
    (defer (dbuf_free data))
    (for (i 0..4) (dbuf_push data (add32 i 1)))
    (var s1 U32 0)
    (var s2 U32 0)
    (thread_scope ((read data))
      (let (1 h1) (scope_spawn g_len (read data)))
      (let (1 h2) (scope_spawn g_len (read data)))
      (assign s1 (thread_join h1))
      (assign s2 (thread_join h2)))
    ; Bounded channel with linear DynBuf payload, plus close draining remaining item
    (let (1 cp) (chan_new (DynBuf U32) {cap}))
    (unpack cp (tx rx))
    (defer (chan_receiver_close rx))
    (defer (chan_sender_close tx))
    (var ok_cnt U32 0)
    (for (i 0..{nmsg})
      (let (1 mb) (dbuf_new U32 2))
      (dbuf_push mb i)
      (match (chan_try_send tx mb)
        (TrySent (assign ok_cnt (add32 ok_cnt 1)))
        ((TrySendFull rem) (dbuf_free rem))
        ((TrySendClosed rem) (dbuf_free rem))))
    (var recv_cnt U32 0)
    (if (gt32 ok_cnt 0)
      (then
        (match (chan_try_recv rx)
          ((TryRecvOk rb) (dbuf_free rb) (assign recv_cnt 1))
          (TryRecvEmpty)
          (TryRecvClosed))))
    (if (andb (eq32 s1 4) (andb (eq32 s2 4) (eq32 recv_cnt 1)))
      (then (return 0))
      (else (return 1)))))
"""
        return f"sc_{idx}", body

    def sc_cname_hygiene(idx: int) -> tuple[str, str]:
        return f"sc_{idx}", f"""
(struct ColF_{idx} (a-b U32) (a_b U32))
(fn foo-{idx} (params) (ret U32) (body (return 11)))
(fn foo_{idx} (params) (ret U32) (body (return 22)))
(fn sc_{idx} (params) (ret U32)
  (body
    (let (w cf) (ColF_{idx} 1 2))
    (let (w v1) (foo-{idx}))
    (let (w v2) (foo_{idx}))
    (let (w switch) 3)
    (let (w default) 4)
    (if (andb (eq32 (add32 (get cf a-b) (get cf a_b)) 3)
        (andb (eq32 (add32 v1 v2) 33) (eq32 (add32 switch default) 7)))
      (then (return 0))
      (else (return 1)))))
"""

    builders = [
        sc_cname_hygiene,
        sc_generics_and_drop_glue,
        sc_defer_lifo_and_try,
        sc_mvs_borrows_and_at,
        sc_slices_and_split,
        sc_ints_control_flow_and_arrays,
        sc_lin_enum_and_setf,
        sc_thread_scope_and_chan,
    ]
    # Always include 2-4 distinct scenarios (limit thread_scope probability so valid runs fast)
    weights = [2, 3, 3, 3, 3, 3, 3, 1]
    k = rng.randint(2, 4)
    chosen: list[Callable[[int], tuple[str, str]]] = []
    for _ in range(k):
        chosen.append(rng.choices(builders, weights=weights, k=1)[0])
    # Deduplicate only thread_scope so we don't spin up too many threads in one binary
    parts = [BASE_PREAMBLE]
    calls = []
    for i, b in enumerate(chosen):
        fname, fbody = b(i)
        parts.append(fbody)
        calls.append(f"    (let (w rc_{i}) ({fname}))\n    (if (ne32 rc_{i} 0) (then (return (add32 {i} 1))))")
    # Also sprinkle one random shadow / const check in main
    main_fn = "\n(fn main (params) (ret U32)\n  (body\n" + "\n".join(calls) + "\n    (return 0)))\n"
    parts.append(main_fn)
    return "\n\n".join(parts)


# =============================================================================
# Engine 2: Adversarial invalid program generator (>= 55 attack families)
# =============================================================================

def wrap_noise(rng: random.Random, core_lines: list[str], ret_expr: str = "0") -> str:
    """Optionally wraps an attack snippet inside randomized loops/branches/defers."""
    kind = rng.choice(["plain", "if_true", "if_else", "while_once", "for_once", "defer_pre", "shadow_pre"])
    body = indent_block(core_lines, 4)
    if kind == "plain":
        return f"""
    {body.strip()}
    (return {ret_expr})"""
    if kind == "if_true":
        return f"""
    (let (w _flag Bool) true)
    (if _flag
      (then
{indent_block(core_lines, 8)})
      (else))
    (return {ret_expr})"""
    if kind == "if_else":
        return f"""
    (let (w _flag Bool) false)
    (if _flag
      (then (let (w _nop) 1))
      (else
{indent_block(core_lines, 8)}))
    (return {ret_expr})"""
    if kind == "while_once":
        return f"""
    (var _wi U32 0)
    (while (lt32 _wi 1)
      (assign _wi 1)
{indent_block(core_lines, 6)})
    (return {ret_expr})"""
    if kind == "for_once":
        return f"""
    (for (_fi 0..1)
{indent_block(core_lines, 6)})
    (return {ret_expr})"""
    if kind == "defer_pre":
        return f"""
    (let (1 _nb) (dbuf_new U32 2))
    (defer (dbuf_free _nb))
    (dbuf_push _nb 1)
{indent_block(core_lines, 4)}
    (return {ret_expr})"""
    return f"""
    (let (w _sh) 10)
    (let (w _sh) 20)
{indent_block(core_lines, 4)}
    (return {ret_expr})"""


def gen_invalid(rng: random.Random) -> tuple[str, str]:
    """Returns (attack_name, kernite_source)."""
    pre = BASE_PREAMBLE

    def mk_main(lines: list[str], ret_ty: str = "U32", extra: str = "") -> str:
        inner = "\n".join("    " + ln for ln in lines)
        return f"{pre}\n\n{extra}\n\n(fn main (params) (ret {ret_ty})\n  (body\n{inner}))\n"

    def wrap_main(lines: list[str], ret_expr: str = "0", extra: str = "") -> str:
        return f"{pre}\n\n{extra}\n\n(fn main (params) (ret U32)\n  (body{wrap_noise(rng, lines, ret_expr)}\n  ))\n"

    attacks: list[tuple[str, Callable[[], str]]] = [
        # --- QTT Linearity (E0601) ---
        ("leak_dbuf_plain", lambda: wrap_main(["(let (1 b) (dbuf_new U32 4))", "(dbuf_push b 1)"])),
        ("leak_resbox", lambda: wrap_main(["(let (1 r) (resbox_new 1 2))"])),
        ("leak_lin_enum", lambda: wrap_main(["(let (1 e) (LBuf (dbuf_new U32 2)))"])),
        ("leak_generic_pair", lambda: wrap_main(["(let (1 p) (GPair (dbuf_new U32 2) 5))"])),
        ("leak_generic_opt", lambda: wrap_main(["(let (1 o (GOpt (DynBuf U32))) (GSome (dbuf_new U32 2)))"])),
        ("leak_generic_res", lambda: wrap_main(["(let (1 r (GRes (DynBuf U32) U32)) (GOk (dbuf_new U32 2)))"])),
        ("leak_anf_temp", lambda: wrap_main(["(let (w n) (dbuf_len (dbuf_new U32 4)))"])),
        ("leak_early_return", lambda: mk_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(if true (then (return 1)))",
            "(dbuf_free b)",
            "(return 0)",
        ])),
        ("leak_in_break", lambda: mk_main([
            "(for (i 0..3)",
            "  (let (1 b) (dbuf_new U32 4))",
            "  (if (eq32 i 1) (then (break)))",
            "  (dbuf_free b))",
            "(return 0)",
        ])),
        ("leak_in_continue", lambda: mk_main([
            "(for (i 0..3)",
            "  (let (1 b) (dbuf_new U32 4))",
            "  (if (eq32 i 1) (then (continue)))",
            "  (dbuf_free b))",
            "(return 0)",
        ])),
        ("leak_in_try_no_cleanup", lambda: mk_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(try v (res_maybe_fail 0))",
            "(dbuf_free b)",
            "(return (GOk v))",
        ], ret_ty="(GRes U32 U32)")),
        ("double_free_dbuf", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(dbuf_free b)",
            "(dbuf_free b)",
        ])),
        ("use_after_move_fn1", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(let (w _n) (take_buf b))",
            "(let (w _m) (dbuf_len b))",
        ])),
        ("use_after_move_generic", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(let (1 b2) (g_id b))",
            "(dbuf_free b)",
            "(dbuf_free b2)",
        ])),
        ("use_after_move_indirect_fn", lambda: wrap_main([
            "(let (w f) take_buf)",
            "(let (1 b) (dbuf_new U32 4))",
            "(let (w _a) (f b))",
            "(let (w _c) (f b))",
        ])),
        ("use_after_unpack", lambda: wrap_main([
            "(let (1 r) (resbox_new 1 2))",
            "(unpack r (rid rbuf))",
            "(dbuf_free rbuf)",
            "(let (w _x) (get r rid))",
        ])),
        ("use_after_setf", lambda: wrap_main([
            "(let (1 r) (resbox_new 1 2))",
            "(let (1 r2) (setf r rid 9))",
            "(let (w _a) (resbox_free r))",
            "(let (w _b) (resbox_free r2))",
        ])),
        ("defer_plus_manual_free", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(defer (dbuf_free b))",
            "(dbuf_free b)",
        ])),
        ("defer_double_free", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(defer (dbuf_free b))",
            "(defer (dbuf_free b))",
        ])),
        ("defer_free_and_return_lin", lambda: mk_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(defer (dbuf_free b))",
            "(return b)",
        ], ret_ty="(DynBuf U32)")),
        ("defer_plus_try_cleanup_double", lambda: mk_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(defer (dbuf_free b))",
            "(try v (res_maybe_fail 0) (dbuf_free b))",
            "(return (GOk v))",
        ], ret_ty="(GRes U32 U32)")),
        ("consume_outer_linear_in_while", lambda: mk_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(var i U32 0)",
            "(while (lt32 i 2)",
            "  (assign i (add32 i 1))",
            "  (dbuf_free b))",
            "(return 0)",
        ])),
        ("consume_outer_linear_in_for_if_break", lambda: mk_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(for (i 0..2)",
            "  (if (eq32 i 0) (then (dbuf_free b) (break))))",
            "(return 0)",
        ])),
        ("consume_outer_linear_via_defer_in_loop", lambda: mk_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(for (i 0..2)",
            "  (defer (dbuf_free b)))",
            "(return 0)",
        ])),
        ("unbalanced_if_consume", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(if true (then (dbuf_free b)))",
        ])),
        ("unbalanced_if_defer", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(if true (then (defer (dbuf_free b))) (else))",
        ])),
        ("unbalanced_match_consume", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(var t Tag TZero)",
            "(match t",
            "  (TZero (dbuf_free b))",
            "  ((TOne _) )",
            "  ((TTwo _ _) ))",
        ])),
        ("pass_linear_to_w_direct", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(let (w _z) (take_buf_w b))",
            "(dbuf_free b)",
        ], extra="(fn take_buf_w (params (w b (DynBuf U32))) (ret U32) (body (return 0)))")),
        ("pass_linear_to_w_generic", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(let (w _z) (g_w_drop b))",
            "(dbuf_free b)",
        ])),
        ("pass_linear_to_w_indirect", lambda: wrap_main([
            "(let (w f) take_buf_w)",
            "(let (1 b) (dbuf_new U32 4))",
            "(let (w _z) (f b))",
            "(dbuf_free b)",
        ], extra="(fn take_buf_w (params (w b (DynBuf U32))) (ret U32) (body (return 0)))")),
        ("consume_dbuf", lambda: wrap_main(["(let (1 b) (dbuf_new U32 4))", "(consume b)"])),
        ("consume_resbox", lambda: wrap_main(["(let (1 r) (resbox_new 1 2))", "(consume r)"])),
        ("consume_generic_lin", lambda: wrap_main(["(let (1 p) (GPair (dbuf_new U32 2) 1))", "(consume p)"])),
        ("consume_generic_opt_lin", lambda: wrap_main(["(let (1 o (GOpt (DynBuf U32))) (GSome (dbuf_new U32 2)))", "(consume o)"])),
        ("var_linear_type", lambda: wrap_main(["(var b (DynBuf U32) (dbuf_new U32 4))"])),
        ("set_overwrite_linear_field", lambda: wrap_main([
            "(let (1 r) (resbox_new 1 2))",
            "(set! r rbuf (dbuf_new U32 2))",
            "(let (w _z) (resbox_free r))",
        ])),
        ("dbuf_set_linear_elem", lambda: wrap_main([
            "(let (1 bs) (dbuf_new ResBox 2))",
            "(dbuf_push bs (resbox_new 1 1))",
            "(dbuf_set bs 0 (resbox_new 2 2))",
            "(dbuf_free bs)",
        ])),
        ("dbuf_clear_linear_elem", lambda: wrap_main([
            "(let (1 bs) (dbuf_new ResBox 2))",
            "(dbuf_clear bs)",
            "(dbuf_free bs)",
        ])),
        ("dbuf_trunc_linear_elem", lambda: wrap_main([
            "(let (1 bs) (dbuf_new ResBox 2))",
            "(dbuf_trunc bs 0)",
            "(dbuf_free bs)",
        ])),
        ("dbuf_get_linear_elem", lambda: wrap_main([
            "(let (1 bs) (dbuf_new ResBox 2))",
            "(dbuf_push bs (resbox_new 1 1))",
            "(let (1 _r) (dbuf_get bs 0))",
            "(let (w _z) (resbox_free _r))",
            "(dbuf_free bs)",
        ])),
        # --- MVS Borrows, Mutations, Exclusivity (E0602) ---
        ("alias_inout_inout", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(buf_push_pair (inout b) (inout b) 1)",
            "(dbuf_free b)",
        ])),
        ("alias_read_inout", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(let (w _z) (buf_read_and_push (read b) (inout b)))",
            "(dbuf_free b)",
        ])),
        ("alias_struct_and_field_inout", lambda: wrap_main([
            "(let (1 r) (resbox_new 1 2))",
            "(let (w _z) (bad_struct_alias (inout r) (inout (field r rbuf))))",
            "(let (w _x) (resbox_free r))",
        ], extra="(fn bad_struct_alias (params (inout r ResBox) (inout b (DynBuf U32))) (ret U32) (body (dbuf_push b 1) (return (get r rid))))")),
        ("alias_at_inout_inout", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(dbuf_push b 1)",
            "(dbuf_push b 2)",
            "(u32_pair_io (inout (at b 0)) (inout (at b 1)))",
            "(dbuf_free b)",
        ])),
        ("alias_at_read_inout", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(dbuf_push b 1)",
            "(let (w _z) (bad_ri (read (at b 0)) (inout (at b 0))))",
            "(dbuf_free b)",
        ], extra="(fn bad_ri (params (read a U32) (inout b U32)) (ret U32) (body (return a)))")),
        ("alias_at_and_buf_inout", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(dbuf_push b 1)",
            "(let (w _z) (bad_ab (inout (at b 0)) (inout b)))",
            "(dbuf_free b)",
        ], extra="(fn bad_ab (params (inout x U32) (inout b (DynBuf U32))) (ret U32) (body (dbuf_push b 2) (return x)))")),
        ("alias_generic_inout_inout", lambda: wrap_main([
            "(let (1 x U32) 5)",
            "(g_pair_io (inout x) (inout x))",
            "(consume x)",
        ])),
        ("alias_indirect_fn_inout_inout", lambda: wrap_main([
            "(let (w f) buf_push_pair)",
            "(let (1 b) (dbuf_new U32 4))",
            "(f (inout b) (inout b) 1)",
            "(dbuf_free b)",
        ])),
        ("mutate_w_binding", lambda: wrap_main(["(let (w x U32) 5)", "(u32_bump_io (inout x) 1)"])),
        ("mutate_const", lambda: wrap_main(["(u32_bump_io (inout C_LIM) 1)"])),
        ("mutate_read_param", lambda: mk_main(["(return (bad_mr (read 0)))"], extra="(fn bad_mr (params (read b (DynBuf U32))) (ret U32) (body (dbuf_push b 1) (return 0)))")),
        ("move_linear_from_read_param", lambda: f"{pre}\n(fn bad_mv (params (read b (DynBuf U32))) (ret U32) (body (return (take_buf b))))\n(fn main (params) (ret U32) (body (return 0)))\n"),
        ("move_linear_from_inout_generic", lambda: f"{pre}\n(fn bad_mv (params (inout b (DynBuf U32))) (ret (DynBuf U32)) (body (return (g_id b))))\n(fn main (params) (ret U32) (body (return 0)))\n"),
        ("borrow_mut_access_parent", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(dbuf_push b 1)",
            "(dbuf_borrow_mut b 0 x (let (w _n) (dbuf_len b)))",
            "(dbuf_free b)",
        ])),
        ("borrow_mut_free_parent", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(dbuf_push b 1)",
            "(dbuf_borrow_mut b 0 x (dbuf_free b))",
        ])),
        ("borrow_read_mutate_parent", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(dbuf_push b 1)",
            "(dbuf_borrow_read b 0 x (dbuf_push b 2))",
            "(dbuf_free b)",
        ])),
        ("borrow_mut_defer_free_parent", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(dbuf_push b 1)",
            "(dbuf_borrow_mut b 0 x (defer (dbuf_free b)))",
        ])),
        ("slice_use_after_push", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(dbuf_push b 1)",
            "(let (w s) (dbuf_as_slice (read b)))",
            "(dbuf_push b 2)",
            "(let (w _v) (slice_get s 0))",
            "(dbuf_free b)",
        ])),
        ("slice_use_after_free", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(dbuf_push b 1)",
            "(let (w s) (dbuf_as_slice (read b)))",
            "(dbuf_free b)",
            "(let (w _v) (slice_get s 0))",
        ])),
        ("slice_uaf_if_break", lambda: mk_main([
            "(let (1 b) (dbuf_new U32 1))",
            "(dbuf_push b 42)",
            "(let (w s) (dbuf_as_slice (read b)))",
            "(while true",
            "  (if true (then (for (k 0..8) (dbuf_push b k)) (break)) (else))",
            "  (break))",
            "(let (w _v) (slice_get s 0))",
            "(dbuf_free b)",
            "(return _v)",
        ])),
        ("slicemut_waf_match_continue", lambda: mk_main([
            "(let (1 b) (dbuf_new U32 1))",
            "(dbuf_push b 42)",
            "(let (w sm) (dbuf_as_slice_mut (inout b)))",
            "(var t Tag TZero)",
            "(var i U32 0)",
            "(while (lt32 i 2)",
            "  (match t",
            "    (TZero (assign t (TOne 1)) (assign i 1) (for (k 0..8) (dbuf_push b k)) (continue))",
            "    ((TOne _))",
            "    ((TTwo _ _)))",
            "  (slice_set sm 0 99)",
            "  (assign i 2))",
            "(dbuf_free b)",
            "(return 0)",
        ])),
        ("slice_alias_with_container_call", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(dbuf_push b 1)",
            "(let (w s) (dbuf_as_slice (read b)))",
            "(let (w _z) (slice_alias_pair s (inout b)))",
            "(dbuf_free b)",
        ])),
        ("slicemut_alias_with_container_indirect", lambda: wrap_main([
            "(let (w f) sm_alias_pair)",
            "(let (1 b) (dbuf_new U32 4))",
            "(dbuf_push b 1)",
            "(let (w sm) (dbuf_as_slice_mut (inout b)))",
            "(let (w _z) (f sm (inout b)))",
            "(dbuf_free b)",
        ])),
        ("dbuf_extend_slice_self_alias", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(dbuf_push b 1)",
            "(let (w s) (dbuf_as_slice (read b)))",
            "(dbuf_extend_slice (inout b) s)",
            "(dbuf_free b)",
        ])),
        ("slicemut_used_twice", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(dbuf_push b 1)",
            "(let (w sm) (dbuf_as_slice_mut (inout b)))",
            "(slicemut_fill sm 1)",
            "(slicemut_fill sm 2)",
            "(dbuf_free b)",
        ])),
        ("slicemut_outer_moved_in_loop", lambda: mk_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(dbuf_push b 1)",
            "(let (w sm) (dbuf_as_slice_mut (inout b)))",
            "(for (i 0..2) (slicemut_fill sm 1))",
            "(dbuf_free b)",
            "(return 0)",
        ])),
        ("slice_split_mut_access_parent", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(dbuf_resize (inout b) 4 0)",
            "(let (w sm) (dbuf_as_slice_mut (inout b)))",
            "(slice_split_mut sm 2 l r (let (w _n) (slice_len sm)))",
            "(dbuf_free b)",
        ])),
        ("slice_split_mut_defer_mutate_buf", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(dbuf_resize (inout b) 4 0)",
            "(let (w sm) (dbuf_as_slice_mut (inout b)))",
            "(slice_split_mut sm 2 l r (defer (dbuf_push b 1)))",
            "(let (w _v) (slice_get sm 0))",
            "(dbuf_free b)",
        ])),
        ("slice_split_mut_defer_lifo_uaf", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(dbuf_resize (inout b) 4 0)",
            "(let (w sm) (dbuf_as_slice_mut (inout b)))",
            "(slice_split_mut sm 2 l r (defer (slice_set l 0 7)) (defer (dbuf_push b 1)))",
            "(dbuf_free b)",
        ])),
        ("slice_in_thread_scope_mutate_buf", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(dbuf_push b 1)",
            "(thread_scope ((read b))",
            "  (dbuf_push b 2))",
            "(dbuf_free b)",
        ])),
        # --- Escapes (E0602 / E0401) ---
        ("escape_local_slice_return", lambda: f"{pre}\n(fn esc (params) (ret (Slice U32)) (body (let (1 b) (dbuf_new U32 4)) (dbuf_push b 1) (let (w s) (dbuf_as_slice (read b))) (dbuf_free b) (return s)))\n(fn main (params) (ret U32) (body (return 0)))\n"),
        ("escape_local_slice_sub_defer", lambda: f"{pre}\n(fn esc (params) (ret (Slice U32)) (body (let (1 b) (dbuf_new U32 4)) (defer (dbuf_free b)) (dbuf_push b 1) (return (slice_sub (dbuf_as_slice (read b)) 0 1))))\n(fn main (params) (ret U32) (body (return 0)))\n"),
        ("escape_local_slicemut_return", lambda: f"{pre}\n(fn esc (params) (ret (SliceMut U32)) (body (let (1 b) (dbuf_new U32 4)) (dbuf_push b 1) (let (w sm) (dbuf_as_slice_mut (inout b))) (dbuf_free b) (return sm)))\n(fn main (params) (ret U32) (body (return 0)))\n"),
        ("escape_local_slice_via_generic", lambda: f"{pre}\n(fn esc (params) (ret (Slice U32)) (body (let (1 b) (dbuf_new U32 4)) (defer (dbuf_free b)) (dbuf_push b 1) (let (w s) (g_id (dbuf_as_slice (read b)))) (return s)))\n(fn main (params) (ret U32) (body (return 0)))\n"),
        ("escape_local_slice_via_split", lambda: f"{pre}\n(fn esc (params) (ret (SliceMut U32)) (body (let (1 b) (dbuf_new U32 4)) (defer (dbuf_free b)) (dbuf_resize (inout b) 4 0) (let (w sm) (dbuf_as_slice_mut (inout b))) (slice_split_mut sm 2 l r (return l))))\n(fn main (params) (ret U32) (body (return 0)))\n"),
        ("escape_slice_in_struct", lambda: f"{pre}\n(struct BadSl (s (Slice U32)))\n(fn main (params) (ret U32) (body (return 0)))\n"),
        ("escape_slice_in_enum", lambda: f"{pre}\n(enum BadSlE (Bsv (SliceMut U32)))\n(fn main (params) (ret U32) (body (return 0)))\n"),
        ("escape_slice_in_generic_pair", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(defer (dbuf_free b))",
            "(dbuf_push b 1)",
            "(let (w p) (GPair (dbuf_as_slice (read b)) 1))",
        ])),
        ("escape_slice_in_dbuf", lambda: wrap_main([
            "(let (1 bs) (dbuf_new (Slice U32) 2))",
            "(dbuf_free bs)",
        ])),
        ("escape_slice_in_array", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 2))",
            "(defer (dbuf_free b))",
            "(dbuf_push b 1)",
            "(local a (Array 2 (Slice U32)) (dbuf_as_slice (read b)))",
        ])),
        ("escape_slice_in_var", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 2))",
            "(defer (dbuf_free b))",
            "(dbuf_push b 1)",
            "(var sv (Slice U32) (dbuf_as_slice (read b)))",
        ])),
        ("escape_slice_in_chan", lambda: wrap_main([
            "(let (1 c) (chan_new (Slice U32) 2))",
            "(unpack c (tx rx))",
            "(chan_sender_close tx)",
            "(chan_receiver_close rx)",
        ])),
        ("escape_scoped_handle_consume", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 2))",
            "(defer (dbuf_free b))",
            "(thread_scope ((read b))",
            "  (let (1 h) (scope_spawn g_len (read b)))",
            "  (consume h))",
        ])),
        ("escape_scoped_handle_outer_dbuf", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 2))",
            "(defer (dbuf_free b))",
            "(let (1 hs) (dbuf_new (ScopedHandle U32) 2))",
            "(defer (dbuf_free hs))",
            "(thread_scope ((read b))",
            "  (let (1 h) (scope_spawn g_len (read b)))",
            "  (dbuf_push hs h))",
        ])),
        ("escape_scoped_handle_return", lambda: f"{pre}\n(fn bad_sh (params) (ret (ScopedHandle U32)) (body (let (1 b) (dbuf_new U32 2)) (defer (dbuf_free b)) (thread_scope ((read b)) (let (1 h) (scope_spawn g_len (read b))) (return h))))\n(fn main (params) (ret U32) (body (return 0)))\n"),
        # --- Defer & Control Flow ---
        ("defer_with_return", lambda: wrap_main(["(defer (return 1))"])),
        ("defer_with_break", lambda: mk_main(["(for (i 0..2) (defer (break)))", "(return 0)"])),
        ("defer_with_continue", lambda: mk_main(["(for (i 0..2) (defer (continue)))", "(return 0)"])),
        ("defer_with_try", lambda: mk_main(["(defer (try v (res_maybe_fail 1)))", "(return (GOk 0))"], ret_ty="(GRes U32 U32)")),
        ("defer_wrong_lifo_order", lambda: wrap_main([
            "(let (1 a) (dbuf_new U32 4))",
            "(let (1 b) (dbuf_new U32 4))",
            "(defer (dbuf_free a))",
            "(defer (dbuf_push a (dbuf_len b)))",
            "(dbuf_free b)",
        ])),
        ("break_outside_loop", lambda: mk_main(["(break)", "(return 0)"])),
        ("continue_outside_loop", lambda: mk_main(["(continue)", "(return 0)"])),
        ("break_escapes_thread_scope", lambda: mk_main([
            "(let (1 b) (dbuf_new U32 2))",
            "(defer (dbuf_free b))",
            "(for (i 0..2)",
            "  (thread_scope ((read b))",
            "    (break)))",
            "(return 0)",
        ])),
        ("unreachable_after_return", lambda: mk_main(["(return 0)", "(let (w _x) 1)"])),
        ("missing_return_non_unit", lambda: f"{pre}\n(fn no_ret (params (w x Bool)) (ret U32) (body (if x (then (return 1)))))\n(fn main (params) (ret U32) (body (return 0)))\n"),
        ("match_non_exhaustive", lambda: wrap_main([
            "(let (w t Tag) TZero)",
            "(match t (TZero) ((TOne _)))",
        ])),
        # --- Generics, Erased 0, Dependent boundary, secure_zero ---
        ("generic_infinite_recursion_type", lambda: f"{pre}\n(struct (Inf T) (next (Inf T)))\n(fn main (params) (ret U32) (body (let (w x (Inf U32)) (Inf 0)) (return 0)))\n"),
        ("erased_param_at_runtime", lambda: f"{pre}\n(fn bad_er (params (0 x U32)) (ret U32) (body (return x)))\n(fn main (params) (ret U32) (body (return 0)))\n"),
        ("def_at_runtime", lambda: f"{pre}\n(def er_fn (params (w x Nat)) (ret Nat) x)\n(fn main (params) (ret U32) (body (let (w _y) (er_fn 1)) (return 0)))\n"),
        ("fn_value_of_main", lambda: wrap_main(["(let (w f) main)"])),
        ("stale_if_lt_after_assign", lambda: wrap_main([
            "(local arr (Array 2 U32) 0)",
            "(var i U32 0)",
            "(let (w ni Nat) (u32_to_nat i))",
            "(if_lt (h ni 2)",
            "  (then",
            "    (assign i 100)",
            "    (let (w ni2 Nat) (u32_to_nat i))",
            "    (arr_set arr ni2 9 h))",
            "  (else))",
        ])),
        ("stale_if_lt_after_inout_nat", lambda: f"{pre}\n(fn bad_st (params (inout n Nat)) (ret U32) (body (local xs (Array 1 U32) 7) (if_lt (h1 n 1) (then (secure_zero n) (arr_set xs n 1 h1)) (else)) (return 0)))\n(fn main (params) (ret U32) (body (return 0)))\n"),
        ("secure_zero_fn", lambda: wrap_main(["(var f (Fn (U32) U32) u32_inc)", "(secure_zero f)"])),
        ("secure_zero_enum", lambda: wrap_main(["(var t Tag TZero)", "(secure_zero t)"])),
        ("secure_zero_fin", lambda: wrap_main(["(for (i 2) (secure_zero i))"])),
        ("secure_zero_str", lambda: wrap_main(['(var s Str "hi")', "(secure_zero s)"])),
        ("secure_zero_slice", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 2))",
            "(defer (dbuf_free b))",
            "(dbuf_push b 1)",
            "(var s (Slice U32) (dbuf_as_slice (read b)))",
            "(secure_zero s)",
        ])),
        ("nested_dbuf_at_slice_uaf", lambda: wrap_main([
            "(let (1 mat) (dbuf_new (DynBuf U32) 2))",
            "(let (1 row) (dbuf_new U32 2))",
            "(dbuf_push row 42)",
            "(dbuf_push mat row)",
            "(let (w s) (dbuf_as_slice (read (at mat 0))))",
            "(for (k 0..16) (dbuf_push mat (dbuf_new U32 1)))",
            "(let (w _v) (slice_get s 0))",
            "(dbuf_free mat)",
        ])),
        ("nested_dbuf_at_slice_take_uaf", lambda: wrap_main([
            "(let (1 mat) (dbuf_new (DynBuf U32) 2))",
            "(let (1 row) (dbuf_new U32 2))",
            "(dbuf_push row 42)",
            "(dbuf_push mat row)",
            "(let (w s) (dbuf_as_slice (read (at mat 0))))",
            "(let (1 taken) (dbuf_take mat 0))",
            "(dbuf_free taken)",
            "(let (w _v) (slice_get s 0))",
            "(dbuf_free mat)",
        ])),
        ("nested_dbuf_borrow_escape", lambda: f"{pre}\n(fn esc (params (read mat (DynBuf (DynBuf U32)))) (ret (Slice U32)) (body (dbuf_borrow_read mat 0 row (return (dbuf_as_slice (read row))))))\n(fn main (params) (ret U32) (body (return 0)))\n"),
        ("nested_dbuf_borrow_mut_outer", lambda: wrap_main([
            "(let (1 mat) (dbuf_new (DynBuf U32) 2))",
            "(let (1 row) (dbuf_new U32 2))",
            "(dbuf_push row 42)",
            "(dbuf_push mat row)",
            "(dbuf_borrow_read mat 0 r0 (let (w s) (dbuf_as_slice (read r0))) (dbuf_push mat (dbuf_new U32 1)) (let (w _v) (slice_get s 0)))",
            "(dbuf_free mat)",
        ])),
        ("nested_loop_slice_break_uaf", lambda: mk_main([
            "(let (1 b) (dbuf_new U32 1))",
            "(dbuf_push b 42)",
            "(let (w s) (dbuf_as_slice (read b)))",
            "(var i U32 0)",
            "(while (lt32 i 2)",
            "  (assign i (add32 i 1))",
            "  (for (j 0..2)",
            "    (for (k 0..16) (dbuf_push b k))",
            "    (break)))",
            "(let (w _v) (slice_get s 0))",
            "(dbuf_free b)",
            "(return _v)",
        ])),
        ("nested_loop_slice_continue_uaf", lambda: mk_main([
            "(let (1 b) (dbuf_new U32 1))",
            "(dbuf_push b 42)",
            "(let (w s) (dbuf_as_slice (read b)))",
            "(var acc U32 0)",
            "(var i U32 0)",
            "(while (lt32 i 2)",
            "  (assign i (add32 i 1))",
            "  (assign acc (add32 acc (slice_get s 0)))",
            "  (for (j 0..2)",
            "    (for (k 0..16) (dbuf_push b k))",
            "    (continue)))",
            "(dbuf_free b)",
            "(return acc)",
        ])),
        ("nested_loop_inner_continue_outer_use", lambda: mk_main([
            "(let (1 b) (dbuf_new U32 1))",
            "(dbuf_push b 42)",
            "(let (w s) (dbuf_as_slice (read b)))",
            "(var acc U32 0)",
            "(for (i 0..2)",
            "  (for (j 0..2)",
            "    (assign acc (add32 acc (slice_get s 0)))",
            "    (if (eq32 j 0) (then (for (k 0..16) (dbuf_push b k)) (continue)))))",
            "(dbuf_free b)",
            "(return acc)",
        ])),
        ("ts_explicit_slice_read_mut_parent", lambda: f"{pre}\n(fn fz_rd_sl (params (read s (Slice U32))) (ret U32) (body (return (slice_get s 0))))\n(fn main (params) (ret U32) (body (let (1 b) (dbuf_new U32 1)) (defer (dbuf_free b)) (dbuf_push b 42) (let (w s) (dbuf_as_slice (read b))) (thread_scope ((read s)) (let (1 h) (scope_spawn fz_rd_sl (read s))) (for (k 0..16) (dbuf_push b k)) (let (w _z) (thread_join h))) (return 0)))\n"),
        ("ts_implicit_slice_read_mut_parent", lambda: f"{pre}\n(fn fz_rd_sl (params (read s (Slice U32))) (ret U32) (body (return (slice_get s 0))))\n(fn main (params) (ret U32) (body (let (1 b) (dbuf_new U32 1)) (defer (dbuf_free b)) (dbuf_push b 42) (let (w s) (dbuf_as_slice (read b))) (thread_scope (let (1 h) (scope_spawn fz_rd_sl (read s))) (for (k 0..16) (dbuf_push b k)) (let (w _z) (thread_join h))) (return 0)))\n"),
        ("ts_explicit_slicemut_read_mut_parent", lambda: f"{pre}\n(fn fz_rd_sm (params (read s (SliceMut U32))) (ret U32) (body (return (slice_get s 0))))\n(fn main (params) (ret U32) (body (let (1 b) (dbuf_new U32 1)) (defer (dbuf_free b)) (dbuf_push b 42) (let (w sm) (dbuf_as_slice_mut (inout b))) (thread_scope ((read sm)) (let (1 h) (scope_spawn fz_rd_sm (read sm))) (for (k 0..16) (dbuf_push b k)) (let (w _z) (thread_join h))) (return 0)))\n"),
        ("ts_explicit_slice_read_free_parent", lambda: f"{pre}\n(fn fz_rd_sl (params (read s (Slice U32))) (ret U32) (body (return (slice_get s 0))))\n(fn main (params) (ret U32) (body (let (1 b) (dbuf_new U32 1)) (dbuf_push b 42) (let (w s) (dbuf_as_slice (read b))) (thread_scope ((read s)) (let (1 h) (scope_spawn fz_rd_sl (read s))) (dbuf_free b) (let (w _z) (thread_join h))) (return 0)))\n"),
        ("mmap_slice_in_thread_scope_close", lambda: f"{pre}\n(fn fz_rd_u8 (params (read s (Slice U8))) (ret U32) (body (return (slice_len s))))\n(fn main (params) (ret U32) (body (let (1 p) (dbuf_new U8 4)) (defer (dbuf_free p)) (dbuf_push p 'a') (let (1 m) (mmap_open_read p)) (let (w s) (mmap_as_slice m)) (thread_scope ((read s)) (let (1 h) (scope_spawn fz_rd_u8 (read s))) (mmap_close m) (let (w _z) (thread_join h))) (return 0)))\n"),
        ("ts_scope_spawn_multiroot_slice_mut", lambda: f"{pre}\n(fn fz_rd_sl (params (read s (Slice U32))) (ret U32) (body (return (slice_get s 0))))\n(fn main (params) (ret U32) (body (let (1 b1) (dbuf_new U32 1)) (defer (dbuf_free b1)) (dbuf_push b1 1) (let (1 b2) (dbuf_new U32 1)) (defer (dbuf_free b2)) (dbuf_push b2 2) (let (w s) (pick_slice (dbuf_as_slice (read b1)) (dbuf_as_slice (read b2)) false)) (thread_scope ((read s)) (let (1 h) (scope_spawn fz_rd_sl (read s))) (for (k 0..16) (dbuf_push b2 k)) (let (w _z) (thread_join h))) (return 0)))\n"),
        ("slice_split_mut_thread_scope_mut", lambda: wrap_main([
            "(let (1 b) (dbuf_new U32 4))",
            "(dbuf_resize (inout b) 4 0)",
            "(let (w sm) (dbuf_as_slice_mut (inout b)))",
            "(slice_split_mut sm 2 l r (thread_scope ((read l)) (dbuf_push b 9)))",
            "(dbuf_free b)",
        ])),
        ("slice_escape_via_fn_indirect", lambda: f"{pre}\n(fn esc_id (params (w s (Slice U32))) (ret (Slice U32)) (body (return s)))\n(fn esc (params) (ret (Slice U32)) (body (let (1 b) (dbuf_new U32 4)) (defer (dbuf_free b)) (dbuf_push b 1) (let (w f) esc_id) (return (f (dbuf_as_slice (read b))))))\n(fn main (params) (ret U32) (body (return 0)))\n"),
        ("slice_escape_via_slice_as_bytes", lambda: f"{pre}\n(fn esc (params) (ret (Slice U8)) (body (let (1 b) (dbuf_new U32 4)) (defer (dbuf_free b)) (dbuf_push b 1) (return (slice_as_bytes (dbuf_as_slice (read b))))))\n(fn main (params) (ret U32) (body (return 0)))\n"),
        ("slice_escape_via_pick_slice", lambda: f"{pre}\n(fn esc (params (w ext (Slice U32))) (ret (Slice U32)) (body (let (1 b) (dbuf_new U32 4)) (defer (dbuf_free b)) (dbuf_push b 1) (return (pick_slice ext (dbuf_as_slice (read b)) false))))\n(fn main (params) (ret U32) (body (return 0)))\n"),
        ("nested_generic_3_leak", lambda: wrap_main([
            "(let (1 g (GPair (GOpt (DynBuf U32)) (GRes ResBox U32))) (GPair (GSome (dbuf_new U32 2)) (GOk (resbox_new 1 2))))",
        ])),
        ("nested_generic_3_consume", lambda: wrap_main([
            "(let (1 g (GPair (GOpt (DynBuf U32)) (GRes ResBox U32))) (GPair (GSome (dbuf_new U32 2)) (GOk (resbox_new 1 2))))",
            "(consume g)",
        ])),
        ("empty_head_list_stmt", lambda: wrap_main(["(()while true (let (w _z) 1))"])),
        ("empty_stmt_list", lambda: wrap_main(["(())"])),
        ("defer_inside_if_lt_stale_after_mut", lambda: wrap_main([
            "(local arr (Array 2 U32) 0)",
            "(var i U32 0)",
            "(let (w ni Nat) (u32_to_nat i))",
            "(if_lt (h ni 2)",
            "  (then",
            "    (if true (then (defer (assign i 100))))",
            "    (let (w ni2 Nat) (u32_to_nat i))",
            "    (arr_set arr ni2 9 h))",
            "  (else))",
        ])),
        ("secure_zero_linear_dbuf", lambda: wrap_main([
            "(let (1 bs) (dbuf_new ResBox 2))",
            "(defer (dbuf_free bs))",
            "(secure_zero bs)",
        ])),
        ("runtime_div32_lit_zero", lambda: wrap_main([
            "(let (w q) (div32 10 0))",
            "(if (gt32 q 0) (then (return 1)))",
        ])),
        ("notrap_violated_oob", lambda: f"""{pre}
(fn bad_nt (params (read b (DynBuf U32)) (w i U32)) (ret U32)
  (no_trap)
  (body (return (dbuf_get b i))))
(fn main (params) (ret U32) (body (return 0)))
"""),
        ("requires_unproven_call", lambda: f"""{pre}
(fn req_nt (params (read b (DynBuf U32)) (w i U32)) (ret U32)
  (requires (lt32 i (dbuf_len b)))
  (no_trap)
  (body (return (dbuf_get b i))))
(fn main (params) (ret U32)
  (body
    (let (1 b) (dbuf_new U32 4))
    (defer (dbuf_free b))
    (let (w v) (req_nt (read b) 0))
    (return v)))
"""),
        ("requires_const_shadowed", lambda: f"""{pre}
(const FUZZ_NEED U32 64)
(fn req_c (params (read b (DynBuf U8))) (ret U8)
  (requires (le32 FUZZ_NEED (dbuf_len b)))
  (no_trap)
  (body (return (dbuf_get b 63))))
(fn main (params) (ret U32)
  (body
    (let (1 b) (dbuf_new U8 1))
    (defer (dbuf_free b))
    (dbuf_push b 1)
    (let (w FUZZ_NEED) 0)
    (let (w v) (req_c (read b)))
    (return (cast U32 v))))
"""),
        ("notrap_block_defer_trap", lambda: f"""{pre}
(fn bad_nt_defer (params (w a U32) (w d U32)) (ret U32)
  (body
    (var r U32 0)
    (no_trap
      (defer (assign r (div32 a d)))
      (assign r 1))
    (return r)))
(fn main (params) (ret U32) (body (return 0)))
"""),
        ("notrap_allow_alloc_spawn_trap", lambda: f"""{pre}
(fn bad_wk (params (w d U32)) (ret U32) (body (return (div32 1 d))))
(fn go_wk (params) (ret (Handle U32))
  (no_trap allow_alloc)
  (body (return (thread_spawn bad_wk 0))))
(fn main (params) (ret U32) (body (return 0)))
"""),

    ]
    name, fn = rng.choice(attacks)
    return name, fn()


# =============================================================================
# Engine 4: Dependent kernel fuzzer (core.kn + elab.kn)
# =============================================================================

def gen_kernel(rng: random.Random) -> tuple[str, str, bool]:
    """Returns (name, source, expect_ok)."""
    valid_cases: list[tuple[str, Callable[[], str]]] = [
        ("k_valid_and_comm", lambda: """
(inductive And (params (0 A Prop) (0 B Prop)) (ret Prop) (conj (l A) (r B)))
(theorem and_comm (params (imp A Prop) (imp B Prop) (0 p (And A B))) (ret (And B A))
  (match p ((conj x y) (conj y x))))
(theorem and_irrel (params (imp A Prop) (imp B Prop) (0 p (And A B)) (0 q (And A B))) (ret (Eq (And A B) p q)) refl)
(fn main (params) (ret U32) (body (return 0)))
"""),
        ("k_valid_nat_add", lambda: f"""
(theorem t_add (params) (ret (Eq Nat (add {rng.randint(0, 15)} {rng.randint(0, 15)}) ?)) refl)
""".replace("?", "")),
        ("k_valid_list_len", lambda: """
(inductive List (params (0 A Type)) (ret Type) (lnil) (lcons (h A) (t (List A))))
(def len (params (imp A Type) (w xs (List A))) (ret Nat)
  (match xs (lnil Z) ((lcons h t) (S (len t)))))
(def app (params (imp A Type) (w xs (List A)) (w ys (List A))) (ret (List A))
  (match xs (lnil ys) ((lcons h t) (lcons h (app t ys)))))
(theorem len_app (params (imp A Type) (w xs (List A)) (w ys (List A)))
  (ret (Eq Nat (len (app xs ys)) (add (len xs) (len ys))))
  (match xs (lnil refl) ((lcons h t) (cong S (len_app t ys)))))
(fn main (params) (ret U32) (body (return 0)))
"""),
        ("k_valid_vec_fin_runtime", lambda: f"""
(fn main (params) (ret U32)
  (body
    (local arr (Array 4 U32) 0)
    (let (w n Nat) {rng.randint(0, 3)})
    (if_lt (h n 4)
      (then (arr_set arr n 42 h) (let (w v) (arr_get arr n h)) (if (eq32 v 42) (then (return 0)) (else (return 1))))
      (else (return 1)))))
"""),
        ("k_valid_subsingleton_elim", lambda: """
(inductive False (params) (ret Prop))
(inductive True (params) (ret Prop) (I))
(theorem ex_falso_nat (params (0 f False)) (ret Nat) (match f))
(def unit_from_true (params (0 t True)) (ret Nat) (match t ((I) 0)))
(fn main (params) (ret U32) (body (return 0)))
"""),
        ("k_valid_universe_up", lambda: """
(def Endo (params) (ret (Type 1)) (Pi (0 A Type) (-> A A)))
(def endo_id (params) (ret (Endo)) (lam (A x) x))
(inductive Box1 (params) (ret (Type 1)) (mkbox (T Type) (v T)))
(fn main (params) (ret U32) (body (return 0)))
"""),
    ]

    # Fix k_valid_nat_add so sum is exact
    def k_valid_nat_add() -> str:
        a = rng.randint(0, 20)
        b = rng.randint(0, 20)
        return f"(theorem t_add (params) (ret (Eq Nat (add {a} {b}) {a + b})) refl)\n(fn main (params) (ret U32) (body (return 0)))\n"

    valid_cases[1] = ("k_valid_nat_add", k_valid_nat_add)

    invalid_cases: list[tuple[str, Callable[[], str]]] = [
        ("k_inv_trans_hetero", lambda: """
(inductive True (params) (ret Prop) (I))
(inductive False (params) (ret Prop))
(theorem bad (params) (ret False)
  (subst (lam (P) P)
    (trans (trans (the (Eq Prop True True) refl) (the (Eq True I I) refl))
           (the (Eq Prop False False) refl)) I))
"""),
        ("k_inv_imp_prop_collapse", lambda: """
(inductive True (params) (ret Prop) (I))
(inductive False (params) (ret Prop))
(inductive Two (params) (ret Type) (t0) (t1))
(def fake_prf (params (imp P Prop) (0 x P)) (ret P) x)
(def disc (params (0 b Two)) (ret Prop) (match b ((t0) True) ((t1) False)))
(theorem eq_t (params) (ret (Eq Two (fake_prf t0) (fake_prf t1))) refl)
(theorem bad (params) (ret False) (subst (lam (b) (disc b)) (eq_t) I))
"""),
        ("k_inv_universe_collapse", lambda: """
(def bad_u (params (imp A (Type 0))) (ret (Type 0)) A)
(def crash (params) (ret (Type 0)) (bad_u (Type 0)))
"""),
        ("k_inv_type_in_type", lambda: "(def t (params) (ret Type) Type)\n"),
        ("k_inv_neg_positivity", lambda: "(inductive Bad (params) (ret Type) (mk (f (-> Bad Nat))))\n"),
        ("k_inv_double_neg_positivity", lambda: """
(inductive False (params) (ret Prop))
(inductive Bad (params) (ret Prop) (mk (f (-> (-> Bad False) False))))
"""),
        ("k_inv_large_elim_or", lambda: """
(inductive Or (params (0 A Prop) (0 B Prop)) (ret Prop) (inl (a A)) (inr (b B)))
(def bad (params (0 A Prop) (0 B Prop) (0 p (Or A B))) (ret Nat)
  (match p ((inl a) 0) ((inr b) 1)))
"""),
        ("k_inv_large_elim_exists", lambda: """
(inductive Exists (params (0 A Type) (0 P (-> A Prop))) (ret Prop) (ex (x A) (h (P x))))
(def bad (params (0 P (-> Nat Prop)) (0 e (Exists Nat P))) (ret Nat)
  (match e ((ex x h) x)))
"""),
        ("k_inv_param_shadow", lambda: "(inductive Bad (params (0 A Type)) (ret Type) (mk (A Nat) (x A)))\n"),
        ("k_inv_zero_arity_rec", lambda: "(inductive False (params) (ret Prop))\n(def bad (params) (ret False) bad)\n"),
        ("k_inv_non_decr_rec", lambda: "(def bad (params (w n Nat)) (ret Nat) (bad (S n)))\n"),
        ("k_inv_pingpong_rec", lambda: """
(def ping (params (w a Nat) (w b Nat)) (ret Nat)
  (match a (Z Z) ((S a1) (ping b a1))))
"""),
        ("k_inv_deep_nat", lambda: f"(def big (params) (ret Nat) {rng.choice([100000, 1000000, 4294967294])})\n(theorem t (params) (ret (Eq Nat (add big 1) 0)) refl)\n"),
        ("k_inv_deep_rec", lambda: """
(def rec (params (w n Nat)) (ret Nat)
  (match n (Z Z) ((S k) (S (rec k)))))
(theorem t (params) (ret (Eq Nat (rec 50000) 0)) refl)
"""),
        ("k_inv_non_exhaustive_ind", lambda: """
(inductive Tri (params) (ret Type) (a) (b) (c))
(def f (params (w t Tri)) (ret Nat) (match t (a 0) (b 1)))
"""),
        ("k_inv_bad_lt_proof", lambda: f"""
(fn main (params) (ret U32)
  (body
    (local arr (Array 2 U32) 0)
    (let (0 p (Lt {rng.randint(2, 100)} 2)) refl)
    (arr_set arr 2 1 p)
    (return 0)))
"""),
        ("k_inv_wrong_vec_len", lambda: """
(def v (params) (ret (Vec 3 Nat)) (cons 1 (cons 2 nil)))
"""),
        ("k_inv_trans_no_prf_hetero", lambda: """
(def f (params (0 x U64)) (ret (Eq U8 0 x))
  (trans (the (Eq U8 0 0) refl) (the (Eq U64 0 x) refl)))
"""),
    ]

    if rng.random() < 0.30:
        name, fn = rng.choice(valid_cases)
        return name, fn(), True
    name, fn = rng.choice(invalid_cases)
    return name, fn(), False


# =============================================================================
# Engine 5: BCE soundness fuzzer (selfhost/bce.kn)
# =============================================================================

def gen_bce(rng: random.Random) -> tuple[str, str]:
    """Generates programs stressing BCE range/difference proofs with borderline or OOB accesses.

    Compiled with -DKN_TRAP()=exit(77) + ASan/UBSan: exit 0 or 77 is sound;
    any ASan/UBSan heap-buffer-overflow or signal is a critical BCE bug.
    """
    n_init = rng.randint(0, 12)
    extra_idx = rng.choice([0, 1, 2, 7, 8, 15, 16, 4294967295])
    delta = rng.choice([0, 1, 2, 3, 7, 8, 16])
    op_kind = rng.choice(["if_lt_mut", "for_shadow", "while_dec", "split_mid", "mask_and_shift", "u64_u8x16", "resize_shrink", "branch_merge", "arith_wrap", "requires_notrap", "div_mod_bce"])

    header = """
(fn bce_mut_buf (params (inout b (DynBuf U32))) (ret Unit)
  (body
    (dbuf_clear b)))

(fn bce_noop_read (params (read b (DynBuf U32))) (ret U32)
  (body (return (dbuf_len b))))
"""
    if op_kind == "if_lt_mut":
        body = f"""
    (let (1 b) (dbuf_new U32 {max(1, n_init)}))
    (defer (dbuf_free b))
    (dbuf_resize (inout b) {n_init} 5)
    (var i U32 {rng.randint(0, n_init + 2)})
    (var acc U32 0)
    (if (lt32 i (dbuf_len b))
      (then
        (if {rng.choice(['true', 'false'])} (then (bce_mut_buf (inout b))))
        (assign acc (add32 acc (dbuf_get b i)))))
    (if (gt32 acc 999999) (then (return 1)))
    (return 0)"""
        lbl = "bce_if_lt_mut"
    elif op_kind == "for_shadow":
        body = f"""
    (let (1 b) (dbuf_new U32 {max(1, n_init)}))
    (defer (dbuf_free b))
    (dbuf_resize (inout b) {n_init} 3)
    (var i U32 {rng.randint(0, max(1, n_init + 3))})
    (var acc U32 0)
    (for (i 0..i)
      (assign acc (add32 acc (dbuf_get b i))))
    (if (gt32 acc 999999) (then (return 1)))
    (return 0)"""
        lbl = "bce_for_shadow"
    elif op_kind == "while_dec":
        body = f"""
    (let (1 b) (dbuf_new U32 {max(1, n_init)}))
    (defer (dbuf_free b))
    (dbuf_resize (inout b) {n_init} 7)
    (var i U32 0)
    (var acc U32 0)
    (while (lt32 i (dbuf_len b))
      (if (eq32 (mod32 i 2) 1) (then (if (gt32 (dbuf_len b) 0) (then (let (w _p) (dbuf_pop b))))))
      (assign acc (add32 acc (dbuf_get b i)))
      (assign i (add32 i {rng.choice([1, 2])})))
    (if (gt32 acc 999999) (then (return 1)))
    (return 0)"""
        lbl = "bce_while_dec"
    elif op_kind == "split_mid":
        body = f"""
    (let (1 b) (dbuf_new U32 {max(1, n_init)}))
    (defer (dbuf_free b))
    (dbuf_resize (inout b) {n_init} 9)
    (let (w sm) (dbuf_as_slice_mut (inout b)))
    (var acc U32 0)
    (slice_split_mut sm {min(n_init, delta)} l r
      (assign acc (add32 (slice_get l {rng.randint(0, delta + 1)}) (slice_get r {rng.randint(0, 4)}))))
    (if (gt32 acc 999999) (then (return 1)))
    (return 0)"""
        lbl = "bce_split_mid"
    elif op_kind == "mask_and_shift":
        body = f"""
    (let (1 b) (dbuf_new U8 32))
    (defer (dbuf_free b))
    (dbuf_resize (inout b) {rng.choice([0, 7, 15, 16, 31, 32])} 42)
    (let (w raw U32) {extra_idx})
    (let (w idx) (and32 raw {rng.choice([7, 15, 31, 63])}))
    (let (w _v) (dbuf_get b idx))
    (let (w s) (dbuf_as_slice (read b)))
    (let (w _v2) (slice_get s (shr32 idx {rng.choice([0, 1, 2])})))
    (return 0)"""
        lbl = "bce_mask_and_shift"
    elif op_kind == "u64_u8x16":
        body = f"""
    (let (1 b) (dbuf_new U8 32))
    (defer (dbuf_free b))
    (dbuf_resize (inout b) {rng.choice([0, 7, 8, 15, 16, 23, 24])} 1)
    (let (w s) (dbuf_as_slice (read b)))
    (var q U32 {rng.choice([0, 1, 8, 16, 4294967288, 4294967295])})
    (var acc U64 0)
    (if (le32 (add32 q 8) (slice_len s))
      (then (assign acc (add64 acc (slice_load_u64_le s q)))))
    (if (le32 (add32 q 16) (slice_len s))
      (then
        (let (w v) (u8x16_load_slice s q))
        (assign acc (add64 acc (cast U64 (u8x16_movemask v))))))
    (if (gt64 acc 0) (then (return 0)))
    (return 0)"""
        lbl = "bce_u64_u8x16"
    elif op_kind == "resize_shrink":
        body = f"""
    (let (1 b) (dbuf_new U32 {max(1, n_init)}))
    (defer (dbuf_free b))
    (dbuf_resize (inout b) {max(4, n_init)} 2)
    (var i U32 0)
    (var acc U32 0)
    (if (lt32 i (dbuf_len b))
      (then
        (dbuf_trunc b {rng.choice([0, 1, 2])})
        (assign acc (add32 acc (dbuf_get b {rng.choice([0, 1, 2, 3])})))))
    (if (gt32 acc 99999) (then (return 1)))
    (return 0)"""
        lbl = "bce_resize_shrink"
    elif op_kind == "requires_notrap":
        header += """
(fn bce_req_get (params (read b (DynBuf U32)) (w i U32)) (ret U32)
  (requires (lt32 i (dbuf_len b)))
  (no_trap)
  (body (return (dbuf_get b i))))

(fn bce_req_mut (params (inout b (DynBuf U32)) (w i U32)) (ret U32)
  (requires (lt32 i (dbuf_len b)))
  (body
    (let (w v) (dbuf_get b i))
    (dbuf_clear b)
    (return v)))

(fn bce_req_div (params (w a U32) (w d U32) (w x U64) (w d64 U64)) (ret U64)
  (requires (ne32 d 0) (ne64 d64 0))
  (no_trap)
  (body (return (add64 (cast U64 (div32 a d)) (mod64 x d64)))))
"""
        idx_v = rng.randint(0, max(1, n_init + 2))
        d32 = rng.choice([0, 1, 2, 7])
        d64 = rng.choice(["0", "1", "4294967296"])
        post_oob = rng.choice([True, False])
        post_stmt = f"(assign acc (add32 acc (dbuf_get b {idx_v})))" if post_oob else "(assign acc (add32 acc 0))"
        body = f"""
    (let (1 b) (dbuf_new U32 {max(1, n_init)}))
    (defer (dbuf_free b))
    (dbuf_resize (inout b) {n_init} 11)
    (let (w i U32) {idx_v})
    (let (w d U32) {d32})
    (let (w d64 U64) {d64})
    (var acc U32 0)
    (if (andb (ne32 d 0) (ne64 d64 0))
      (then (assign acc (add32 acc (cast U32 (bce_req_div 100 d 8589934593 d64))))))
    (if (lt32 i (dbuf_len b))
      (then
        (assign acc (add32 acc (bce_req_get (read b) i)))
        (assign acc (add32 acc (bce_req_mut (inout b) i)))
        {post_stmt}))
    (if (gt32 acc 99999999) (then (return 1)))
    (return 0)"""
        lbl = "bce_requires_notrap"
    elif op_kind == "div_mod_bce":
        d32 = rng.choice([0, 1, 3, 5, 11])
        d64 = rng.choice(["0", "1", "4294967296", "8589934592"])
        body = f"""
    (let (1 b) (dbuf_new U32 {max(1, n_init)}))
    (defer (dbuf_free b))
    (dbuf_resize (inout b) {n_init} 13)
    (let (w d U32) {d32})
    (let (w d64 U64) {d64})
    (let (w big U64) (shl64 1 32))
    (var acc U64 0)
    (if (ne32 d 0) (then (assign acc (add64 acc (cast U64 (add32 (div32 99 d) (mod32 99 d)))))))
    (if (ne64 d64 0) (then (assign acc (add64 acc (add64 (div64 big d64) (mod64 big d64))))))
    (if (lt32 0 (dbuf_len b))
      (then
        (let (w r) (mod32 {extra_idx} (dbuf_len b)))
        (assign acc (add64 acc (cast U64 (dbuf_get b r))))))
    (if (eq32 d 0)
      (then
        (let (w _q) (div32 10 d))
        (assign acc (add64 acc (cast U64 _q)))))
    (if (gt64 acc 999999999999) (then (return 1)))
    (return 0)"""
        lbl = "bce_div_mod"
    elif op_kind == "branch_merge":
        body = f"""
    (let (1 b) (dbuf_new U32 {max(1, n_init)}))
    (defer (dbuf_free b))
    (dbuf_resize (inout b) {n_init} 4)
    (var i U32 {rng.randint(0, max(1, n_init + 2))})
    (if (lt32 i (dbuf_len b))
      (then (assign i (add32 i 0)))
      (else (assign i {rng.choice([0, 1, n_init])})))
    (let (w _v) (dbuf_get b i))
    (return 0)"""
        lbl = "bce_branch_merge"
    else:
        body = f"""
    (let (1 b) (dbuf_new U32 {max(1, n_init)}))
    (defer (dbuf_free b))
    (dbuf_resize (inout b) {n_init} 6)
    (var i U32 {rng.choice([0, 1, 4294967294, 4294967295])})
    (if (le32 (add32 i {delta}) (dbuf_len b))
      (then
        (let (w _v) (dbuf_get b i))
        (let (w _v2) (dbuf_get b (add32 i {max(0, delta - 1)})))))
    (if (le32 i (sub32 (dbuf_len b) {delta}))
      (then
        (let (w _v3) (dbuf_get b i))))
    (return 0)"""
        lbl = "bce_arith_wrap"

    return lbl, f"{header}\n(fn main (params) (ret U32)\n  (body{body}))\n"


# =============================================================================
# Engine 3: AST/S-expr + token + byte mutator
# =============================================================================

_IMPORT_RE = re.compile(r'\(import\s+"([^"]+)"\)')


def load_corpus_seeds(repo_root: Path, extra_dir: Optional[Path]) -> list[tuple[str, str]]:
    seeds: list[tuple[str, str]] = []
    candidates: list[Path] = []
    for sub in ("tests/fail", "tests/unit", "examples"):
        d = repo_root / sub
        if d.is_dir():
            candidates.extend(sorted(d.glob("*.kn")))
    if extra_dir and extra_dir.is_dir():
        candidates.extend(sorted(extra_dir.glob("*.kn")))
    for p in candidates:
        try:
            txt = p.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        # Rewrite relative imports to absolute paths so mutated temp files resolve cleanly.
        # Skip files with missing imports.
        skip = False

        def repl(m: re.Match[str]) -> str:
            nonlocal skip
            imp = m.group(1)
            target = (p.parent / imp).resolve()
            if not target.exists():
                skip = True
                return m.group(0)
            return f'(import "{target}")'

        rewritten = _IMPORT_RE.sub(repl, txt)
        if skip or len(rewritten) > 12000:
            continue
        seeds.append((p.name, rewritten))
    return seeds


def mutate_source(rng: random.Random, src: str) -> str:
    n_ops = rng.randint(1, 5)
    out = src
    for _ in range(n_ops):
        op = rng.choice([
            "swap_mode",
            "inject_stmt",
            "dup_line",
            "del_line",
            "swap_lines",
            "extreme_lit",
            "swap_ident",
            "paren_chaos",
            "deep_nest",
            "bad_str",
            "splice_keyword",
            "truncate",
            "byte_flip",
        ])
        if op == "swap_mode":
            old = rng.choice(["(let (1 ", "(let (w ", "(let (0 ", "(let (~ ", "(read ", "(inout "])
            new = rng.choice(["(let (1 ", "(let (w ", "(let (0 ", "(let (~ ", "(read ", "(inout "])
            if old in out:
                out = out.replace(old, new, 1)
        elif op == "inject_stmt":
            lines = out.splitlines()
            if lines:
                stmt = rng.choice([
                    "(break)",
                    "(continue)",
                    "(return 0)",
                    "(return)",
                    "(defer (break))",
                    "(defer (return 0))",
                    "(consume b)",
                    "(dbuf_free b)",
                    "(dbuf_push b 1)",
                    "(secure_zero b)",
                    "(slice_split_mut sm 1 l r (return l))",
                    "(let (1 _fz) (dbuf_new U32 1))",
                    "(let (w _fz) (dbuf_as_slice (read b)))",
                    "(let (w _fz) (dbuf_as_slice_mut (inout b)))",
                    "(if true (then (break)) (else (continue)))",
                ])
                pos = rng.randint(0, len(lines))
                lines.insert(pos, "    " + stmt)
                out = "\n".join(lines)
        elif op == "dup_line":
            lines = out.splitlines()
            if lines:
                pos = rng.randrange(len(lines))
                lines.insert(pos, lines[pos])
                out = "\n".join(lines)
        elif op == "del_line":
            lines = out.splitlines()
            if len(lines) > 2:
                del lines[rng.randrange(len(lines))]
                out = "\n".join(lines)
        elif op == "swap_lines":
            lines = out.splitlines()
            if len(lines) > 2:
                i = rng.randrange(len(lines))
                j = rng.randrange(len(lines))
                lines[i], lines[j] = lines[j], lines[i]
                out = "\n".join(lines)
        elif op == "extreme_lit":
            lit = rng.choice([
                "0",
                "4294967295",
                "4294967296",
                "18446744073709551615",
                "99999999999999999999999999999",
                "-9223372036854775809",
                "0x",
                "0xFFFF_FFFF_FFFF_FFFF_FF",
                "-0",
                "1e9999",
                "''",
            ])
            m = re.search(r"\b\d+\b", out)
            if m:
                out = out[:m.start()] + lit + out[m.end():]
            else:
                out = out + f"\n(const BAD U32 {lit})\n"
        elif op == "swap_ident":
            repls = [
                ("b", "s"), ("s", "b"), ("sm", "b"), ("rx", "tx"), ("left", "right"),
                ("U32", "U64"), ("U64", "U8"), ("F64", "U32"), ("Bool", "U32"),
                ("Prop", "Type"), ("Type", "Prop"), ("refl", "0"), ("andb", "orb"),
                ("dbuf_get", "dbuf_set"), ("dbuf_free", "consume"),
            ]
            old, new = rng.choice(repls)
            out = re.sub(rf"\b{re.escape(old)}\b", new, out, count=1)
        elif op == "paren_chaos":
            if not out:
                continue
            pos = rng.randrange(len(out))
            tok = rng.choice(["(", ")", "()", "((", "))", " "])
            out = out[:pos] + tok + out[pos:]
        elif op == "deep_nest":
            depth = rng.choice([40, 80, 150, 260])
            nested = "(" * depth + "0" + ")" * depth
            out = out + f"\n(const _DEEP U32 {nested})\n"
        elif op == "bad_str":
            bad = rng.choice(['"unterminated', '"\\x"', '"\\0\\n\\t"', '"a\\'])
            out = out + "\n" + bad
        elif op == "splice_keyword":
            kw = rng.choice(C_KEYWORDS)
            out = out + f"\n(fn {kw} (params) (ret U32) (body (return 0)))\n"
        elif op == "truncate":
            if len(out) > 16:
                cut = rng.randint(1, len(out) - 1)
                out = out[:cut]
        elif op == "byte_flip":
            b = bytearray(out.encode("utf-8", errors="replace"))
            if b:
                idx = rng.randrange(len(b))
                b[idx] = rng.choice([0, 1, 9, 10, 34, 39, 40, 41, 59, 92, 127, 0xC3, 0xFF])
                out = b.decode("utf-8", errors="replace")
    return out


# =============================================================================
# Runner & Oracles
# =============================================================================

@dataclasses.dataclass
class Config:
    kernc: Path
    cc: str
    cc_arch_flags: list[str]
    cc_opt_flags: list[str]
    run_prefix: list[str]
    strict_c99: bool
    check_json: bool
    check_fmt: bool
    comp_timeout: float
    run_timeout: float
    base_seed: int
    keep_failures: Optional[Path]


@dataclasses.dataclass
class CaseResult:
    mode: str
    index: int
    subseed: int
    label: str
    status: str  # "ok", "fail"
    reason: str = ""
    detail: str = ""
    src: str = ""
    c_src: str = ""
    err_code: str = ""


def run_cmd(args: list[str], timeout: float, cwd: Optional[Path] = None) -> tuple[Optional[int], str, str]:
    try:
        p = subprocess.run(
            args,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=timeout,
            cwd=cwd,
        )
        return (
            p.returncode,
            p.stdout.decode("utf-8", errors="replace"),
            p.stderr.decode("utf-8", errors="replace"),
        )
    except subprocess.TimeoutExpired:
        return None, "", f"TIMEOUT after {timeout}s"


def detect_cc_libs(c_text: str) -> list[str]:
    libs: list[str] = []
    if "#include <math.h>" in c_text:
        libs.append("-lm")
    if "#include <pthread.h>" in c_text:
        libs.append("-lpthread")
    return libs


def compile_c99(cfg: Config, c_path: Path, out_path: Path, compile_only: bool, trap_exit: bool) -> tuple[Optional[int], str, str]:
    c_text = c_path.read_text(encoding="utf-8", errors="replace")
    args = [cfg.cc]
    args.extend(cfg.cc_arch_flags)
    args.extend(cfg.cc_opt_flags)
    args.extend(["-std=c99", "-Wall", "-Werror", "-pedantic"])
    if cfg.strict_c99:
        args.extend(["-Wextra", "-Wconversion", "-Wsign-conversion", "-Wstrict-prototypes", "-Wold-style-definition"])
    if trap_exit:
        args.extend(["-include", "stdlib.h", f"-DKN_TRAP()=exit({TRAP_EXIT_CODE})"])
    if compile_only:
        args.extend(["-c", str(c_path), "-o", str(out_path)])
    else:
        args.extend([str(c_path), "-o", str(out_path)])
        args.extend(detect_cc_libs(c_text))
    return run_cmd(args, cfg.comp_timeout)


def check_json_contract(cfg: Config, kn_path: Path, expect_ok: Optional[bool]) -> Optional[str]:
    rc, out, err = run_cmd([str(cfg.kernc), "check", "--json", str(kn_path)], cfg.comp_timeout)
    if rc is None:
        return f"check --json timeout"
    if is_crash_rc(rc) or has_sanitizer_error(out + err):
        return f"check --json crash/sanitizer rc={rc}: {(out + err)[:500]}"
    # JSON is emitted on stderr (or stdout on some builds)
    raw = err.strip() if err.strip() else out.strip()
    try:
        data = json.loads(raw)
    except json.JSONDecodeError as ex:
        return f"check --json invalid JSON ({ex}): {raw[:400]}"
    if not isinstance(data, dict) or "ok" not in data or "diagnostics" not in data:
        return f"check --json missing keys: {raw[:400]}"
    if expect_ok is True and data.get("ok") is not True:
        return f"check --json expected ok=true, got {raw[:400]}"
    if expect_ok is False and data.get("ok") is not False:
        return f"check --json expected ok=false, got {raw[:400]}"
    return None


def check_fmt_contract(cfg: Config, kn_path: Path, tmpdir: Path, expect_valid: bool) -> Optional[str]:
    rc, out, err = run_cmd([str(cfg.kernc), "fmt", str(kn_path)], cfg.comp_timeout)
    if rc is None:
        return "fmt timeout"
    if is_crash_rc(rc) or has_sanitizer_error(out + err):
        return f"fmt crash/sanitizer rc={rc}: {(out + err)[:500]}"
    if expect_valid:
        if rc != 0:
            return f"fmt failed on valid program rc={rc}: {err[:400]}"
        fmt_path = tmpdir / "formatted.kn"
        fmt_path.write_text(out, encoding="utf-8")
        rc2, out2, err2 = run_cmd([str(cfg.kernc), "fmt", "--check", str(fmt_path)], cfg.comp_timeout)
        if rc2 != 0:
            return f"fmt not idempotent rc={rc2}: {(out2 + err2)[:400]}"
        rc3, out3, err3 = run_cmd([str(cfg.kernc), "check", str(fmt_path)], cfg.comp_timeout)
        if rc3 != 0:
            return f"formatted valid program failed check rc={rc3}: {(out3 + err3)[:400]}"
    return None


def is_safe_to_exec(src: str) -> bool:
    for tok in UNSAFE_EXEC_TOKENS:
        if tok in src:
            return False
    return True


def has_main_fn(src: str) -> bool:
    return re.search(r"\(\s*fn\s+main\b", src) is not None


def exec_case(cfg: Config, mode: str, index: int, corpus: list[tuple[str, str]]) -> CaseResult:
    ss = sub_seed(cfg.base_seed, mode, index)
    rng = random.Random(ss)

    if mode == "valid":
        label = "valid_gen"
        src = gen_valid(rng)
        expect_ok: Optional[bool] = True
    elif mode == "invalid":
        label, src = gen_invalid(rng)
        expect_ok = False
    elif mode == "kernel":
        label, src, ok = gen_kernel(rng)
        expect_ok = ok
    elif mode == "bce":
        label, src = gen_bce(rng)
        expect_ok = True
    elif mode == "mutate":
        # 50% from corpus, 50% from fresh generated seeds
        if corpus and rng.random() < 0.50:
            cname, csrc = rng.choice(corpus)
            label = f"mut:{cname}"
            base = csrc
        else:
            pick = rng.choice(["valid", "invalid", "kernel", "bce"])
            if pick == "valid":
                label, base = "mut:valid", gen_valid(rng)
            elif pick == "invalid":
                nm, base = gen_invalid(rng)
                label = f"mut:{nm}"
            elif pick == "kernel":
                nm, base, _ = gen_kernel(rng)
                label = f"mut:{nm}"
            else:
                nm, base = gen_bce(rng)
                label = f"mut:{nm}"
        src = mutate_source(rng, base)
        expect_ok = None
    else:
        raise ValueError(f"unknown mode: {mode}")

    with tempfile.TemporaryDirectory(prefix="kn_fuzz_") as td:
        tmpdir = Path(td)
        kn_path = tmpdir / "case.kn"
        c_path = tmpdir / "case.c"
        bin_path = tmpdir / "case_bin"
        kn_path.write_text(src, encoding="utf-8")

        rc, out, err = run_cmd([str(cfg.kernc), "check", str(kn_path)], cfg.comp_timeout)
        combined = out + err
        if rc is None:
            # Timeout on mutated deeply nested or huge input is worth flagging if not mutate-deep
            if mode == "mutate":
                return CaseResult(mode, index, ss, label, "fail", "KERNC_TIMEOUT", combined, src)
            return CaseResult(mode, index, ss, label, "fail", "KERNC_TIMEOUT", combined, src)
        if is_crash_rc(rc) or has_sanitizer_error(combined):
            return CaseResult(mode, index, ss, label, "fail", "KERNC_CRASH", f"rc={rc}\n{combined}", src)

        if cfg.check_json:
            jerr = check_json_contract(cfg, kn_path, expect_ok if rc in (0, 1) and expect_ok is not None else None)
            if jerr:
                return CaseResult(mode, index, ss, label, "fail", "JSON_ERROR", jerr, src)

        if cfg.check_fmt:
            ferr = check_fmt_contract(cfg, kn_path, tmpdir, expect_valid=(mode == "valid" and rc == 0))
            if ferr:
                return CaseResult(mode, index, ss, label, "fail", "FMT_ERROR", ferr, src)

        # Check expectation
        if expect_ok is True and rc != 0:
            return CaseResult(mode, index, ss, label, "fail", "FALSE_POSITIVE", f"rc={rc}\n{combined}", src)

        if expect_ok is False and rc == 0:
            # Try building + compiling + running to collect proof of real unsoundness/UB
            detail = "accepted by kernc check (rc=0)"
            c_src = ""
            brc, bout, berr = run_cmd([str(cfg.kernc), "build", str(kn_path), "-o", str(c_path)], cfg.comp_timeout)
            detail += f"\nbuild rc={brc}: {(bout + berr)[:500]}"
            if brc == 0 and c_path.exists():
                c_src = c_path.read_text(encoding="utf-8", errors="replace")
                if has_main_fn(src) and is_safe_to_exec(src):
                    crc, cout, cerr = compile_c99(cfg, c_path, bin_path, compile_only=False, trap_exit=True)
                    detail += f"\ncc rc={crc}: {(cout + cerr)[:500]}"
                    if crc == 0 and bin_path.exists():
                        rrc, rout, rerr = run_cmd(cfg.run_prefix + [str(bin_path)], cfg.run_timeout)
                        detail += f"\nrun rc={rrc}: {(rout + rerr)[:500]}"
            return CaseResult(mode, index, ss, label, "fail", "SOUNDNESS_FALSE_NEGATIVE", detail, src, c_src)

        # For valid programs and surviving mutants (rc == 0): build, compile strict C99, execute
        if rc == 0:
            brc, bout, berr = run_cmd([str(cfg.kernc), "build", str(kn_path), "-o", str(c_path)], cfg.comp_timeout)
            bcomb = bout + berr
            if brc is None:
                return CaseResult(mode, index, ss, label, "fail", "BUILD_TIMEOUT", bcomb, src)
            if is_crash_rc(brc) or has_sanitizer_error(bcomb):
                return CaseResult(mode, index, ss, label, "fail", "BUILD_CRASH", f"rc={brc}\n{bcomb}", src)
            if brc != 0:
                return CaseResult(mode, index, ss, label, "fail", "BUILD_FAILED", f"rc={brc}\n{bcomb}", src)

            c_src = c_path.read_text(encoding="utf-8", errors="replace")
            runnable = has_main_fn(src) and is_safe_to_exec(src)
            if not runnable:
                # Still verify strict ISO C99 codegen with -c!
                obj_path = tmpdir / "case.o"
                crc, cout, cerr = compile_c99(cfg, c_path, obj_path, compile_only=True, trap_exit=False)
                if crc != 0:
                    return CaseResult(mode, index, ss, label, "fail", "C99_COMPILE_FAIL", f"rc={crc}\n{cout + cerr}", src, c_src)
                return CaseResult(mode, index, ss, label, "ok")

            crc, cout, cerr = compile_c99(cfg, c_path, bin_path, compile_only=False, trap_exit=(mode in ("mutate", "bce")))
            if crc != 0:
                return CaseResult(mode, index, ss, label, "fail", "C99_COMPILE_FAIL", f"rc={crc}\n{cout + cerr}", src, c_src)

            rrc, rout, rerr = run_cmd(cfg.run_prefix + [str(bin_path)], cfg.run_timeout)
            rcomb = rout + rerr
            if rrc is None:
                if mode == "mutate":
                    # Mutated loop may legitimately be non-terminating
                    return CaseResult(mode, index, ss, label, "ok")
                return CaseResult(mode, index, ss, label, "fail", "RUN_TIMEOUT", rcomb, src, c_src)
            if has_sanitizer_error(rcomb):
                return CaseResult(mode, index, ss, label, "fail", "RUNTIME_UB_OR_ASAN", f"rc={rrc}\n{rcomb}", src, c_src)
            if is_crash_rc(rrc):
                return CaseResult(mode, index, ss, label, "fail", "RUNTIME_CRASH", f"rc={rrc}\n{rcomb}", src, c_src)
            if mode == "bce" and rrc not in (0, TRAP_EXIT_CODE):
                return CaseResult(mode, index, ss, label, "fail", "BCE_UNEXPECTED_EXIT", f"rc={rrc}\n{rcomb}", src, c_src)
            if mode == "valid" and rrc != 0:
                return CaseResult(mode, index, ss, label, "fail", "VALID_NONZERO_EXIT", f"rc={rrc}\n{rcomb}", src, c_src)
            if mode == "kernel" and expect_ok is True and rrc != 0:
                return CaseResult(mode, index, ss, label, "fail", "KERNEL_NONZERO_EXIT", f"rc={rrc}\n{rcomb}", src, c_src)

        ec = ""
        if mode == "invalid" and rc != 0:
            m = re.search(r"error\[(E\d{4})\]", combined)
            ec = m.group(1) if m else "OTHER"
        return CaseResult(mode, index, ss, label, "ok", err_code=ec)


def save_failure(keep_dir: Path, cfg: Config, res: CaseResult) -> None:
    keep_dir.mkdir(parents=True, exist_ok=True)
    stem = f"fail_{res.mode}_{res.index}_seed{res.subseed}_{re.sub(r'[^a-zA-Z0-9_-]', '_', res.label)[:40]}"
    (keep_dir / f"{stem}.kn").write_text(res.src, encoding="utf-8")
    if res.c_src:
        (keep_dir / f"{stem}.c").write_text(res.c_src, encoding="utf-8")
    repro = f"{sys.executable} {Path(__file__).name} --seed {cfg.base_seed} --repro {res.mode} {cfg.base_seed} {res.index}"
    report = (
        f"mode: {res.mode}\n"
        f"index: {res.index}\n"
        f"subseed: {res.subseed}\n"
        f"label: {res.label}\n"
        f"reason: {res.reason}\n"
        f"repro: {repro}\n"
        f"\n--- detail ---\n{res.detail}\n"
    )
    (keep_dir / f"{stem}.txt").write_text(report, encoding="utf-8")


def gen_repro_source(mode: str, base_seed: int, index: int, corpus: list[tuple[str, str]]) -> tuple[str, str]:
    ss = sub_seed(base_seed, mode, index)
    rng = random.Random(ss)
    if mode == "valid":
        return "valid_gen", gen_valid(rng)
    if mode == "invalid":
        return gen_invalid(rng)
    if mode == "kernel":
        nm, src, _ = gen_kernel(rng)
        return nm, src
    if mode == "bce":
        return gen_bce(rng)
    if mode == "mutate":
        if corpus and rng.random() < 0.50:
            cname, csrc = rng.choice(corpus)
            return f"mut:{cname}", mutate_source(rng, csrc)
        pick = rng.choice(["valid", "invalid", "kernel"])
        if pick == "valid":
            return "mut:valid", mutate_source(rng, gen_valid(rng))
        if pick == "invalid":
            nm, base = gen_invalid(rng)
            return f"mut:{nm}", mutate_source(rng, base)
        nm, base, _ = gen_kernel(rng)
        return f"mut:{nm}", mutate_source(rng, base)
    raise ValueError(f"unknown mode: {mode}")


def main() -> int:
    ap = argparse.ArgumentParser(description="Deterministic QTT/MVS fuzzer for Kernite")
    ap.add_argument("--kernc", type=Path, default=DEFAULT_KERNC, help="path to kernc binary")
    ap.add_argument("--cc", type=str, default=os.environ.get("CC", "cc"), help="C99 compiler")
    ap.add_argument("--seed", type=int, default=20261226, help="base deterministic seed")
    ap.add_argument("--valid", type=int, default=50, help="number of valid generated programs")
    ap.add_argument("--invalid", type=int, default=100, help="number of invalid adversarial programs")
    ap.add_argument("--mutate", type=int, default=100, help="number of mutated programs")
    ap.add_argument("--kernel", type=int, default=40, help="number of dependent kernel programs")
    ap.add_argument("--bce", type=int, default=40, help="number of BCE soundness programs")
    ap.add_argument("--jobs", type=int, default=min(4, os.cpu_count() or 1), help="worker threads")
    ap.add_argument("--asan", action="store_true", help="compile generated C99 with ASan+UBSan")
    ap.add_argument("--strict-c99", action="store_true", help="enable -Wextra -Wconversion -Wsign-conversion etc.")
    ap.add_argument("--check-json", action="store_true", help="validate kernc check --json contract")
    ap.add_argument("--check-fmt", action="store_true", help="fuzz kernc fmt and check idempotency on valid cases")
    ap.add_argument("--timeout", type=float, default=10.0, help="timeout (s) per compiler command")
    ap.add_argument("--run-timeout", type=float, default=5.0, help="timeout (s) per generated binary")
    ap.add_argument("--keep-failures", type=Path, default=None, help="directory to store failing reproducers")
    ap.add_argument("--corpus-dir", type=Path, default=None, help="optional extra corpus directory")
    ap.add_argument("--repro", nargs=3, metavar=("MODE", "SEED", "INDEX"), help="print source for one exact case and exit")
    ap.add_argument("--dump", type=Path, default=None, help="write --repro output to path")
    ap.add_argument("--max-failures", type=int, default=25, help="stop printing after this many failures")
    args = ap.parse_args()

    corpus = load_corpus_seeds(REPO_ROOT, args.corpus_dir)

    if args.repro:
        mode, seed_s, idx_s = args.repro
        label, src = gen_repro_source(mode, int(seed_s), int(idx_s), corpus)
        if args.dump:
            args.dump.write_text(src, encoding="utf-8")
            print(f"wrote {label} ({len(src)} bytes) to {args.dump}")
        else:
            sys.stdout.write(src)
        return 0

    if not args.kernc.exists():
        print(f"FAIL: kernc not found: {args.kernc}", file=sys.stderr)
        return 2

    if args.asan:
        opt_flags = ["-O1", "-g", "-fsanitize=address,undefined", "-fno-omit-frame-pointer"]
    else:
        opt_flags = shlex.split(os.environ.get("CC_OPT_FLAGS", "-O2"))
    arch_flags = shlex.split(os.environ.get("CC_ARCH_FLAGS", ""))
    run_prefix = shlex.split(os.environ.get("RUN_PREFIX", ""))

    cfg = Config(
        kernc=args.kernc.resolve(),
        cc=args.cc,
        cc_arch_flags=arch_flags,
        cc_opt_flags=opt_flags,
        run_prefix=run_prefix,
        strict_c99=args.strict_c99,
        check_json=args.check_json,
        check_fmt=args.check_fmt,
        comp_timeout=args.timeout,
        run_timeout=args.run_timeout,
        base_seed=args.seed,
        keep_failures=args.keep_failures,
    )

    # Pre-flight: BASE_PREAMBLE must typecheck cleanly so invalid tests cannot be masked.
    with tempfile.TemporaryDirectory(prefix="kn_fuzz_pre_") as td:
        pf = Path(td) / "preamble.kn"
        pf.write_text(BASE_PREAMBLE + "\n(fn main (params) (ret U32) (body (return 0)))\n", encoding="utf-8")
        prc, pout, perr = run_cmd([str(cfg.kernc), "check", str(pf)], cfg.comp_timeout)
        if prc != 0:
            print(f"FAIL: BASE_PREAMBLE failed kernc check (rc={prc}):\n{pout}{perr}", file=sys.stderr)
            return 2

    jobs: list[tuple[str, int]] = []
    for mode, count in (("valid", args.valid), ("invalid", args.invalid), ("mutate", args.mutate), ("kernel", args.kernel), ("bce", args.bce)):
        for i in range(count):
            jobs.append((mode, i))

    t0 = time.monotonic()
    counts = {"valid": 0, "invalid": 0, "mutate": 0, "kernel": 0, "bce": 0}
    fails: list[CaseResult] = []
    inv_codes: dict[str, int] = {}
    inv_by_label: dict[str, set[str]] = {}
    with ThreadPoolExecutor(max_workers=max(1, args.jobs)) as ex:
        futs = [ex.submit(exec_case, cfg, mode, idx, corpus) for mode, idx in jobs]
        for fut in as_completed(futs):
            res = fut.result()
            if res.status == "ok":
                counts[res.mode] += 1
                if res.mode == "invalid" and res.err_code:
                    inv_codes[res.err_code] = inv_codes.get(res.err_code, 0) + 1
                    inv_by_label.setdefault(res.label, set()).add(res.err_code)
            else:
                fails.append(res)
                if cfg.keep_failures is not None:
                    save_failure(cfg.keep_failures, cfg, res)

    elapsed = time.monotonic() - t0
    fails.sort(key=lambda r: (r.mode, r.index))
    print(
        f"fuzz_qtt_mvs seed={args.seed} "
        f"valid={counts['valid']}/{args.valid} "
        f"invalid={counts['invalid']}/{args.invalid} "
        f"mutate={counts['mutate']}/{args.mutate} "
        f"kernel={counts['kernel']}/{args.kernel} "
        f"bce={counts['bce']}/{args.bce} "
        f"corpus={len(corpus)} failures={len(fails)} elapsed={elapsed:.2f}s"
    )
    if inv_codes:
        codes_s = ", ".join(f"{k}={v}" for k, v in sorted(inv_codes.items()))
        print(f"invalid diagnostic codes: {codes_s}")
        unexpected = {lbl: sorted(cs) for lbl, cs in sorted(inv_by_label.items()) if cs & {"E0001", "E0002", "E0201", "OTHER"}}
        if unexpected:
            print(f"invalid labels hitting syntax/unknown-name errors: {unexpected}")
    if fails:
        by_key: dict[tuple[str, str, str], int] = {}
        for f in fails:
            k = (f.mode, f.reason, f.label)
            by_key[k] = by_key.get(k, 0) + 1
        print("Failure summary:")
        for (m, rsn, lbl), n in sorted(by_key.items(), key=lambda kv: (-kv[1], kv[0])):
            print(f"  {n:4d}x [{m}] {rsn} ({lbl})")
        print("Sample failures:")
        for f in fails[: args.max_failures]:
            first_detail = f.detail.strip().splitlines()[0] if f.detail.strip() else ""
            print(f"  - [{f.mode} #{f.index} seed={f.subseed}] {f.reason} {f.label}: {first_detail}")
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
