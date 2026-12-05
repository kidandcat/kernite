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
    qttc::compile(&fs::read_to_string(p).unwrap())
}

/// Compile C with the strict flags; run it if it has a main. Returns the exit code.
fn cc_and_run(name: &str, c: &str) -> Option<i32> {
    let dir = tmpdir();
    let cfile = dir.join(format!("{}.c", name));
    fs::write(&cfile, c).unwrap();
    let has_main = c.contains("int main(void)");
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
    let r = Command::new(&out).status().unwrap();
    r.code()
}

fn no_runtime(c: &str) {
    for bad in ["malloc", "calloc", "realloc", "free(", "refcount", "gc_", "#include <stdlib.h>"] {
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
    // the consumed linear handle is updated in place, not copied
    assert!(c.contains("u.baud = baud; /* in-place update of linear 'u' */"));
    assert!(c.contains("void uart_enable(Uart* restrict u)"));
    assert_eq!(cc_and_run("uart_driver", &c), Some(8));
}

#[test]
fn example_set_pixel_erases_proofs() {
    let c = compile_file(&root().join("examples/set_pixel.qtt")).unwrap();
    no_runtime(&c);
    // exactly the C of the design document: n and h_ok are gone
    assert!(c.contains("void set_pixel(uint8_t* restrict buf, uint32_t idx, uint8_t val) {\n    buf[idx] = val;\n}"));
    assert!(!c.contains("h_ok"));
    assert!(!c.contains("Lt"));
    assert!(!c.contains("refl"));
    assert_eq!(cc_and_run("set_pixel", &c), Some(7));
}

#[test]
fn example_proofs_check_and_vanish() {
    let c = compile_file(&root().join("examples/proofs.qtt")).unwrap();
    // only defs/theorems: nothing reaches C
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
        let expect = src.lines().next().and_then(|l| l.strip_prefix("; expect: ")).unwrap_or_else(|| panic!("{:?}: missing '; expect:' line", p));
        match qttc::compile(&src) {
            Ok(_) => panic!("{:?} should have been rejected ({})", p, expect),
            Err(e) => assert!(e.contains(expect), "{:?}: expected error containing\n  {}\ngot\n  {}", p, expect, e),
        }
        n += 1;
    }
    assert!(n >= 15, "only {} negative tests found", n);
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
    // add recurses on its first argument, so this one needs induction
    fails("(theorem t (params (0 m Nat)) (ret (Eq Nat (add m 0) m)) refl)", "refl cannot prove");
    ok("(theorem t (params) (ret (Lt 3 4)) refl)");
    fails("(theorem t (params) (ret (Lt 4 4)) refl)", "refl cannot prove");
}

#[test]
fn vec_length_is_enforced() {
    ok("(def v (params) (ret (Vec 2 Nat)) (cons 1 (cons 2 nil)))");
    fails("(def v (params) (ret (Vec 3 Nat)) (cons 1 (cons 2 nil)))", "nil has length 0");
    // head of an empty vector is not even expressible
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
    // two shared reads are fine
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
