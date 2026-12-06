use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn tmpdir() -> PathBuf {
    let d = std::env::temp_dir().join(format!("qttc-tests-{}", std::process::id()));
    fs::create_dir_all(&d).unwrap();
    d
}

fn compile_file(p: &Path) -> Result<String, String> {
    qttc::compile_file(p)
}

/// Compile C with the strict flags; run it if it has a main. Returns the exit code.
fn cc_and_run_args(name: &str, c: &str, args: &[&str]) -> Option<i32> {
    let dir = tmpdir();
    let cfile = dir.join(format!("{}.c", name));
    fs::write(&cfile, c).unwrap();
    let has_main = c.contains("int main(");
    let out = dir.join(name);
    let mut cmd = Command::new("cc");
    cmd.args(["-std=c99", "-Wall", "-Werror", "-pedantic"]);
    if !has_main {
        cmd.arg("-c");
    }
    let st = cmd.arg(&cfile).arg("-o").arg(&out).output().expect("cc not found");
    assert!(st.status.success(), "cc failed for {}:\n{}\n{}", name, String::from_utf8_lossy(&st.stderr), c);
    if !has_main {
        return None;
    }
    let r = Command::new(&out).args(args).status().unwrap();
    r.code()
}

fn cc_and_run(name: &str, c: &str) -> Option<i32> {
    cc_and_run_args(name, c, &[])
}

fn no_runtime(c: &str) {
    for bad in ["malloc", "calloc", "realloc", "free(", "refcount", "gc_", "#include <stdlib.h>", "#include <stdio.h>"] {
        assert!(!c.contains(bad), "generated C mentions {}", bad);
    }
}

#[test]
fn example_vec_append_runs() {
    let c = compile_file(&root().join("examples/vec_append.qtt")).unwrap();
    no_runtime(&c);
    assert!(c.contains("uint32_t* restrict out"));
    assert_eq!(cc_and_run("vec_append", &c), Some(27));
}

#[test]
fn example_uart_driver_runs_in_place() {
    let c = compile_file(&root().join("examples/uart_driver.qtt")).unwrap();
    no_runtime(&c);
    assert!(c.contains("u.baud = baud; /* in-place update of linear 'u' */"));
    assert!(c.contains("void uart_enable(Uart* restrict u)"));
    assert_eq!(cc_and_run("uart_driver", &c), Some(8));
}

#[test]
fn example_set_pixel_erases_proofs() {
    let c = compile_file(&root().join("examples/set_pixel.qtt")).unwrap();
    no_runtime(&c);
    assert!(c.contains("void set_pixel(uint8_t* restrict buf, uint32_t idx, uint8_t val) {\n    buf[idx] = val;\n}"));
    assert!(!c.contains("h_ok"));
    assert!(!c.contains("Lt"));
    assert!(!c.contains("refl"));
    assert_eq!(cc_and_run("set_pixel", &c), Some(7));
}

#[test]
fn example_proofs_check_and_vanish() {
    let c = compile_file(&root().join("examples/proofs.qtt")).unwrap();
    for name in ["plus_zero", "add_comm", "append", "head", "vmap"] {
        assert!(!c.contains(name), "{} leaked into C", name);
    }
    assert_eq!(cc_and_run("proofs", &c), None);
}

#[test]
fn negative_tests_fail_with_expected_error() {
    let dir = root().join("tests/fail");
    let mut n = 0;
    let mut entries: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
    entries.sort();
    for p in entries {
        if p.extension().map_or(true, |e| e != "qtt") {
            continue;
        }
        let src = fs::read_to_string(&p).unwrap();
        let expect = src
            .lines()
            .next()
            .and_then(|l| l.strip_prefix("; expect: "))
            .unwrap_or_else(|| panic!("{:?}: missing '; expect:' line", p));
        match qttc::compile(&src) {
            Ok(_) => panic!("{:?} should have been rejected ({})", p, expect),
            Err(e) => assert!(e.contains(expect), "{:?}: expected error containing\n  {}\ngot\n  {}", p, expect, e),
        }
        n += 1;
    }
    assert!(n >= 25, "only {} negative tests found", n);
}

