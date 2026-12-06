//! Runtime (`fn`, σ=1) checker and C99 backend.
//!
//! Checks ANF, dependent types (erased 0 arguments), QTT multiplicities
//! (0 erased, 1 exactly once, w free), MVS borrows (read/inout + law of
//! exclusivity with field paths), enums/match, DynBuf, Str, File/io FFI,
//! and emits strict C99 at the same time. Erased (0) terms never reach C.

use crate::core::*;
use crate::elab::*;
use crate::sexp::Sexp;
use std::collections::HashSet;
use std::rc::Rc;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum LMode {
    Erased,
    Linear,
    Many,
    Inout,
    Read,
    /// stack array declared with `local`; only usable through borrows
    Place,
    /// mutable non-linear local declared with `var` (MVS: local values are mutable)
    Var,
}

#[derive(Clone)]
struct Local {
    name: String,
    level: usize,
    mode: LMode,
    cname: String,
    consumed: Option<usize>,
    bound_at: usize,
    loop_depth: usize,
    uses: usize,
    /// C value is reached through a pointer (inout params, read struct/enum/dbuf params)
    ptr: bool,
}

#[derive(Clone, Copy, PartialEq)]
enum Use {
    Move,
    Copy,
    Read,
    Inout,
}

struct Place {
    root_idx: usize,
    fields: Vec<String>,
    ty: Val,
    c_val: String,
    c_addr: String,
}

struct ExprRes {
    core: Option<Term>,
    ty: Val,
    c: String,
    /// in-place update: the new binding reuses this local's C storage
    alias: Option<usize>,
}

pub struct FnOut {
    pub proto: String,
    pub body: String,
}

struct FnChecker<'a> {
    ck: &'a mut Checker,
    fname: String,
    ret: Val,
    ctx: Ctx,
    locals: Vec<Local>,
    stmt: usize,
    loop_depth: usize,
    loop_scopes: Vec<usize>,
    out: Vec<String>,
    indent: usize,
    cnames: Vec<String>,
    is_main: bool,
    pos: crate::sexp::Pos,
}

const C_KEYWORDS: &[&str] = &[
    "auto", "break", "case", "char", "const", "continue", "default", "do", "double", "else", "enum",
    "extern", "float", "for", "goto", "if", "inline", "int", "long", "register", "restrict", "return",
    "short", "signed", "sizeof", "static", "struct", "switch", "typedef", "union", "unsigned", "void",
    "volatile", "while", "bool", "true", "false", "main", "uint8_t", "uint32_t", "size_t", "FILE",
    "NULL", "QttStr",
];

pub fn c_ident(s: &str) -> String {
    let mut r: String = s.chars().map(|c| if c.is_ascii_alphanumeric() { c } else { '_' }).collect();
    if C_KEYWORDS.contains(&r.as_str()) {
        r.push('_');
    }
    r
}

pub fn c_escape_str(s: &str) -> String {
    let mut out = String::from("\"");
    for b in s.bytes() {
        match b {
            b'\\' => out.push_str("\\\\"),
            b'"' => out.push_str("\\\""),
            b'\n' => out.push_str("\\n"),
            b'\r' => out.push_str("\\r"),
            b'\t' => out.push_str("\\t"),
            0 => out.push_str("\\000"),
            32..=126 => out.push(b as char),
            _ => out.push_str(&format!("\\{:03o}", b)),
        }
    }
    out.push('"');
    out
}

pub fn is_linear_ty(ck: &Checker, ty: &Val) -> bool {
    match ty {
        Val::Struct(s) => ck.structs.get(s).map_or(false, |d| d.linear),
        Val::Enum(s) => ck.enums.get(s).map_or(false, |d| d.linear),
        Val::DynBuf(_) | Val::File => true,
        _ => false,
    }
}

pub fn is_by_ref_read(ty: &Val) -> bool {
    matches!(ty, Val::Struct(_) | Val::Enum(_) | Val::Array(..) | Val::DynBuf(_))
}

pub fn ctype(ck: &Checker, ty: &Val) -> Option<String> {
    Some(match ty {
        Val::Nat | Val::U32 | Val::Fin(_) => "uint32_t".into(),
        Val::U8 => "uint8_t".into(),
        Val::Bool => "bool".into(),
        Val::Unit => "void".into(),
        Val::Str => "QttStr".into(),
        Val::File => "FILE*".into(),
        Val::DynBuf(a) => {
            if is_linear_ty(ck, a) || matches!(**a, Val::Unit | Val::Array(..)) {
                return None;
            }
            let ect = ctype(ck, a)?;
            format!("DynBuf_{}", ect)
        }
        Val::Struct(s) if ck.structs.contains_key(s) => c_ident(s),
        Val::Enum(s) if ck.enums.contains_key(s) => c_ident(s),
        _ => return None,
    })
}

pub fn register_runtime_ty(ck: &mut Checker, ty: &Val) {
    match ty {
        Val::Str => ck.used_str = true,
        Val::File => {
            ck.used_file = true;
            ck.record_dbuf("uint8_t");
        }
        Val::DynBuf(a) => {
            register_runtime_ty(ck, a);
            if let Some(ect) = ctype(ck, a) {
                ck.record_dbuf(&ect);
            }
        }
        Val::Array(_, a) => register_runtime_ty(ck, a),
        _ => {}
    }
}

const BINOPS_U32: &[(&str, &str, bool)] = &[
    ("add32", "+", false),
    ("sub32", "-", false),
    ("mul32", "*", false),
    ("div32", "/", false),
    ("mod32", "%", false),
    ("and32", "&", false),
    ("or32", "|", false),
    ("xor32", "^", false),
    ("shl32", "<<", false),
    ("shr32", ">>", false),
    ("lt32", "<", true),
    ("le32", "<=", true),
    ("gt32", ">", true),
    ("ge32", ">=", true),
    ("eq32", "==", true),
    ("ne32", "!=", true),
];

const BINOPS_U8: &[(&str, &str)] = &[
    ("eq8", "=="),
    ("ne8", "!="),
    ("lt8", "<"),
    ("le8", "<="),
    ("gt8", ">"),
    ("ge8", ">="),
];

const BINOPS_BOOL: &[(&str, &str)] = &[("andb", "&&"), ("orb", "||")];

fn extract_place_path(s: &Sexp) -> Option<(String, Vec<String>)> {
    if let Some(x) = s.atom() {
        return Some((x.to_string(), vec![]));
    }
    if let Some(items) = s.list() {
        if items.len() == 3 && items[0].atom() == Some("field") {
            let (root, mut fs) = extract_place_path(&items[1])?;
            let f = items[2].atom()?;
            fs.push(f.to_string());
            return Some((root, fs));
        }
    }
    None
}

fn paths_overlap(a: &(String, Vec<String>), b: &(String, Vec<String>)) -> bool {
    if a.0 != b.0 {
        return false;
    }
    let min_len = a.1.len().min(b.1.len());
    a.1[..min_len] == b.1[..min_len]
}

fn format_path(p: &(String, Vec<String>)) -> String {
    if p.1.is_empty() {
        p.0.clone()
    } else {
        format!("{}.{}", p.0, p.1.join("."))
    }
}

impl<'a> FnChecker<'a> {
    fn emit(&mut self, s: String) {
        self.out.push(format!("{}{}", "    ".repeat(self.indent), s));
    }

    fn fresh_cname(&mut self, name: &str) -> String {
        let base = c_ident(name);
        let mut c = base.clone();
        let mut i = 1;
        while self.cnames.contains(&c) {
            c = format!("{}_{}", base, i);
            i += 1;
        }
        self.cnames.push(c.clone());
        c
    }

    fn show(&self, v: &Val) -> String {
        self.ck.show_val(&self.ctx, v)
    }

    fn find(&self, name: &str) -> Option<usize> {
        self.locals.iter().rposition(|l| l.name == name)
    }

    fn push_local(&mut self, name: &str, ty: Val, value: Option<Val>, mode: LMode, ptr: bool) -> usize {
        let level = match value {
            Some(v) => self.ctx.define(name, ty, v),
            None => self.ctx.bind(name, ty),
        };
        let cname = if mode == LMode::Erased { String::new() } else { self.fresh_cname(name) };
        self.locals.push(Local {
            name: name.into(),
            level,
            mode,
            cname,
            consumed: None,
            bound_at: self.stmt,
            loop_depth: self.loop_depth,
            uses: 0,
            ptr,
        });
        self.locals.len() - 1
    }

    fn use_var(&mut self, s: &Sexp, name: &str, u: Use) -> R<usize> {
        let Some(i) = self.find(name) else {
            if self.ck.g.defs.contains_key(name) {
                return err(s, format!("'{}' is a def (erased, compile-time only) and cannot be used at runtime", name));
            }
            return err(s, format!("unknown variable '{}'", name));
        };
        let st = self.stmt;
        let lin_ty = is_linear_ty(self.ck, &self.ctx.types[self.locals[i].level]);
        let l = &mut self.locals[i];
        if l.mode == LMode::Erased {
            return err(
                s,
                format!(
                    "erased variable '{}' (multiplicity 0) cannot be used at runtime (statement {}); it only exists for types and proofs",
                    name, st
                ),
            );
        }
        if let Some(c) = l.consumed {
            return err(
                s,
                format!("Linear variable '{}' consumed at statement {}, cannot be accessed at statement {}", name, c, st),
            );
        }
        match (u, l.mode) {
            (Use::Move, LMode::Linear) => {
                if l.loop_depth < self.loop_depth {
                    return err(
                        s,
                        format!("Linear variable '{}' cannot be consumed inside a loop body (it is bound outside the loop and would be consumed many times)", name),
                    );
                }
                l.consumed = Some(st);
            }
            (Use::Move, LMode::Inout | LMode::Read) if lin_ty => {
                return err(s, format!("cannot move linear value out of borrowed parameter '{}' ({})", name, if l.mode == LMode::Inout { "inout" } else { "read" }));
            }
            (Use::Move | Use::Copy, LMode::Place) => {
                return err(s, format!("array '{}' cannot be passed by value; borrow it with (read {}) or (inout {})", name, name, name));
            }
            (Use::Copy, LMode::Linear) => {
                return err(
                    s,
                    format!(
                        "Linear variable '{}' (multiplicity 1) used in an unrestricted (w) position at statement {}; it must be consumed exactly once (pass it to a 1 parameter, return it, or borrow it with (read {}))",
                        name, st, name
                    ),
                );
            }
            (Use::Inout, LMode::Many) => {
                return err(s, format!("cannot borrow '{}' as inout: w bindings are immutable values (bind with 1 to mutate in place)", name));
            }
            (Use::Inout, LMode::Read) => {
                return err(s, format!("cannot borrow read-only parameter '{}' as inout", name));
            }
            _ => {}
        }
        l.uses += 1;
        Ok(i)
    }

    fn cval(&self, i: usize) -> String {
        let l = &self.locals[i];
        if l.ptr {
            format!("(*{})", l.cname)
        } else {
            l.cname.clone()
        }
    }

    fn caddr(&self, i: usize) -> String {
        let l = &self.locals[i];
        if l.ptr || l.mode == LMode::Place || matches!(self.ctx.types[l.level], Val::Array(..)) {
            l.cname.clone()
        } else {
            format!("&{}", l.cname)
        }
    }

    fn cfield(&self, i: usize, f: &str) -> String {
        let l = &self.locals[i];
        if l.ptr {
            format!("{}->{}", l.cname, c_ident(f))
        } else {
            format!("{}.{}", l.cname, c_ident(f))
        }
    }

    fn resolve_place(&mut self, s: &Sexp, u: Use) -> R<Place> {
        if let Some(x) = s.atom() {
            let i = self.use_var(s, x, u)?;
            let ty = self.ctx.types[self.locals[i].level].clone();
            let c_val = self.cval(i);
            let c_addr = self.caddr(i);
            return Ok(Place { root_idx: i, fields: vec![], ty, c_val, c_addr });
        }
        if let Some(items) = s.list() {
            if items.len() == 3 && items[0].atom() == Some("field") {
                let mut inner = self.resolve_place(&items[1], u)?;
                let Val::Struct(sn) = &inner.ty else {
                    return err(&items[1], format!("expected a struct, found {}", self.show(&inner.ty)));
                };
                let fname = items[2].atom().unwrap_or("");
                let sd = &self.ck.structs[sn];
                let Some((fn_exact, fty)) = sd.fields.iter().find(|(n, _)| n == fname).cloned() else {
                    return err(&items[2], format!("struct {} has no field '{}'", sn, items[2]));
                };
                let c_val = if inner.fields.is_empty() && self.locals[inner.root_idx].ptr {
                    format!("{}->{}", self.locals[inner.root_idx].cname, c_ident(&fn_exact))
                } else {
                    format!("{}.{}", inner.c_val, c_ident(&fn_exact))
                };
                let c_addr = format!("&{}", c_val);
                inner.fields.push(fn_exact);
                return Ok(Place { root_idx: inner.root_idx, fields: inner.fields, ty: fty, c_val, c_addr });
            }
        }
        err(s, format!("expected a variable or (field p f), found '{}'", s))
    }

    fn atom(&mut self, s: &Sexp, expected: Option<&Val>, u: Use) -> R<(Term, Val, String)> {
        match s {
            Sexp::Num(n, _) => match expected {
                Some(Val::Nat) => Ok((nat_term(*n), Val::Nat, format!("{}u", n))),
                Some(Val::U8) if *n <= 255 => Ok((Term::Lit(*n), Val::U8, format!("(uint8_t){}u", n))),
                _ if *n <= u32::MAX as u64 => Ok((Term::Lit(*n), Val::U32, format!("{}u", n))),
                _ => err(s, "literal does not fit in U32"),
            },
            Sexp::Str(st, _) => {
                self.ck.used_str = true;
                let c = format!("(QttStr){{(const uint8_t*){}, {}u}}", c_escape_str(st), st.len());
                Ok((Term::StrLit(st.clone()), Val::Str, c))
            }
            Sexp::Atom(a, _) if a == "true" || a == "false" => {
                Ok((Term::BoolLit(a == "true"), Val::Bool, a.clone()))
            }
            Sexp::Atom(a, _) if a == "Z" => Ok((Term::Zero, Val::Nat, "0u".into())),
            Sexp::Atom(a, _) if a == "unit" => Ok((Term::TT, Val::Unit, String::new())),
            Sexp::Atom(a, _) if self.ck.variants.contains_key(a) => {
                let (en, vidx) = self.ck.variants[a].clone();
                let (vname, ftys) = &self.ck.enums[&en].variants[vidx];
                if !ftys.is_empty() {
                    return err(s, format!("enum variant '{}' expects {} arguments", a, ftys.len()));
                }
                let c = format!("({}){{ .tag = {}_{} }}", c_ident(&en), c_ident(&en), c_ident(vname));
                Ok((Term::TT, Val::Enum(en), c))
            }
            Sexp::Atom(a, _) => {
                let i = self.use_var(s, a, u)?;
                let lv = self.locals[i].level;
                let ty = self.ctx.types[lv].clone();
                Ok((self.ctx.var_term(lv), ty, self.cval(i)))
            }
            _ => err(s, format!("arguments in fn must be atomic (A-Normal Form): bind '{}' with let first", s)),
        }
    }

    fn expect(&self, s: &Sexp, expected: &Val, found: &Val) -> R<()> {
        if !self.ck.g.conv(self.ctx.depth(), expected, found) {
            return err(
                s,
                format!("type mismatch in '{}': expected {}, found {}", s, self.show(expected), self.show(found)),
            );
        }
        Ok(())
    }

    fn typed_atom(&mut self, s: &Sexp, expected: &Val, u: Use) -> R<(Term, String)> {
        let (t, ty, c) = self.atom(s, Some(expected), u)?;
        self.expect(s, expected, &ty)?;
        Ok((t, c))
    }

    fn borrowed(&mut self, s: &Sexp, kw: &str) -> R<Place> {
        let ok = s.list().filter(|l| l.len() == 2 && l[0].atom() == Some(kw));
        let Some(l) = ok else {
            return err(s, format!("expected ({} x) for a {} parameter", kw, kw));
        };
        let u = if kw == "inout" { Use::Inout } else { Use::Read };
        self.resolve_place(&l[1], u)
    }

    fn eval(&self, t: &Term) -> Val {
        self.ck.g.eval(&self.ctx.env, t)
    }

    fn add_term(&self, a: Term, b: Term) -> Term {
        Term::App(Rc::new(Term::App(Rc::new(Term::Global("add".into())), Rc::new(a))), Rc::new(b))
    }

    /// Law of exclusivity: within one call, a place borrowed inout may not overlap any other argument.
    fn exclusivity(&self, args: &[Sexp], modes: &[PMode]) -> R<()> {
        let mut seen: Vec<((String, Vec<String>), &str)> = vec![];
        for (a, m) in args.iter().zip(modes) {
            let (path, kind) = match m {
                PMode::Zero => continue,
                PMode::Inout | PMode::Read => {
                    let kw = if *m == PMode::Inout { "inout" } else { "read" };
                    match a.list().filter(|l| l.len() == 2).and_then(|l| extract_place_path(&l[1])) {
                        Some(p) => (p, kw),
                        None => continue,
                    }
                }
                _ => match extract_place_path(a) {
                    Some(p) => (p, "value"),
                    None => continue,
                },
            };
            for (p2, k2) in &seen {
                if paths_overlap(&path, p2) && (kind == "inout" || *k2 == "inout") {
                    return err(
                        a,
                        format!(
                            "Variable '{}' borrowed as '{}' while already borrowed as '{}'",
                            format_path(&path),
                            kind,
                            k2
                        ),
                    );
                }
            }
            seen.push((path, kind));
        }
        Ok(())
    }

    fn check_two_places_disjoint(&self, s: &Sexp, p1: &Sexp, k1: &str, p2: &Sexp, k2: &str) -> R<()> {
        if let (Some(a), Some(b)) = (extract_place_path(p1), extract_place_path(p2)) {
            if paths_overlap(&a, &b) && (k1 == "inout" || k2 == "inout") {
                return err(
                    s,
                    format!(
                        "Variable '{}' borrowed as '{}' while already borrowed as '{}'",
                        format_path(&b),
                        k2,
                        k1
                    ),
                );
            }
        }
        Ok(())
    }