fn ok(src: &str) {
    if let Err(e) = qttc::compile(src) {
        panic!("expected success, got: {}", e);
    }
}

fn fails(src: &str, msg: &str) {
    match qttc::compile(src) {
        Ok(_) => panic!("expected failure containing '{}'", msg),
        Err(e) => assert!(e.contains(msg), "expected '{}', got: {}", msg, e),
    }
}

#[test]
fn definitional_equality_by_computation() {
    ok("(theorem t (params) (ret (Eq Nat (add 10 20) 30)) refl)");
    ok("(theorem t (params (0 m Nat)) (ret (Eq Nat (add 0 m) m)) refl)");
    fails("(theorem t (params (0 m Nat)) (ret (Eq Nat (add m 0) m)) refl)", "refl cannot prove");
    ok("(theorem t (params) (ret (Lt 3 4)) refl)");
    fails("(theorem t (params) (ret (Lt 4 4)) refl)", "refl cannot prove");
}

#[test]
fn vec_length_is_enforced() {
    ok("(def v (params) (ret (Vec 2 Nat)) (cons 1 (cons 2 nil)))");
    fails("(def v (params) (ret (Vec 3 Nat)) (cons 1 (cons 2 nil)))", "nil has length 0");
    ok("(def hd (params (0 n Nat) (w xs (Vec (S n) Nat))) (ret Nat) (match xs ((cons k h t) h)))");
    fails("(def hd (params (0 n Nat) (w xs (Vec n Nat))) (ret Nat) (match xs ((cons k h t) h)))", "missing clause nil");
}

#[test]
fn erased_params_cost_nothing() {
    let c = qttc::compile(
        "(fn id (params (0 T Type) (0 n Nat) (w x U32) (0 p (Eq Nat n n))) (ret U32) (body (return x)))",
    )
    .unwrap();
    assert!(c.contains("uint32_t id(uint32_t x)"));
}

#[test]
fn erased_let_proofs_and_theorem_calls_in_fn() {
    let c = qttc::compile(
        "(theorem pz (params (0 n Nat)) (ret (Eq Nat (add n Z) n)) (match n (Z refl) ((S k) (cong S (pz k)))))
         (fn f (params (w n Nat)) (ret Nat) (body (let (0 h) (pz n)) (return n)))",
    )
    .unwrap();
    assert!(!c.contains("pz"));
}