    fn call(&mut self, e: &Sexp, fname: &str, args: &[Sexp]) -> R<ExprRes> {
        let Some(sig) = self.ck.fns.get(fname) else { unreachable!() };
        let params: Vec<(PMode, String, Term)> = sig.params.clone();
        let ret = sig.ret.clone();
        if args.len() != params.len() {
            return err(e, format!("'{}' expects {} arguments, got {}", fname, params.len(), args.len()));
        }
        let modes: Vec<PMode> = params.iter().map(|p| p.0).collect();
        self.exclusivity(args, &modes)?;
        let mut env: Env = vec![];
        let mut cargs = vec![];
        for ((m, pname, pty), a) in params.iter().zip(args) {
            let ty = self.ck.g.eval(&env, pty);
            let ctx_ty = ty.clone();
            match m {
                PMode::Zero => {
                    let ctx = self.ctx.clone();
                    let t = self.ck.check(&ctx, a, &ctx_ty).map_err(|er| format!("{}\n  in erased argument '{}' of '{}'", er, pname, fname))?;
                    env.push(self.eval(&t));
                }
                PMode::One | PMode::Many => {
                    let u = if *m == PMode::One { Use::Move } else { Use::Copy };
                    let (t, c) = self.typed_atom(a, &ctx_ty, u)?;
                    env.push(self.eval(&t));
                    cargs.push(c);
                }
                PMode::Inout | PMode::Read => {
                    let kw = if *m == PMode::Inout { "inout" } else { "read" };
                    let pl = self.borrowed(a, kw)?;
                    self.expect(a, &ctx_ty, &pl.ty)?;
                    if pl.fields.is_empty() {
                        let lv = self.locals[pl.root_idx].level;
                        env.push(self.ctx.env[lv].clone());
                    } else {
                        env.push(Val::var(self.ctx.depth()));
                    }
                    let scalar_read = *m == PMode::Read && !is_by_ref_read(&pl.ty);
                    cargs.push(if scalar_read { pl.c_val } else { pl.c_addr });
                }
            }
        }
        let rty = self.ck.g.eval(&env, &ret);
        register_runtime_ty(self.ck, &rty);
        Ok(ExprRes { core: None, ty: rty, c: format!("{}({})", c_ident(fname), cargs.join(", ")), alias: None })
    }

    fn arity(&self, e: &Sexp, args: &[Sexp], n: usize) -> R<()> {
        if args.len() != n {
            return err(e, format!("'{}' expects {} arguments, got {}", e.head().unwrap_or("?"), n, args.len()));
        }
        Ok(())
    }

    fn index(&mut self, e: &Sexp, n: &Val, i: &Sexp, proof: Option<&Sexp>) -> R<String> {
        let (it, ity, ic) = self.atom(i, Some(&Val::Nat), Use::Copy)?;
        match (&ity, proof) {
            (Val::Fin(m), None) => {
                self.expect(i, &Val::Fin(Rc::new(n.clone())), &Val::Fin(m.clone()))?;
            }
            (Val::Nat, Some(p)) => {
                let nt = self.ck.g.quote(self.ctx.depth(), n);
                let lt = Term::App(
                    Rc::new(Term::App(Rc::new(Term::Global("Lt".into())), Rc::new(it))),
                    Rc::new(nt),
                );
                let ltv = self.eval(&lt);
                let ctx = self.ctx.clone();
                self.ck.check(&ctx, p, &ltv)?;
            }
            (Val::Nat, None) => {
                return err(e, format!("index '{}' is a Nat: supply a proof of (Lt {} n) as last argument, or use a (Fin n) index", i, i))
            }
            _ => return err(i, format!("array index must be (Fin n) or Nat, found {}", self.show(&ity))),
        }
        Ok(ic)
    }

    fn array_of(&mut self, s: &Sexp, i: usize) -> R<(Val, Val)> {
        match &self.ctx.types[self.locals[i].level] {
            Val::Array(n, a) => Ok(((**n).clone(), (**a).clone())),
            other => err(s, format!("expected an Array, found {}", self.show(&other.clone()))),
        }
    }

    fn dbuf_elem(&self, s: &Sexp, ty: &Val) -> R<(Val, String)> {
        match ty {
            Val::DynBuf(a) => {
                let ect = ctype(self.ck, a).ok_or_else(|| format!("{}: invalid DynBuf element type", s.pos()))?;
                Ok(((**a).clone(), format!("DynBuf_{}", ect)))
            }
            other => err(s, format!("expected a DynBuf, found {}", self.show(other))),
        }
    }

    fn struct_field_of(&self, s: &Sexp, ty: &Val, f: &Sexp) -> R<(String, Val)> {
        let Val::Struct(sn) = ty else { return err(s, format!("expected a struct, found {}", self.show(ty))) };
        let fname = f.atom().unwrap_or("");
        let sd = &self.ck.structs[sn];
        match sd.fields.iter().find(|(n, _)| n == fname) {
            Some((n, t)) => Ok((n.clone(), t.clone())),
            None => err(f, format!("struct {} has no field '{}'", sn, f)),
        }
    }

    fn expr(&mut self, e: &Sexp, u: Use, expected: Option<&Val>) -> R<ExprRes> {
        let Some(items) = e.list() else {
            let (t, ty, c) = self.atom(e, expected, u)?;
            return Ok(ExprRes { core: Some(t), ty, c, alias: None });
        };
        let Some(head) = e.head() else { return err(e, "expected (op args...)") };
        let (head, args) = if head == "call" {
            match items.get(1).and_then(|h| h.atom()) {
                Some(h) => (h, &items[2..]),
                None => return err(e, "expected (call f args...)"),
            }
        } else {
            (head, &items[1..])
        };
        if let Some((_, op, cmp)) = BINOPS_U32.iter().find(|(n, _, _)| *n == head) {
            self.arity(e, args, 2)?;
            let (_, a) = self.typed_atom(&args[0], &Val::U32, Use::Copy)?;
            let (_, b) = self.typed_atom(&args[1], &Val::U32, Use::Copy)?;
            let ty = if *cmp { Val::Bool } else { Val::U32 };
            let c = if *cmp { format!("({} {} {})", a, op, b) } else { format!("(uint32_t)({} {} {})", a, op, b) };
            return Ok(ExprRes { core: None, ty, c, alias: None });
        }
        if let Some((_, op)) = BINOPS_U8.iter().find(|(n, _)| *n == head) {
            self.arity(e, args, 2)?;
            let (_, a) = self.typed_atom(&args[0], &Val::U8, Use::Copy)?;
            let (_, b) = self.typed_atom(&args[1], &Val::U8, Use::Copy)?;
            return Ok(ExprRes { core: None, ty: Val::Bool, c: format!("({} {} {})", a, op, b), alias: None });
        }
        if let Some((_, op)) = BINOPS_BOOL.iter().find(|(n, _)| *n == head) {
            self.arity(e, args, 2)?;
            let (_, a) = self.typed_atom(&args[0], &Val::Bool, Use::Copy)?;
            let (_, b) = self.typed_atom(&args[1], &Val::Bool, Use::Copy)?;
            return Ok(ExprRes { core: None, ty: Val::Bool, c: format!("({} {} {})", a, op, b), alias: None });
        }
        match head {
            "notb" => {
                self.arity(e, args, 1)?;
                let (_, a) = self.typed_atom(&args[0], &Val::Bool, Use::Copy)?;
                Ok(ExprRes { core: None, ty: Val::Bool, c: format!("(!({}))", a), alias: None })
            }
            "nat_add" => {
                self.arity(e, args, 2)?;
                let (ta, a) = self.typed_atom(&args[0], &Val::Nat, Use::Copy)?;
                let (tb, b) = self.typed_atom(&args[1], &Val::Nat, Use::Copy)?;
                Ok(ExprRes { core: Some(self.add_term(ta, tb)), ty: Val::Nat, c: format!("({} + {})", a, b), alias: None })
            }
            "nat_to_u32" | "u32_to_nat" | "fin_to_u32" | "fin_to_nat" | "u8_to_u32" | "u32_to_u8" => {
                self.arity(e, args, 1)?;
                let (_, ty, c) = self.atom(&args[0], None, Use::Copy)?;
                let ok = match head {
                    "nat_to_u32" => matches!(ty, Val::Nat),
                    "u32_to_nat" => matches!(ty, Val::U32),
                    "fin_to_u32" | "fin_to_nat" => matches!(ty, Val::Fin(_)),
                    "u8_to_u32" => matches!(ty, Val::U8),
                    _ => matches!(ty, Val::U32),
                };
                if !ok {
                    return err(&args[0], format!("'{}' does not accept a value of type {}", head, self.show(&ty)));
                }
                let (rty, c) = match head {
                    "fin_to_nat" | "u32_to_nat" => (Val::Nat, c),
                    "u32_to_u8" => (Val::U8, format!("(uint8_t)({})", c)),
                    "u8_to_u32" => (Val::U32, format!("(uint32_t)({})", c)),
                    _ => (Val::U32, c),
                };
                Ok(ExprRes { core: None, ty: rty, c, alias: None })
            }
            "fin_weaken" => {
                self.arity(e, args, 2)?;
                let ctx = self.ctx.clone();
                let mt = self.ck.check(&ctx, &args[0], &Val::Nat)?;
                let (_, ity, ic) = self.atom(&args[1], None, Use::Copy)?;
                let Val::Fin(n) = ity else { return err(&args[1], "fin_weaken expects a Fin index") };
                let nt = self.ck.g.quote(self.ctx.depth(), &n);
                let ty = Val::Fin(Rc::new(self.eval(&self.add_term(nt, mt))));
                Ok(ExprRes { core: None, ty, c: ic, alias: None })
            }
            "fin_shift" => {
                self.arity(e, args, 2)?;
                let (nt, nc) = self.typed_atom(&args[0], &Val::Nat, Use::Copy)?;
                let (_, jty, jc) = self.atom(&args[1], None, Use::Copy)?;
                let Val::Fin(m) = jty else { return err(&args[1], "fin_shift expects a Fin index") };
                let mt = self.ck.g.quote(self.ctx.depth(), &m);
                let ty = Val::Fin(Rc::new(self.eval(&self.add_term(nt, mt))));
                Ok(ExprRes { core: None, ty, c: format!("({} + {})", nc, jc), alias: None })
            }
            "str_len" => {
                self.arity(e, args, 1)?;
                self.ck.used_str = true;
                let (_, sc) = self.typed_atom(&args[0], &Val::Str, Use::Copy)?;
                Ok(ExprRes { core: None, ty: Val::U32, c: format!("({}).len", sc), alias: None })
            }
            "str_get" => {
                self.arity(e, args, 2)?;
                self.ck.used_str = true;
                let (_, sc) = self.typed_atom(&args[0], &Val::Str, Use::Copy)?;
                let (_, ic) = self.typed_atom(&args[1], &Val::U32, Use::Copy)?;
                Ok(ExprRes { core: None, ty: Val::U8, c: format!("({}).data[{}]", sc, ic), alias: None })
            }
            "str_eq" => {
                self.arity(e, args, 2)?;
                self.ck.used_str = true;
                self.ck.used_str_eq = true;
                let (_, ac) = self.typed_atom(&args[0], &Val::Str, Use::Copy)?;
                let (_, bc) = self.typed_atom(&args[1], &Val::Str, Use::Copy)?;
                Ok(ExprRes { core: None, ty: Val::Bool, c: format!("qtt_str_eq({}, {})", ac, bc), alias: None })
            }
            "dbuf_new" => {
                self.arity(e, args, 2)?;
                let ctx = self.ctx.clone();
                let tt = self.ck.check_type(&ctx, &args[0])?;
                let ety = self.eval(&tt);
                if is_linear_ty(self.ck, &ety) || matches!(ety, Val::Unit | Val::Array(..)) {
                    return err(&args[0], format!("DynBuf element type {} must be a non-linear runtime value type", self.show(&ety)));
                }
                let Some(ect) = ctype(self.ck, &ety) else {
                    return err(&args[0], format!("DynBuf element type {} has no runtime representation", self.show(&ety)));
                };
                register_runtime_ty(self.ck, &ety);
                let db_ct = self.ck.record_dbuf_new(&ect);
                let (_, capc) = self.typed_atom(&args[1], &Val::U32, Use::Copy)?;
                Ok(ExprRes {
                    core: None,
                    ty: Val::DynBuf(Rc::new(ety)),
                    c: format!("{}_new({})", db_ct, capc),
                    alias: None,
                })
            }
            "dbuf_len" => {
                self.arity(e, args, 1)?;
                let pl = self.resolve_place(&args[0], Use::Read)?;
                let _ = self.dbuf_elem(&args[0], &pl.ty)?;
                Ok(ExprRes { core: None, ty: Val::U32, c: format!("({})->len", pl.c_addr), alias: None })
            }
            "dbuf_get" => {
                self.arity(e, args, 2)?;
                let pl = self.resolve_place(&args[0], Use::Read)?;
                let (ety, _) = self.dbuf_elem(&args[0], &pl.ty)?;
                let (_, ic) = self.typed_atom(&args[1], &Val::U32, Use::Copy)?;
                Ok(ExprRes { core: None, ty: ety, c: format!("({})->data[{}]", pl.c_addr, ic), alias: None })
            }
            "dbuf_pop" => {
                self.arity(e, args, 1)?;
                let pl = self.resolve_place(&args[0], Use::Inout)?;
                let (ety, _) = self.dbuf_elem(&args[0], &pl.ty)?;
                Ok(ExprRes { core: None, ty: ety, c: format!("({})->data[--({})->len]", pl.c_addr, pl.c_addr), alias: None })
            }
            "io_open_read" | "io_open_write" => {
                self.arity(e, args, 1)?;
                self.ck.used_file = true;
                self.ck.used_open_file = true;
                self.ck.record_dbuf("uint8_t");
                let pl = self.resolve_place(&args[0], Use::Read)?;
                self.expect(&args[0], &Val::DynBuf(Rc::new(Val::U8)), &pl.ty)?;
                let mode = if head == "io_open_read" { "\"rb\"" } else { "\"wb\"" };
                Ok(ExprRes { core: None, ty: Val::File, c: format!("qtt_open_file({}, {})", pl.c_addr, mode), alias: None })
            }
            "io_is_valid" => {
                self.arity(e, args, 1)?;
                self.ck.used_file = true;
                self.ck.record_dbuf("uint8_t");
                let pl = self.resolve_place(&args[0], Use::Read)?;
                self.expect(&args[0], &Val::File, &pl.ty)?;
                Ok(ExprRes { core: None, ty: Val::Bool, c: format!("({} != NULL)", pl.c_val), alias: None })
            }
            "io_read_byte" => {
                self.arity(e, args, 1)?;
                self.ck.used_file = true;
                self.ck.used_read_byte = true;
                self.ck.record_dbuf("uint8_t");
                let pl = self.resolve_place(&args[0], Use::Inout)?;
                self.expect(&args[0], &Val::File, &pl.ty)?;
                Ok(ExprRes { core: None, ty: Val::U32, c: format!("qtt_read_byte({})", pl.c_val), alias: None })
            }
            "io_write_buf" => {
                self.arity(e, args, 2)?;
                self.ck.used_file = true;
                self.ck.used_write_buf = true;
                self.ck.record_dbuf("uint8_t");
                self.check_two_places_disjoint(e, &args[0], "inout", &args[1], "read")?;
                let fpl = self.resolve_place(&args[0], Use::Inout)?;
                self.expect(&args[0], &Val::File, &fpl.ty)?;
                let bpl = self.resolve_place(&args[1], Use::Read)?;
                self.expect(&args[1], &Val::DynBuf(Rc::new(Val::U8)), &bpl.ty)?;
                Ok(ExprRes { core: None, ty: Val::Bool, c: format!("qtt_write_buf({}, {})", fpl.c_val, bpl.c_addr), alias: None })
            }
            "io_argc" => {
                self.arity(e, args, 0)?;
                self.ck.used_args = true;
                self.ck.record_dbuf("uint8_t");
                Ok(ExprRes { core: None, ty: Val::U32, c: "(uint32_t)qtt_g_argc".into(), alias: None })
            }
            "io_argv" => {
                self.arity(e, args, 2)?;
                self.ck.used_args = true;
                self.ck.used_argv_push = true;
                self.ck.record_dbuf_push("uint8_t");
                let (_, ic) = self.typed_atom(&args[0], &Val::U32, Use::Copy)?;
                let bpl = self.resolve_place(&args[1], Use::Inout)?;
                self.expect(&args[1], &Val::DynBuf(Rc::new(Val::U8)), &bpl.ty)?;
                Ok(ExprRes { core: None, ty: Val::Bool, c: format!("qtt_argv_push({}, {})", ic, bpl.c_addr), alias: None })
            }
            "arr_get" => {
                if args.len() != 2 && args.len() != 3 {
                    return err(e, "expected (arr_get xs i) or (arr_get xs i proof)");
                }
                let Some(x) = args[0].atom() else { return err(&args[0], "expected an array variable") };
                let i = self.use_var(&args[0], x, Use::Read)?;
                let (n, a) = self.array_of(&args[0], i)?;
                let ic = self.index(e, &n, &args[1], args.get(2))?;
                Ok(ExprRes { core: None, ty: a, c: format!("{}[{}]", self.locals[i].cname, ic), alias: None })
            }
            "get" => {
                self.arity(e, args, 2)?;
                let pl = self.resolve_place(&args[0], Use::Read)?;
                let (f, fty) = self.struct_field_of(e, &pl.ty, &args[1])?;
                if is_linear_ty(self.ck, &fty) {
                    return err(e, format!("cannot copy linear field '{}' with get; borrow it with (field {} {}) or unpack the struct", f, args[0], f));
                }
                let c = if pl.fields.is_empty() && self.locals[pl.root_idx].ptr {
                    format!("{}->{}", self.locals[pl.root_idx].cname, c_ident(&f))
                } else {
                    format!("{}.{}", pl.c_val, c_ident(&f))
                };
                Ok(ExprRes { core: None, ty: fty, c, alias: None })
            }
            "setf" => {
                self.arity(e, args, 3)?;
                let Some(x) = args[0].atom() else { return err(&args[0], "expected a struct variable") };
                let i = self.use_var(&args[0], x, Use::Move)?;
                let ty = self.ctx.types[self.locals[i].level].clone();
                let (f, fty) = self.struct_field_of(e, &ty, &args[1])?;
                if is_linear_ty(self.ck, &fty) {
                    return err(e, format!("cannot overwrite linear field '{}' with setf; unpack the struct instead", f));
                }
                let (_, vc) = self.typed_atom(&args[2], &fty, Use::Copy)?;
                if self.locals[i].mode == LMode::Linear && !self.locals[i].ptr {
                    let lhs = self.cfield(i, &f);
                    self.emit(format!("{} = {}; /* in-place update of linear '{}' */", lhs, vc, x));
                    return Ok(ExprRes { core: None, ty, c: String::new(), alias: Some(i) });
                }
                let Val::Struct(sn) = &ty else { unreachable!() };
                let fields: Vec<String> = self.ck.structs[sn]
                    .fields
                    .iter()
                    .map(|(n, _)| if *n == f { vc.clone() } else { self.cfield(i, n) })
                    .collect();
                Ok(ExprRes { core: None, ty: ty.clone(), c: format!("({}){{{}}}", c_ident(sn), fields.join(", ")), alias: None })
            }
            _ if self.ck.structs.contains_key(head) => {
                let fields = self.ck.structs[head].fields.clone();
                if args.len() != fields.len() {
                    return err(e, format!("struct {} has {} fields, got {} values", head, fields.len(), args.len()));
                }
                let mut cs = vec![];
                for ((_, fty), a) in fields.iter().zip(args) {
                    let u_field = if is_linear_ty(self.ck, fty) { Use::Move } else { Use::Copy };
                    cs.push(self.typed_atom(a, fty, u_field)?.1);
                }
                Ok(ExprRes {
                    core: None,
                    ty: Val::Struct(head.into()),
                    c: format!("({}){{{}}}", c_ident(head), cs.join(", ")),
                    alias: None,
                })
            }
            _ if self.ck.variants.contains_key(head) => {
                let (en, vidx) = self.ck.variants[head].clone();
                let (vname, ftys) = self.ck.enums[&en].variants[vidx].clone();
                if args.len() != ftys.len() {
                    return err(e, format!("enum variant {} has {} fields, got {} values", head, ftys.len(), args.len()));
                }
                let mut cs = vec![];
                for (fty, a) in ftys.iter().zip(args) {
                    let u_field = if is_linear_ty(self.ck, fty) { Use::Move } else { Use::Copy };
                    cs.push(self.typed_atom(a, fty, u_field)?.1);
                }
                let c = if cs.is_empty() {
                    format!("({}){{ .tag = {}_{} }}", c_ident(&en), c_ident(&en), c_ident(&vname))
                } else {
                    format!(
                        "({}){{ .tag = {}_{}, .data = {{ .{} = {{ {} }} }} }}",
                        c_ident(&en),
                        c_ident(&en),
                        c_ident(&vname),
                        c_ident(&vname),
                        cs.join(", ")
                    )
                };
                Ok(ExprRes { core: None, ty: Val::Enum(en), c, alias: None })
            }
            _ if self.ck.fns.contains_key(head) => self.call(e, head, args),
            _ if self.ck.g.defs.contains_key(head) => err(
                e,
                format!("'{}' is a def (erased, compile-time only) and cannot be called at runtime; use it only in 0 positions", head),
            ),
            _ => err(e, format!("unknown function or operation '{}'", head)),
        }
    }