#[test]
fn exclusivity_two_inouts() {
    fails(
        "(fn sw (params (inout a (Array 2 U8)) (inout b (Array 2 U8))) (ret Unit) (body))
         (fn main (params) (ret U32) (body (local x (Array 2 U8) 0) (sw (inout x) (inout x)) (return 0)))",
        "Variable 'x' borrowed as 'inout' while already borrowed as 'inout'",
    );
    ok("(fn r2 (params (read a (Array 2 U8)) (read b (Array 2 U8))) (ret Unit) (body))
        (fn main (params) (ret U32) (body (local x (Array 2 U8) 0) (r2 (read x) (read x)) (return 0)))");
}

#[test]
fn anf_is_required() {
    fails(
        "(fn f (params (w a U32)) (ret U32) (body (let (w b) (add32 a (add32 a a))) (return b)))",
        "A-Normal Form",
    );
}

#[test]
fn strings_and_chars_run() {
    let src = r#"
    (fn main (params) (ret U32)
      (body
        (let (w s) "hello\n")
        (let (w n) (str_len s))
        (let (w c0) (str_get s 0))
        (let (w c5) (str_get s 5))
        (let (w eq1) (eq8 c0 'h'))
        (let (w eq2) (eq8 c5 '\n'))
        (let (w eq3) (str_eq s "hello\n"))
        (let (w ok1) (andb eq1 eq2))
        (let (w ok2) (andb ok1 eq3))
        (if ok2
          (then (return n))
          (else (return 99)))))
    "#;
    let c = qttc::compile(src).unwrap();
    no_runtime(&c);
    assert_eq!(cc_and_run("strings_chars", &c), Some(6));
}

#[test]
fn enums_and_match_run() {
    let src = r#"
    (enum Expr
      (Num U32)
      (Add U32 U32)
      (Zero))

    (fn eval_expr (params (w e Expr)) (ret U32)
      (body
        (match e
          ((Num x) (return x))
          ((Add a b)
            (let (w s) (add32 a b))
            (return s))
          (Zero (return 0)))))

    (fn main (params) (ret U32)
      (body
        (let (w e1) (Num 10))
        (let (w e2) (Add 7 5))
        (let (w e3) Zero)
        (let (w r1) (eval_expr e1))
        (let (w r2) (eval_expr e2))
        (let (w r3) (eval_expr e3))
        (let (w s1) (add32 r1 r2))
        (let (w s2) (add32 s1 r3))
        (return s2)))
    "#;
    let c = qttc::compile(src).unwrap();
    no_runtime(&c);
    assert_eq!(cc_and_run("enums_match", &c), Some(22));
}

#[test]
fn linear_enum_and_dynbuf_and_field_borrows_run() {
    let src = r#"
    (struct Item (key U32) (val U32))
    (struct State linear
      (items (DynBuf Item))
      (bytes (DynBuf U8))
      (count U32))

    (enum MaybeBuf linear
      (SomeBuf (DynBuf U32))
      (NoBuf))

    (fn copy_count (params (inout xs (DynBuf Item)) (read bs (DynBuf U8))) (ret U32)
      (body
        (let (w n) (dbuf_len bs))
        (let (w it) (Item n 7))
        (dbuf_push xs it)
        (let (w len) (dbuf_len xs))
        (return len)))

    (fn consume_maybe (params (1 mb MaybeBuf)) (ret U32)
      (body
        (match mb
          ((SomeBuf b)
            (let (w v) (dbuf_get b 0))
            (dbuf_free b)
            (return v))
          (NoBuf (return 0)))))

    (fn main (params) (ret U32)
      (body
        (let (1 b1) (dbuf_new Item 2))
        (let (1 b2) (dbuf_new U8 2))
        (let (1 st) (State b1 b2 0))
        (dbuf_push (field st bytes) 65)
        (dbuf_push (field st bytes) 66)
        (dbuf_push (field st bytes) 67)
        ; Disjoint field borrows on same linear struct: allowed by MVS!
        (let (w k) (copy_count (inout (field st items)) (read (field st bytes))))
        (let (w it) (dbuf_get (field st items) 0))
        (let (w key) (get it key))
        (let (w val) (get it val))
        (unpack st (items bytes _))
        (dbuf_free items)
        (dbuf_free bytes)
        (let (1 nb) (dbuf_new U32 1))
        (dbuf_push nb 11)
        (let (1 mb) (SomeBuf nb))
        (let (w mv) (consume_maybe mb))
        ; k=1, key=3, val=7, mv=11 -> sum = 22
        (let (w s1) (add32 k key))
        (let (w s2) (add32 s1 val))
        (let (w s3) (add32 s2 mv))
        (return s3)))
    "#;
    let c = qttc::compile(src).unwrap();
    assert_eq!(cc_and_run("dynbuf_fields", &c), Some(22));
}

#[test]
fn mutual_recursion_while_break_continue_run() {
    let src = r#"
    (fn is_even (params (w n U32)) (ret Bool)
      (body
        (let (w z) (eq32 n 0))
        (if z
          (then (return true))
          (else
            (let (w m) (sub32 n 1))
            (let (w r) (is_odd m))
            (return r)))))

    (fn is_odd (params (w n U32)) (ret Bool)
      (body
        (let (w z) (eq32 n 0))
        (if z
          (then (return false))
          (else
            (let (w m) (sub32 n 1))
            (let (w r) (is_even m))
            (return r)))))

    (fn main (params) (ret U32)
      (body
        (var i U32 0)
        (var sum U32 0)
        (while true
          (let (w done) (ge32 i 10))
          (if done (then (break)) (else))
          (let (w cur) i)
          (let (w nxt) (add32 i 1))
          (assign i nxt)
          (let (w ev) (is_even cur))
          (let (w odd) (notb ev))
          (if odd (then (continue)) (else))
          (let (w s2) (add32 sum cur))
          (assign sum s2))
        ; even numbers < 10: 0 + 2 + 4 + 6 + 8 = 20
        (return sum)))
    "#;
    let c = qttc::compile(src).unwrap();
    no_runtime(&c);
    assert_eq!(cc_and_run("mutual_while", &c), Some(20));
}

#[test]
fn file_io_and_cli_args_run() {
    let src = r#"
    (fn push_str (params (inout b (DynBuf U8)) (w s Str)) (ret Unit)
      (body
        (let (w n) (str_len s))
        (var i U32 0)
        (while true
          (let (w done) (ge32 i n))
          (if done (then (break)) (else))
          (let (w c) (str_get s i))
          (dbuf_push b c)
          (let (w i2) (add32 i 1))
          (assign i i2))))

    (fn main (params) (ret U32)
      (body
        (let (w argc) (io_argc))
        (let (w ok_argc) (ge32 argc 2))
        (if ok_argc (then) (else (return 91)))
        (let (1 path) (dbuf_new U8 64))
        (let (w got) (io_argv 1 path))
        (if got (then) (else (dbuf_free path) (return 92)))
        (let (1 msg) (dbuf_new U8 32))
        (push_str (inout msg) "hello qtt")
        (let (1 wf) (io_open_write path))
        (let (w wv) (io_is_valid wf))
        (if wv (then) (else (io_close wf) (dbuf_free msg) (dbuf_free path) (return 93)))
        (let (w wok) (io_write_buf wf msg))
        (io_close wf)
        (dbuf_free msg)
        (if wok (then) (else (dbuf_free path) (return 94)))
        (let (1 rf) (io_open_read path))
        (let (w rv) (io_is_valid rf))
        (if rv (then) (else (io_close rf) (dbuf_free path) (return 95)))
        (var cnt U32 0)
        (while true
          (let (w ch) (io_read_byte rf))
          (let (w eof) (eq32 ch 256))
          (if eof (then (break)) (else))
          (let (w c2) (add32 cnt 1))
          (assign cnt c2))
        (io_close rf)
        (dbuf_free path)
        ; "hello qtt" has 9 bytes
        (return cnt)))
    "#;
    let c = qttc::compile(src).unwrap();
    let test_file = tmpdir().join("io_test.txt");
    let path_str = test_file.to_str().unwrap();
    assert_eq!(cc_and_run_args("file_io", &c, &[path_str]), Some(9));
    assert_eq!(fs::read_to_string(&test_file).unwrap(), "hello qtt");
}

#[test]
fn extern_ffi_and_imports_run() {
    let dir = tmpdir().join("imp_test");
    fs::create_dir_all(&dir).unwrap();
    fs::write(
        dir.join("helper.qtt"),
        "(fn add_ten (params (w x U32)) (ret U32) (body (let (w y) (add32 x 10)) (return y)))\n",
    )
    .unwrap();
    let main_p = dir.join("main.qtt");
    fs::write(
        &main_p,
        r#"
        (import "helper.qtt")
        (import "helper.qtt") ; duplicate import is deduplicated
        (fn main (params) (ret U32)
          (body
            (let (w r) (add_ten 15))
            (return r)))
        "#,
    )
    .unwrap();
    let c = compile_file(&main_p).unwrap();
    no_runtime(&c);
    assert_eq!(cc_and_run("import_test", &c), Some(25));

    // extern FFI with erased multiplicity-0 argument
    let c_ext = qttc::compile(
        r#"
        (c_include "<stdlib.h>")
        (extern abs (params (0 proof Type) (w x U32)) (ret U32))
        (fn f (params (w x U32)) (ret U32)
          (body
            (let (w r) (abs Nat x))
            (return r)))
        "#,
    )
    .unwrap();
    assert!(c_ext.contains("#include <stdlib.h>"));
    assert!(c_ext.contains("extern uint32_t abs(uint32_t x);"));
    assert!(c_ext.contains("abs(x)"));
}