    fn block(&mut self, stmts: &[Sexp]) -> R<bool> {
        let mut diverged = false;
        for s in stmts {
            if diverged {
                return err(s, "unreachable statement after return/break/continue");
            }
            diverged = self.stmt(s)?;
        }
        Ok(diverged)
    }

    fn close_scope(&mut self, from: usize, depth: usize) -> R<()> {
        for l in &self.locals[from..] {
            if l.mode == LMode::Linear && l.consumed.is_none() {
                return Err(format!(
                    "Linear variable '{}' (bound at statement {}) is never consumed before the end of its block",
                    l.name, l.bound_at
                ));
            }
        }
        self.void_unused(from);
        self.locals.truncate(from);
        self.ctx.env.truncate(depth);
        self.ctx.types.truncate(depth);
        self.ctx.names.truncate(depth);
        Ok(())
    }

    fn pop_scope_diverged(&mut self, from: usize, depth: usize) {
        self.locals.truncate(from);
        self.ctx.env.truncate(depth);
        self.ctx.types.truncate(depth);
        self.ctx.names.truncate(depth);
    }

    fn void_unused(&mut self, from: usize) {
        let unused: Vec<String> = self.locals[from..]
            .iter()
            .filter(|l| l.uses == 0 && !matches!(l.mode, LMode::Erased) && !l.cname.is_empty())
            .map(|l| l.cname.clone())
            .collect();
        for c in unused {
            self.emit(format!("(void){};", c));
        }
    }

    fn linear_state(&self) -> Vec<Option<usize>> {
        self.locals.iter().map(|l| l.consumed).collect()
    }

    fn stmt(&mut self, s: &Sexp) -> R<bool> {
        self.stmt += 1;
        let Some(items) = s.list() else { return err(s, "expected a statement") };
        let head = s.head().unwrap_or("");
        let args = &items[1..];
        match head {
            "let" => {
                if args.len() != 2 {
                    return err(s, "expected (let (q x) expr) or (let (q x T) expr)");
                }
                let Some(b) = args[0].list().filter(|b| b.len() == 2 || b.len() == 3) else {
                    return err(&args[0], "expected binder (q x) or (q x T)");
                };
                let m = PMode::parse(&b[0])?;
                let x = check_name(&b[1])?;
                let ann = match b.get(2) {
                    Some(t) => {
                        let ctx = self.ctx.clone();
                        let tt = self.ck.check_type(&ctx, t)?;
                        Some(self.eval(&tt))
                    }
                    None => None,
                };
                match m {
                    PMode::Zero => {
                        let ctx = self.ctx.clone();
                        let (t, ty) = match &ann {
                            Some(a) => (self.ck.check(&ctx, &args[1], a)?, a.clone()),
                            None => self.ck.infer(&ctx, &args[1])?,
                        };
                        let v = self.eval(&t);
                        self.push_local(&x, ty, Some(v), LMode::Erased, false);
                    }
                    PMode::One | PMode::Many => {
                        let u = if m == PMode::One { Use::Move } else { Use::Copy };
                        let r = self.expr(&args[1], u, ann.as_ref())?;
                        if let Some(a) = &ann {
                            self.expect(&args[1], a, &r.ty)?;
                        }
                        if matches!(r.ty, Val::Unit) {
                            return err(s, "a Unit result cannot be bound; write the call as a statement");
                        }
                        register_runtime_ty(self.ck, &r.ty);
                        let Some(ct) = ctype(self.ck, &r.ty) else {
                            return err(s, format!("type {} has no runtime representation; bind it with multiplicity 0", self.show(&r.ty)));
                        };
                        if m == PMode::Many && is_linear_ty(self.ck, &r.ty) {
                            return err(s, format!("value of linear type {} must be bound with multiplicity 1, not w", self.show(&r.ty)));
                        }
                        let mode = if m == PMode::One { LMode::Linear } else { LMode::Many };
                        let v = r.core.as_ref().map(|t| self.eval(t));
                        let idx = self.push_local(&x, r.ty.clone(), v, mode, false);
                        if let Some(src) = r.alias {
                            let cn = self.locals[src].cname.clone();
                            self.cnames.retain(|c| *c != self.locals[idx].cname);
                            self.locals[idx].cname = cn;
                            self.locals[src].uses += 1;
                        } else {
                            let cn = self.locals[idx].cname.clone();
                            self.emit(format!("{} {} = {};", ct, cn, r.c));
                        }
                    }
                    _ => return err(&b[0], "let bindings take multiplicity 0, 1 or w"),
                }
            }
            "unpack" => {
                // (unpack x (v1 v2 ...))
                self.arity(s, args, 2)?;
                let Some(x) = args[0].atom() else { return err(&args[0], "expected a struct variable") };
                let Some(binders) = args[1].list() else { return err(&args[1], "expected binder list (v1 v2 ...)") };
                let i = self.use_var(&args[0], x, Use::Move)?;
                let ty = self.ctx.types[self.locals[i].level].clone();
                let Val::Struct(sn) = &ty else {
                    return err(&args[0], format!("unpack expects a struct, found {}", self.show(&ty)));
                };
                let fields = self.ck.structs[sn].fields.clone();
                if binders.len() != fields.len() {
                    return err(s, format!("struct {} has {} fields, got {} binders", sn, fields.len(), binders.len()));
                }
                for (b, (fname, fty)) in binders.iter().zip(fields.iter()) {
                    let is_wild = b.atom() == Some("_");
                    if is_wild {
                        if is_linear_ty(self.ck, fty) {
                            return err(b, format!("cannot ignore linear field '{}' with '_'", fname));
                        }
                        continue;
                    }
                    let bname = check_name(b)?;
                    let mode = if is_linear_ty(self.ck, fty) { LMode::Linear } else { LMode::Many };
                    let ct = ctype(self.ck, fty).unwrap();
                    let rhs = self.cfield(i, fname);
                    let idx = self.push_local(&bname, fty.clone(), None, mode, false);
                    let cn = self.locals[idx].cname.clone();
                    self.emit(format!("{} {} = {};", ct, cn, rhs));
                }
            }
            "local" => {
                if args.len() != 3 {
                    return err(s, "expected (local x (Array N T) init)");
                }
                let x = check_name(&args[0])?;
                let ctx = self.ctx.clone();
                let tt = self.ck.check_type(&ctx, &args[1])?;
                let ty = self.eval(&tt);
                let Val::Array(n, a) = &ty else { return err(&args[1], "local declares an (Array N T)") };
                let Some(len) = nat_value(n) else { return err(&args[1], "local array size must be a literal Nat") };
                if len == 0 {
                    return err(&args[1], "local array size must be > 0");
                }
                if is_linear_ty(self.ck, a) || matches!(**a, Val::Unit | Val::Array(..)) {
                    return err(&args[1], "array elements must be non-linear runtime value types");
                }
                register_runtime_ty(self.ck, a);
                let Some(ect) = ctype(self.ck, a) else {
                    return err(&args[1], "array elements must have a runtime representation");
                };
                let (_, ic) = self.typed_atom(&args[2], &a.clone(), Use::Copy)?;
                let idx = self.push_local(&x, ty.clone(), None, LMode::Place, false);
                let cn = self.locals[idx].cname.clone();
                if args[2].to_string() == "0" {
                    self.emit(format!("{} {}[{}] = {{0}};", ect, cn, len));
                } else {
                    self.emit(format!("{} {}[{}];", ect, cn, len));
                    self.emit(format!("for (uint32_t i_ = 0; i_ < {}u; i_++) {}[i_] = {};", len, cn, ic));
                }
            }
            "var" => {
                if args.len() != 3 {
                    return err(s, "expected (var x T init)");
                }
                let x = check_name(&args[0])?;
                let ctx = self.ctx.clone();
                let tt = self.ck.check_type(&ctx, &args[1])?;
                let ty = self.eval(&tt);
                let ok_var = match &ty {
                    Val::U8 | Val::U32 | Val::Bool | Val::Str => true,
                    Val::Struct(_) | Val::Enum(_) => !is_linear_ty(self.ck, &ty),
                    _ => false,
                };
                if !ok_var {
                    return err(&args[1], "var holds U8, U32, Bool, Str, or a non-linear struct/enum");
                }
                register_runtime_ty(self.ck, &ty);
                let (_, ic) = self.typed_atom(&args[2], &ty, Use::Copy)?;
                let ct = ctype(self.ck, &ty).unwrap();
                let idx = self.push_local(&x, ty, None, LMode::Var, false);
                let cn = self.locals[idx].cname.clone();
                self.emit(format!("{} {} = {};", ct, cn, ic));
            }
            "assign" => {
                self.arity(s, args, 2)?;
                let Some(x) = args[0].atom() else { return err(&args[0], "expected a var") };
                let i = self.use_var(&args[0], x, Use::Inout)?;
                if self.locals[i].mode != LMode::Var {
                    return err(s, format!("'{}' is not a var; only (var ...) locals can be assigned", x));
                }
                let ty = self.ctx.types[self.locals[i].level].clone();
                let (_, vc) = self.typed_atom(&args[1], &ty, Use::Copy)?;
                let cn = self.locals[i].cname.clone();
                self.emit(format!("{} = {};", cn, vc));
            }
            "set!" => {
                self.arity(s, args, 3)?;
                let pl = self.resolve_place(&args[0], Use::Inout)?;
                let (f, fty) = self.struct_field_of(s, &pl.ty, &args[1])?;
                if is_linear_ty(self.ck, &fty) {
                    return err(s, format!("cannot overwrite linear field '{}' with set!", f));
                }
                let (_, vc) = self.typed_atom(&args[2], &fty, Use::Copy)?;
                let lhs = if pl.fields.is_empty() && self.locals[pl.root_idx].ptr {
                    format!("{}->{}", self.locals[pl.root_idx].cname, c_ident(&f))
                } else {
                    format!("{}.{}", pl.c_val, c_ident(&f))
                };
                self.emit(format!("{} = {};", lhs, vc));
            }
            "arr_set" => {
                if args.len() != 3 && args.len() != 4 {
                    return err(s, "expected (arr_set xs i v) or (arr_set xs i v proof)");
                }
                let Some(x) = args[0].atom() else { return err(&args[0], "expected an array variable") };
                let i = self.use_var(&args[0], x, Use::Inout)?;
                let (n, a) = self.array_of(&args[0], i)?;
                let ic = self.index(s, &n, &args[1], args.get(3))?;
                let (_, vc) = self.typed_atom(&args[2], &a, Use::Copy)?;
                let cn = self.locals[i].cname.clone();
                self.emit(format!("{}[{}] = {};", cn, ic, vc));
            }
            "dbuf_free" => {
                self.arity(s, args, 1)?;
                let Some(x) = args[0].atom() else { return err(&args[0], "expected a DynBuf variable") };
                let i = self.use_var(&args[0], x, Use::Move)?;
                let ty = self.ctx.types[self.locals[i].level].clone();
                let _ = self.dbuf_elem(&args[0], &ty)?;
                let c = self.cval(i);
                self.emit(format!("free({}.data);", c));
            }
            "dbuf_push" => {
                self.arity(s, args, 2)?;
                let pl = self.resolve_place(&args[0], Use::Inout)?;
                let (ety, _) = self.dbuf_elem(&args[0], &pl.ty)?;
                let ect = ctype(self.ck, &ety).unwrap();
                let db_ct = self.ck.record_dbuf_push(&ect);
                let (_, vc) = self.typed_atom(&args[1], &ety, Use::Copy)?;
                self.emit(format!("{}_push({}, {});", db_ct, pl.c_addr, vc));
            }
            "dbuf_set" => {
                self.arity(s, args, 3)?;
                let pl = self.resolve_place(&args[0], Use::Inout)?;
                let (ety, _) = self.dbuf_elem(&args[0], &pl.ty)?;
                let (_, ic) = self.typed_atom(&args[1], &Val::U32, Use::Copy)?;
                let (_, vc) = self.typed_atom(&args[2], &ety, Use::Copy)?;
                self.emit(format!("({})->data[{}] = {};", pl.c_addr, ic, vc));
            }
            "dbuf_clear" => {
                self.arity(s, args, 1)?;
                let pl = self.resolve_place(&args[0], Use::Inout)?;
                let _ = self.dbuf_elem(&args[0], &pl.ty)?;
                self.emit(format!("({})->len = 0u;", pl.c_addr));
            }
            "dbuf_trunc" => {
                self.arity(s, args, 2)?;
                let pl = self.resolve_place(&args[0], Use::Inout)?;
                let _ = self.dbuf_elem(&args[0], &pl.ty)?;
                let (_, nc) = self.typed_atom(&args[1], &Val::U32, Use::Copy)?;
                self.emit(format!("({})->len = {};", pl.c_addr, nc));
            }
            "io_close" => {
                self.arity(s, args, 1)?;
                self.ck.used_file = true;
                self.ck.record_dbuf("uint8_t");
                let Some(x) = args[0].atom() else { return err(&args[0], "expected a File variable") };
                let i = self.use_var(&args[0], x, Use::Move)?;
                let ty = self.ctx.types[self.locals[i].level].clone();
                self.expect(&args[0], &Val::File, &ty)?;
                let c = self.cval(i);
                self.emit(format!("if ({}) fclose({});", c, c));
            }
            "io_print_stdout" | "io_print_stderr" => {
                self.arity(s, args, 1)?;
                self.ck.used_file = true;
                self.ck.used_write_buf = true;
                self.ck.record_dbuf("uint8_t");
                let pl = self.resolve_place(&args[0], Use::Read)?;
                self.expect(&args[0], &Val::DynBuf(Rc::new(Val::U8)), &pl.ty)?;
                let stream = if head == "io_print_stdout" { "stdout" } else { "stderr" };
                self.emit(format!("qtt_write_buf({}, {});", stream, pl.c_addr));
            }
            "consume" => {
                self.arity(s, args, 1)?;
                let Some(x) = args[0].atom() else { return err(&args[0], "expected a variable") };
                let i = self.use_var(&args[0], x, Use::Move)?;
                if self.locals[i].mode != LMode::Linear {
                    return err(s, format!("consume expects a linear (1) variable; '{}' is not linear", x));
                }
                let ty = &self.ctx.types[self.locals[i].level];
                if matches!(ty, Val::DynBuf(_) | Val::File) {
                    return err(s, format!("cannot use consume on {}; use dbuf_free or io_close", self.show(&ty.clone())));
                }
                let c = self.locals[i].cname.clone();
                self.emit(format!("(void){}; /* end of linear resource */", c));
            }
            "return" => {
                let ret = self.ret.clone();
                if matches!(ret, Val::Unit) {
                    if args.len() > 1 {
                        return err(s, "expected (return) or (return unit) for Unit fn");
                    }
                    if args.len() == 1 {
                        let _ = self.typed_atom(&args[0], &Val::Unit, Use::Copy)?;
                    }
                    self.finish(Some(String::new()))?;
                    return Ok(true);
                } else {
                    self.arity(s, args, 1)?;
                    let (_, c) = self.typed_atom(&args[0], &ret, Use::Move)?;
                    self.finish(Some(c))?;
                    return Ok(true);
                }
            }
            "break" | "continue" => {
                self.arity(s, args, 0)?;
                let Some(&loop_from) = self.loop_scopes.last() else {
                    return err(s, format!("'{}' is only allowed inside a loop", head));
                };
                for l in &self.locals[loop_from..] {
                    if l.mode == LMode::Linear && l.consumed.is_none() {
                        return err(
                            s,
                            format!(
                                "Linear variable '{}' (bound at statement {}) must be consumed before {}",
                                l.name, l.bound_at, head
                            ),
                        );
                    }
                }
                self.void_unused(loop_from);
                self.emit(format!("{};", head));
                return Ok(true);
            }
            "if" => {
                if args.len() != 3 || args[1].head() != Some("then") || args[2].head() != Some("else") {
                    return err(s, "expected (if c (then ...) (else ...))");
                }
                let (_, cc) = self.typed_atom(&args[0], &Val::Bool, Use::Copy)?;
                return self.branches(s, format!("if ({}) {{", cc), &args[1], &args[2], None);
            }
            "if_lt" => {
                let b = args.first().and_then(|b| b.list()).filter(|b| b.len() == 3);
                if args.len() != 3 || b.is_none() || args[1].head() != Some("then") || args[2].head() != Some("else") {
                    return err(s, "expected (if_lt (h i n) (then ...) (else ...))");
                }
                let b = b.unwrap();
                let h = check_name(&b[0])?;
                let (it, ic) = self.typed_atom(&b[1], &Val::Nat, Use::Copy)?;
                let (nt, nc) = self.typed_atom(&b[2], &Val::Nat, Use::Copy)?;
                let lt = Term::App(Rc::new(Term::App(Rc::new(Term::Global("Lt".into())), Rc::new(it))), Rc::new(nt));
                let ltv = self.eval(&lt);
                return self.branches(s, format!("if ({} < {}) {{", ic, nc), &args[1], &args[2], Some((h, ltv)));
            }
            "match" => {
                return self.stmt_match(s, args);
            }
            "while" => {
                if args.is_empty() {
                    return err(s, "expected (while cond stmts...)");
                }
                let (_, cc) = self.typed_atom(&args[0], &Val::Bool, Use::Copy)?;
                let (from, depth) = (self.locals.len(), self.ctx.depth());
                self.loop_depth += 1;
                self.loop_scopes.push(from);
                self.emit(format!("while ({}) {{", cc));
                self.indent += 1;
                let div = self.block(&args[1..])?;
                if !div {
                    self.close_scope(from, depth).map_err(|e| format!("{}: {}", s.pos(), e))?;
                } else {
                    self.pop_scope_diverged(from, depth);
                }
                self.indent -= 1;
                self.loop_scopes.pop();
                self.loop_depth -= 1;
                self.emit("}".into());
            }
            "for" => {
                let b = args.first().and_then(|b| b.list()).filter(|b| b.len() == 2);
                let Some(b) = b else { return err(s, "expected (for (i n) stmts...)") };
                let x = check_name(&b[0])?;
                let (nt, nc) = self.typed_atom(&b[1], &Val::Nat, Use::Copy)?;
                let nv = self.eval(&nt);
                let (from, depth) = (self.locals.len(), self.ctx.depth());
                self.loop_depth += 1;
                self.loop_scopes.push(from);
                let idx = self.push_local(&x, Val::Fin(Rc::new(nv)), None, LMode::Many, false);
                let cn = self.locals[idx].cname.clone();
                self.emit(format!("for (uint32_t {} = 0; {} < {}; {}++) {{", cn, cn, nc, cn));
                self.indent += 1;
                self.locals[idx].uses += 1;
                let div = self.block(&args[1..])?;
                if !div {
                    self.close_scope(from, depth).map_err(|e| format!("{}: {}", s.pos(), e))?;
                } else {
                    self.pop_scope_diverged(from, depth);
                }
                self.indent -= 1;
                self.loop_scopes.pop();
                self.loop_depth -= 1;
                self.emit("}".into());
            }
            _ => {
                let r = self.expr(s, Use::Copy, None)?;
                if !matches!(r.ty, Val::Unit) {
                    return err(s, format!("the result of '{}' (type {}) must be bound with let", s, self.show(&r.ty)));
                }
                self.emit(format!("{};", r.c));
            }
        }
        Ok(false)
    }

    fn stmt_match(&mut self, s: &Sexp, args: &[Sexp]) -> R<bool> {
        if args.len() < 2 {
            return err(s, "expected (match x (pat stmts...) ...)");
        }
        let scrut = &args[0];
        // Determine if scrutinee is linear or non-linear
        let scrut_is_linear = if let Some(x) = scrut.atom() {
            if let Some(i) = self.find(x) {
                self.locals[i].mode == LMode::Linear || is_linear_ty(self.ck, &self.ctx.types[self.locals[i].level])
            } else {
                false
            }
        } else {
            false
        };
        let pl = if scrut_is_linear {
            let Some(x) = scrut.atom() else { return err(scrut, "linear match scrutinee must be a variable") };
            let i = self.use_var(scrut, x, Use::Move)?;
            let ty = self.ctx.types[self.locals[i].level].clone();
            Place { root_idx: i, fields: vec![], ty, c_val: self.cval(i), c_addr: self.caddr(i) }
        } else {
            self.resolve_place(scrut, Use::Read)?
        };
        let Val::Enum(en) = pl.ty.clone() else {
            return err(scrut, format!("match in fn expects an enum, found {}", self.show(&pl.ty)));
        };
        let edef_variants = self.ck.enums[&en].variants.clone();
        let mut seen_variants: HashSet<usize> = HashSet::new();
        let mut has_wild = false;
        let mut parsed_clauses: Vec<(Option<usize>, Vec<String>, &[Sexp], &Sexp)> = vec![];

        for c in &args[1..] {
            let Some(cl) = c.list().filter(|l| !l.is_empty()) else {
                return err(c, "expected match clause (pattern stmts...)");
            };
            let pat = &cl[0];
            let body = &cl[1..];
            if pat.atom() == Some("_") {
                if has_wild {
                    return err(c, "duplicate wildcard '_' clause in match");
                }
                has_wild = true;
                parsed_clauses.push((None, vec![], body, c));
            } else {
                let (vname, bsexps): (&str, &[Sexp]) = match pat {
                    Sexp::Atom(a, _) => (a.as_str(), &[]),
                    Sexp::List(p, _) if !p.is_empty() => {
                        let Some(vn) = p[0].atom() else { return err(pat, "expected variant name in pattern") };
                        (vn, &p[1..])
                    }
                    _ => return err(pat, "bad match pattern"),
                };
                let Some(vidx) = edef_variants.iter().position(|(n, _)| n == vname) else {
                    return err(pat, format!("enum {} has no variant '{}'", en, vname));
                };
                if !seen_variants.insert(vidx) {
                    return err(c, format!("duplicate clause for variant '{}'", vname));
                }
                let expected_arity = edef_variants[vidx].1.len();
                if bsexps.len() != expected_arity {
                    return err(pat, format!("variant '{}' has {} fields, got {} pattern binders", vname, expected_arity, bsexps.len()));
                }
                let mut bnames = vec![];
                for (bs, fty) in bsexps.iter().zip(&edef_variants[vidx].1) {
                    if bs.atom() == Some("_") {
                        if is_linear_ty(self.ck, fty) {
                            return err(bs, format!("cannot ignore linear payload of variant '{}' with '_'", vname));
                        }
                        bnames.push("_".to_string());
                    } else {
                        bnames.push(check_name(bs)?);
                    }
                }
                parsed_clauses.push((Some(vidx), bnames, body, c));
            }
        }

        if has_wild {
            // Ensure no uncovered variant has linear fields
            for (vidx, (vname, ftys)) in edef_variants.iter().enumerate() {
                if !seen_variants.contains(&vidx) && ftys.iter().any(|t| is_linear_ty(self.ck, t)) {
                    return err(s, format!("wildcard '_' in match cannot drop uncovered variant '{}' containing linear fields", vname));
                }
            }
        } else {
            for (vidx, (vname, _)) in edef_variants.iter().enumerate() {
                if !seen_variants.contains(&vidx) {
                    return err(s, format!("non-exhaustive match on {}: missing variant '{}'", en, vname));
                }
            }
        }

        let before = self.linear_state();
        let (from, depth) = (self.locals.len(), self.ctx.depth());
        let scrut_tmp = self.fresh_cname("match_scrut");
        let en_c = c_ident(&en);
        self.emit(format!("{} {} = {};", en_c, scrut_tmp, pl.c_val));
        self.emit(format!("switch ({}.tag) {{", scrut_tmp));
        self.indent += 1;

        let mut fallthrough_states: Vec<Vec<Option<usize>>> = vec![];
        let mut all_diverge = true;
        let num_clauses = parsed_clauses.len();
        // Pre-emit check: if exhaustive without wildcard, attach default: to last clause so C99 knows all paths are covered
        let attach_default_to_last = !has_wild && num_clauses > 0;

        for (ci, (vopt, bnames, body, csexp)) in parsed_clauses.into_iter().enumerate() {
            match vopt {
                Some(vidx) => {
                    let (vname, ftys) = &edef_variants[vidx];
                    let vname_c = c_ident(vname);
                    if attach_default_to_last && ci + 1 == num_clauses {
                        self.emit(format!("case {}_{}: default: {{", en_c, vname_c));
                    } else {
                        self.emit(format!("case {}_{}: {{", en_c, vname_c));
                    }
                    self.indent += 1;
                    for (fi, (bname, fty)) in bnames.iter().zip(ftys.iter()).enumerate() {
                        if bname == "_" {
                            continue;
                        }
                        let mode = if is_linear_ty(self.ck, fty) { LMode::Linear } else { LMode::Many };
                        let ct = ctype(self.ck, fty).unwrap();
                        let idx = self.push_local(bname, fty.clone(), None, mode, false);
                        let cn = self.locals[idx].cname.clone();
                        self.emit(format!("{} {} = {}.data.{}._{};", ct, cn, scrut_tmp, vname_c, fi));
                    }
                }
                None => {
                    self.emit("default: {".into());
                    self.indent += 1;
                }
            }
            let div = self.block(body)?;
            if !div {
                all_diverge = false;
                self.close_scope(from, depth).map_err(|e| format!("{}: {}", csexp.pos(), e))?;
                fallthrough_states.push(self.linear_state());
                self.emit("break;".into());
            } else {
                self.pop_scope_diverged(from, depth);
            }
            for (l, st) in self.locals.iter_mut().zip(&before) {
                l.consumed = *st;
            }
            self.indent -= 1;
            self.emit("}".into());
        }

        self.indent -= 1;
        self.emit("}".into());

        if all_diverge {
            return Ok(true);
        }
        let first = &fallthrough_states[0];
        for other in &fallthrough_states[1..] {
            for (i, (a, b)) in first.iter().zip(other.iter()).enumerate() {
                if a.is_some() != b.is_some() {
                    return err(
                        s,
                        format!(
                            "Linear variable '{}' is consumed in one branch of match but not in another",
                            self.locals[i].name
                        ),
                    );
                }
            }
        }
        for (l, st) in self.locals.iter_mut().zip(first) {
            l.consumed = *st;
        }
        Ok(false)
    }

    fn branches(&mut self, s: &Sexp, open: String, th: &Sexp, el: &Sexp, proof: Option<(String, Val)>) -> R<bool> {
        let before = self.linear_state();
        let (from, depth) = (self.locals.len(), self.ctx.depth());
        self.emit(open);
        self.indent += 1;
        if let Some((h, ty)) = proof {
            self.push_local(&h, ty, None, LMode::Erased, false);
        }
        let then_div = self.block(&th.list().unwrap()[1..])?;
        let after_then = if !then_div {
            self.close_scope(from, depth).map_err(|e| format!("{}: {}", th.pos(), e))?;
            Some(self.linear_state())
        } else {
            self.pop_scope_diverged(from, depth);
            None
        };
        for (l, st) in self.locals.iter_mut().zip(&before) {
            l.consumed = *st;
        }
        self.indent -= 1;
        self.emit("} else {".into());
        self.indent += 1;
        let else_div = self.block(&el.list().unwrap()[1..])?;
        let after_else = if !else_div {
            self.close_scope(from, depth).map_err(|e| format!("{}: {}", el.pos(), e))?;
            Some(self.linear_state())
        } else {
            self.pop_scope_diverged(from, depth);
            None
        };
        self.indent -= 1;
        self.emit("}".into());
        match (after_then, after_else) {
            (None, None) => Ok(true),
            (Some(st), None) | (None, Some(st)) => {
                for (l, c) in self.locals.iter_mut().zip(&st) {
                    l.consumed = *c;
                }
                Ok(false)
            }
            (Some(a), Some(b)) => {
                for (i, (ca, cb)) in a.iter().zip(&b).enumerate() {
                    if ca.is_some() != cb.is_some() {
                        return err(
                            s,
                            format!(
                                "Linear variable '{}' is consumed in one branch of the if but not in the other",
                                self.locals[i].name
                            ),
                        );
                    }
                }
                for (l, c) in self.locals.iter_mut().zip(&b) {
                    l.consumed = *c;
                }
                Ok(false)
            }
        }
    }

    fn finish(&mut self, ret: Option<String>) -> R<()> {
        for l in &self.locals {
            if l.mode == LMode::Linear && l.consumed.is_none() {
                let what = if l.bound_at == 0 {
                    format!("Linear parameter '{}'", l.name)
                } else {
                    format!("Linear variable '{}' (bound at statement {})", l.name, l.bound_at)
                };
                return Err(format!(
                    "{}: {} is never consumed in fn '{}' (multiplicity 1 requires exactly one use)",
                    self.pos, what, self.fname
                ));
            }
        }
        self.void_unused(0);
        match ret {
            Some(c) if !c.is_empty() => {
                if self.is_main {
                    self.emit(format!("return (int){};", c));
                } else {
                    self.emit(format!("return {};", c));
                }
            }
            Some(_) => {
                self.emit("return;".into());
            }
            None => {}
        }
        Ok(())
    }
}

/// Pass 1: register a `fn` or `extern` signature and build its C prototype.
pub fn register_fn(ck: &mut Checker, d: &Sexp, is_extern: bool) -> R<(String, String)> {
    let items = d.list().unwrap();
    let expected_len = if is_extern { 4 } else { 5 };
    if items.len() != expected_len
        || items[3].head() != Some("ret")
        || (!is_extern && items[4].head() != Some("body"))
    {
        return err(
            d,
            if is_extern {
                "expected (extern name (params ...) (ret T))"
            } else {
                "expected (fn name (params ...) (ret T) (body stmts...))"
            },
        );
    }
    let name = check_name(&items[1])?;
    ck.ensure_fresh(&items[1], &name)?;
    let mut ctx = Ctx::default();
    let ps = ck.params(&mut ctx, &items[2], true)?;
    let Some(rs) = items[3].list().filter(|l| l.len() == 2) else { return err(&items[3], "expected (ret T)") };
    let rt = ck.check_type(&ctx, &rs[1])?;
    let rv = ck.g.eval(&ctx.env, &rt);
    register_runtime_ty(ck, &rv);
    let Some(rct) = ctype(ck, &rv) else {
        return err(&rs[1], format!("return type {} has no runtime representation", ck.show_val(&ctx, &rv)));
    };
    let is_main = !is_extern && name == "main";
    if is_main && (!ps.is_empty() || !matches!(rv, Val::U32)) {
        return err(d, "fn main must have no params and return U32 (exit code)");
    }
    let mut cparams = vec![];
    let mut cnames = vec![];
    for (i, (m, x, _, p)) in ps.iter().enumerate() {
        let ty = ctx.types[i].clone();
        register_runtime_ty(ck, &ty);
        if *m == PMode::Many && is_linear_ty(ck, &ty) {
            return err(p, format!("parameter '{}' has linear type {}; use 1, inout or read", x, ck.show_val(&ctx, &ty)));
        }
        if *m == PMode::Zero {
            continue;
        }
        let base = c_ident(x);
        let mut cn = base.clone();
        let mut idx = 1;
        while cnames.contains(&cn) {
            cn = format!("{}_{}", base, idx);
            idx += 1;
        }
        cnames.push(cn.clone());
        let ptr = match m {
            PMode::Inout => !matches!(ty, Val::Array(..)),
            PMode::Read => is_by_ref_read(&ty),
            _ => false,
        };
        let cty = match (&ty, m) {
            (Val::Array(_, a), _) => {
                if is_linear_ty(ck, a) || matches!(**a, Val::Unit | Val::Array(..)) {
                    return err(p, "array elements must be non-linear runtime value types");
                }
                let Some(e) = ctype(ck, a) else {
                    return err(p, "array elements must have a runtime representation");
                };
                match m {
                    PMode::Inout => format!("{}* restrict", e),
                    PMode::Read => format!("const {}* restrict", e),
                    _ => return err(p, format!("array parameter '{}' must be passed as inout or read", x)),
                }
            }
            _ => {
                let Some(c) = ctype(ck, &ty).filter(|c| c != "void") else {
                    return err(p, format!("parameter '{}' of type {} has no runtime representation; make it 0 (erased)", x, ck.show_val(&ctx, &ty)));
                };
                match m {
                    PMode::Inout => format!("{}* restrict", c),
                    PMode::Read if ptr => format!("const {}* restrict", c),
                    _ => c,
                }
            }
        };
        cparams.push(format!("{} {}", cty, cn));
    }
    ck.fns.insert(
        name.clone(),
        FnSig {
            params: ps.iter().map(|(m, x, t, _)| (*m, x.clone(), t.clone())).collect(),
            ret: rt,
            is_extern,
        },
    );
    let proto = if is_main {
        "int main(void)".to_string()
    } else {
        format!(
            "{} {}({})",
            rct,
            c_ident(&name),
            if cparams.is_empty() { "void".to_string() } else { cparams.join(", ") }
        )
    };
    Ok((name, proto))
}

/// Pass 2: check a `fn` body and emit C99.
pub fn check_fn_body(ck: &mut Checker, d: &Sexp, name: &str, proto: &str) -> R<FnOut> {
    let items = d.list().unwrap();
    let sig = ck.fns[name].clone();
    let mut ctx = Ctx::default();
    let mut ptypes = vec![];
    for (_, x, t) in &sig.params {
        let tv = ck.g.eval(&ctx.env, t);
        ctx.bind(x, tv.clone());
        ptypes.push(tv);
    }
    let rv = ck.g.eval(&ctx.env, &sig.ret);
    let is_main = name == "main";
    let mut fc = FnChecker {
        ck,
        fname: name.to_string(),
        ret: rv.clone(),
        ctx: Ctx::default(),
        locals: vec![],
        stmt: 0,
        loop_depth: 0,
        loop_scopes: vec![],
        out: vec![],
        indent: 1,
        cnames: vec![],
        is_main,
        pos: d.pos(),
    };
    for (i, (m, x, _)) in sig.params.iter().enumerate() {
        let ty = ptypes[i].clone();
        let (mode, ptr) = match m {
            PMode::Zero => (LMode::Erased, false),
            PMode::One => (LMode::Linear, false),
            PMode::Many => (LMode::Many, false),
            PMode::Inout => (LMode::Inout, !matches!(ty, Val::Array(..))),
            PMode::Read => (LMode::Read, is_by_ref_read(&ty)),
        };
        fc.push_local(x, ty, None, mode, ptr);
    }
    let stmts = &items[4].list().unwrap()[1..];
    let diverged = fc.block(stmts).map_err(|e| format!("{}\n  in fn '{}'", e, name))?;
    if !diverged {
        if !matches!(rv, Val::Unit) {
            return err(d, format!("fn '{}' must end with (return x)", name));
        }
        fc.finish(None).map_err(|e| format!("{}\n  in fn '{}'", e, name))?;
    }
    let body = format!("{} {{\n{}\n}}\n", proto, fc.out.join("\n"));
    Ok(FnOut { proto: proto.to_string(), body })
}
