//! Runtime fragment (σ=1): `fn` bodies in A-Normal Form. Checks QTT usage
//! (0 erased, 1 exactly once, w free), MVS borrows (read/inout + law of
//! exclusivity) and emits C99 at the same time. Erased (0) terms never reach C.

use crate::core::*;
use crate::elab::*;
use crate::sexp::Sexp;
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
    /// mutable scalar local declared with `var` (MVS: local values are mutable)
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
    /// C value is reached through a pointer (inout params, read struct params)
    ptr: bool,
}

#[derive(Clone, Copy, PartialEq)]
enum Use {
    Move,
    Copy,
    Read,
    Inout,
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
    "volatile", "while", "bool", "true", "false", "main", "uint8_t", "uint32_t",
];

pub fn c_ident(s: &str) -> String {
    let mut r: String = s.chars().map(|c| if c.is_ascii_alphanumeric() { c } else { '_' }).collect();
    if C_KEYWORDS.contains(&r.as_str()) {
        r.push('_');
    }
    r
}

pub fn ctype(ck: &Checker, ty: &Val) -> Option<String> {
    Some(match ty {
        Val::Nat | Val::U32 | Val::Fin(_) => "uint32_t".into(),
        Val::U8 => "uint8_t".into(),
        Val::Bool => "bool".into(),
        Val::Unit => "void".into(),
        Val::Struct(s) if ck.structs.contains_key(s) => c_ident(s),
        _ => return None,
    })
}

fn is_linear_ty(ck: &Checker, ty: &Val) -> bool {
    matches!(ty, Val::Struct(s) if ck.structs.get(s).map_or(false, |d| d.linear))
}

const BINOPS: &[(&str, &str, bool)] = &[
    ("add32", "+", false),
    ("sub32", "-", false),
    ("mul32", "*", false),
    ("and32", "&", false),
    ("or32", "|", false),
    ("xor32", "^", false),
    ("shl32", "<<", false),
    ("shr32", ">>", false),
    ("lt32", "<", true),
    ("le32", "<=", true),
    ("eq32", "==", true),
];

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

    fn atom(&mut self, s: &Sexp, expected: Option<&Val>, u: Use) -> R<(Term, Val, String)> {
        match s {
            Sexp::Num(n, _) => match expected {
                Some(Val::Nat) => Ok((nat_term(*n), Val::Nat, format!("{}u", n))),
                Some(Val::U8) if *n <= 255 => Ok((Term::Lit(*n), Val::U8, format!("(uint8_t){}u", n))),
                _ if *n <= u32::MAX as u64 => Ok((Term::Lit(*n), Val::U32, format!("{}u", n))),
                _ => err(s, "literal does not fit in U32"),
            },
            Sexp::Atom(a, _) if a == "true" || a == "false" => {
                Ok((Term::BoolLit(a == "true"), Val::Bool, a.clone()))
            }
            Sexp::Atom(a, _) if a == "unit" => Ok((Term::TT, Val::Unit, String::new())),
            Sexp::Atom(a, _) => {
                let i = self.use_var(s, a, u)?;
                let lv = self.locals[i].level;
                Ok((self.ctx.var_term(lv), self.ctx.types[lv].clone(), self.cval(i)))
            }
            Sexp::List(..) => err(
                s,
                format!("A-Normal Form: argument '{}' must be a variable or literal; bind it first with (let (w x) ...)", s),
            ),
        }
    }

    fn expect(&self, s: &Sexp, expected: &Val, found: &Val) -> R<()> {
        if self.ck.g.conv(self.ctx.depth(), expected, found) {
            Ok(())
        } else {
            err(s, format!("type mismatch in '{}': expected {}, found {}", s, self.show(expected), self.show(found)))
        }
    }

    fn typed_atom(&mut self, s: &Sexp, expected: &Val, u: Use) -> R<(Term, String)> {
        let (t, ty, c) = self.atom(s, Some(expected), u)?;
        self.expect(s, expected, &ty)?;
        Ok((t, c))
    }

    fn borrowed(&mut self, s: &Sexp, kw: &str) -> R<usize> {
        let ok = s.list().filter(|l| l.len() == 2 && l[0].atom() == Some(kw)).and_then(|l| l[1].atom());
        let Some(x) = ok else {
            return err(s, format!("expected ({} x) for a {} parameter", kw, kw));
        };
        let u = if kw == "inout" { Use::Inout } else { Use::Read };
        self.use_var(s, x, u)
    }

    fn eval(&self, t: &Term) -> Val {
        self.ck.g.eval(&self.ctx.env, t)
    }

    fn add_term(&self, a: Term, b: Term) -> Term {
        Term::App(Rc::new(Term::App(Rc::new(Term::Global("add".into())), Rc::new(a))), Rc::new(b))
    }

    /// Law of exclusivity: within one call, a variable borrowed inout may not appear anywhere else.
    fn exclusivity(&self, args: &[Sexp], modes: &[PMode]) -> R<()> {
        let mut seen: Vec<(String, &str, &Sexp)> = vec![];
        for (a, m) in args.iter().zip(modes) {
            let (name, kind) = match m {
                PMode::Zero => continue,
                PMode::Inout | PMode::Read => {
                    let kw = if *m == PMode::Inout { "inout" } else { "read" };
                    match a.list().filter(|l| l.len() == 2).and_then(|l| l[1].atom()) {
                        Some(x) => (x.to_string(), kw),
                        None => continue,
                    }
                }
                _ => match a.atom() {
                    Some(x) => (x.to_string(), "value"),
                    None => continue,
                },
            };
            for (n2, k2, _) in &seen {
                if *n2 == name && (kind == "inout" || *k2 == "inout") {
                    return err(a, format!("Variable '{}' borrowed as '{}' while already borrowed as '{}'", name, kind, k2));
                }
            }
            seen.push((name, kind, a));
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
                    let i = self.borrowed(a, kw)?;
                    let lv = self.locals[i].level;
                    let vty = self.ctx.types[lv].clone();
                    self.expect(a, &ctx_ty, &vty)?;
                    env.push(self.ctx.env[lv].clone());
                    let scalar_read = *m == PMode::Read && !matches!(vty, Val::Struct(_) | Val::Array(..));
                    cargs.push(if scalar_read { self.cval(i) } else { self.caddr(i) });
                }
            }
        }
        let rty = self.ck.g.eval(&env, &ret);
        Ok(ExprRes { core: None, ty: rty, c: format!("{}({})", c_ident(fname), cargs.join(", ")), alias: None })
    }

    fn arity(&self, e: &Sexp, args: &[Sexp], n: usize) -> R<()> {
        if args.len() != n {
            return err(e, format!("'{}' expects {} arguments, got {}", e.head().unwrap_or("?"), n, args.len()));
        }
        Ok(())
    }

    /// Index argument of arr_get/arr_set: a Fin n, or a Nat with a proof of (Lt i n).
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

    fn struct_field(&mut self, s: &Sexp, i: usize, f: &Sexp) -> R<(String, Val)> {
        let ty = self.ctx.types[self.locals[i].level].clone();
        let Val::Struct(sn) = &ty else { return err(s, format!("expected a struct, found {}", self.show(&ty))) };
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
        if let Some((_, op, cmp)) = BINOPS.iter().find(|(n, _, _)| *n == head) {
            self.arity(e, args, 2)?;
            let (_, a) = self.typed_atom(&args[0], &Val::U32, Use::Copy)?;
            let (_, b) = self.typed_atom(&args[1], &Val::U32, Use::Copy)?;
            let ty = if *cmp { Val::Bool } else { Val::U32 };
            let c = if *cmp { format!("({} {} {})", a, op, b) } else { format!("(uint32_t)({} {} {})", a, op, b) };
            return Ok(ExprRes { core: None, ty, c, alias: None });
        }
        match head {
            "nat_add" => {
                self.arity(e, args, 2)?;
                let (ta, a) = self.typed_atom(&args[0], &Val::Nat, Use::Copy)?;
                let (tb, b) = self.typed_atom(&args[1], &Val::Nat, Use::Copy)?;
                Ok(ExprRes { core: Some(self.add_term(ta, tb)), ty: Val::Nat, c: format!("({} + {})", a, b), alias: None })
            }
            "nat_to_u32" | "fin_to_u32" | "fin_to_nat" | "u8_to_u32" | "u32_to_u8" => {
                self.arity(e, args, 1)?;
                let (_, ty, c) = self.atom(&args[0], None, Use::Copy)?;
                let ok = match head {
                    "nat_to_u32" => matches!(ty, Val::Nat),
                    "fin_to_u32" | "fin_to_nat" => matches!(ty, Val::Fin(_)),
                    "u8_to_u32" => matches!(ty, Val::U8),
                    _ => matches!(ty, Val::U32),
                };
                if !ok {
                    return err(&args[0], format!("'{}' does not accept a value of type {}", head, self.show(&ty)));
                }
                let (rty, c) = match head {
                    "fin_to_nat" => (Val::Nat, c),
                    "u32_to_u8" => (Val::U8, format!("(uint8_t)({})", c)),
                    "u8_to_u32" => (Val::U32, format!("(uint32_t)({})", c)),
                    _ => (Val::U32, c),
                };
                Ok(ExprRes { core: None, ty: rty, c, alias: None })
            }
            "fin_weaken" => {
                // (fin_weaken m i) : i : Fin n  ->  Fin (add n m); m is erased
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
                // (fin_shift n j) : j : Fin m  ->  Fin (add n m); n is a runtime Nat
                self.arity(e, args, 2)?;
                let (nt, nc) = self.typed_atom(&args[0], &Val::Nat, Use::Copy)?;
                let (_, jty, jc) = self.atom(&args[1], None, Use::Copy)?;
                let Val::Fin(m) = jty else { return err(&args[1], "fin_shift expects a Fin index") };
                let mt = self.ck.g.quote(self.ctx.depth(), &m);
                let ty = Val::Fin(Rc::new(self.eval(&self.add_term(nt, mt))));
                Ok(ExprRes { core: None, ty, c: format!("({} + {})", nc, jc), alias: None })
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
                let Some(x) = args[0].atom() else { return err(&args[0], "expected a struct variable") };
                let i = self.use_var(&args[0], x, Use::Read)?;
                let (f, fty) = self.struct_field(e, i, &args[1])?;
                Ok(ExprRes { core: None, ty: fty, c: self.cfield(i, &f), alias: None })
            }
            "setf" => {
                // functional update of a consumed value; compiled in place when the value is linear
                self.arity(e, args, 3)?;
                let Some(x) = args[0].atom() else { return err(&args[0], "expected a struct variable") };
                let i = self.use_var(&args[0], x, Use::Move)?;
                let (f, fty) = self.struct_field(e, i, &args[1])?;
                let (_, vc) = self.typed_atom(&args[2], &fty, Use::Copy)?;
                let ty = self.ctx.types[self.locals[i].level].clone();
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
                    cs.push(self.typed_atom(a, fty, Use::Copy)?.1);
                }
                Ok(ExprRes {
                    core: None,
                    ty: Val::Struct(head.into()),
                    c: format!("({}){{{}}}", c_ident(head), cs.join(", ")),
                    alias: None,
                })
            }
            _ if self.ck.fns.contains_key(head) => self.call(e, head, args),
            _ if self.ck.g.defs.contains_key(head) => err(
                e,
                format!("'{}' is a def (erased, compile-time only) and cannot be called at runtime; use it only in 0 positions", head),
            ),
            _ => err(e, format!("unknown function or operation '{}'", head)),
        }
    }

    fn block(&mut self, stmts: &[Sexp], top: bool) -> R<()> {
        for (k, s) in stmts.iter().enumerate() {
            let last = k + 1 == stmts.len();
            self.stmt(s, top && last)?;
            if s.head() == Some("return") && !(top && last) {
                return err(s, "return must be the last statement of the fn body");
            }
        }
        Ok(())
    }

    /// Close a nested scope: linear locals must be consumed; silence unused C variables.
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

    fn stmt(&mut self, s: &Sexp, is_last: bool) -> R<()> {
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
            "local" => {
                // (local buf (Array N T) init) : stack array, N a literal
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
                let Some(ect) = ctype(self.ck, a).filter(|_| matches!(**a, Val::U8 | Val::U32 | Val::Nat | Val::Bool)) else {
                    return err(&args[1], "array elements must be U8, U32, Nat or Bool");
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
                // (var x T init) : mutable scalar local (U8, U32 or Bool)
                if args.len() != 3 {
                    return err(s, "expected (var x T init)");
                }
                let x = check_name(&args[0])?;
                let ctx = self.ctx.clone();
                let tt = self.ck.check_type(&ctx, &args[1])?;
                let ty = self.eval(&tt);
                if !matches!(ty, Val::U8 | Val::U32 | Val::Bool) {
                    return err(&args[1], "var holds U8, U32 or Bool (values that types cannot depend on)");
                }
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
                let Some(x) = args[0].atom() else { return err(&args[0], "expected a struct variable") };
                let i = self.use_var(&args[0], x, Use::Inout)?;
                let (f, fty) = self.struct_field(s, i, &args[1])?;
                let (_, vc) = self.typed_atom(&args[2], &fty, Use::Copy)?;
                let lhs = self.cfield(i, &f);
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
            "consume" => {
                self.arity(s, args, 1)?;
                let Some(x) = args[0].atom() else { return err(&args[0], "expected a variable") };
                let i = self.use_var(&args[0], x, Use::Move)?;
                if self.locals[i].mode != LMode::Linear {
                    return err(s, format!("consume expects a linear (1) variable; '{}' is not linear", x));
                }
                let c = self.locals[i].cname.clone();
                self.emit(format!("(void){}; /* end of linear resource */", c));
            }
            "return" => {
                self.arity(s, args, 1)?;
                if !is_last {
                    return err(s, "return must be the last statement of the fn body");
                }
                let ret = self.ret.clone();
                let (_, c) = self.typed_atom(&args[0], &ret, Use::Move)?;
                self.finish(Some(c))?;
            }
            "if" => {
                if args.len() != 3 || args[1].head() != Some("then") || args[2].head() != Some("else") {
                    return err(s, "expected (if c (then ...) (else ...))");
                }
                let (_, cc) = self.typed_atom(&args[0], &Val::Bool, Use::Copy)?;
                self.branches(s, format!("if ({}) {{", cc), &args[1], &args[2], None)?;
            }
            "if_lt" => {
                // (if_lt (h i n) (then ...) (else ...)) : in `then`, h : (Lt i n) (erased proof)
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
                self.branches(s, format!("if ({} < {}) {{", ic, nc), &args[1], &args[2], Some((h, ltv)))?;
            }
            "for" => {
                // (for (i n) stmts...) : i : Fin n
                let b = args.first().and_then(|b| b.list()).filter(|b| b.len() == 2);
                let Some(b) = b else { return err(s, "expected (for (i n) stmts...)") };
                let x = check_name(&b[0])?;
                let (nt, nc) = self.typed_atom(&b[1], &Val::Nat, Use::Copy)?;
                let nv = self.eval(&nt);
                let (from, depth) = (self.locals.len(), self.ctx.depth());
                self.loop_depth += 1;
                let idx = self.push_local(&x, Val::Fin(Rc::new(nv)), None, LMode::Many, false);
                let cn = self.locals[idx].cname.clone();
                self.emit(format!("for (uint32_t {} = 0; {} < {}; {}++) {{", cn, cn, nc, cn));
                self.indent += 1;
                self.locals[idx].uses += 1;
                self.block(&args[1..], false)?;
                self.close_scope(from, depth).map_err(|e| format!("{}: {}", s.pos(), e))?;
                self.indent -= 1;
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
        Ok(())
    }

    fn branches(&mut self, s: &Sexp, open: String, th: &Sexp, el: &Sexp, proof: Option<(String, Val)>) -> R<()> {
        let before = self.linear_state();
        let (from, depth) = (self.locals.len(), self.ctx.depth());
        self.emit(open);
        self.indent += 1;
        if let Some((h, ty)) = proof {
            self.push_local(&h, ty, None, LMode::Erased, false);
        }
        self.block(&th.list().unwrap()[1..], false)?;
        self.close_scope(from, depth).map_err(|e| format!("{}: {}", th.pos(), e))?;
        let after_then = self.linear_state();
        for (l, st) in self.locals.iter_mut().zip(&before) {
            l.consumed = *st;
        }
        self.indent -= 1;
        self.emit("} else {".into());
        self.indent += 1;
        self.block(&el.list().unwrap()[1..], false)?;
        self.close_scope(from, depth).map_err(|e| format!("{}: {}", el.pos(), e))?;
        let after_else = self.linear_state();
        for (i, (a, b)) in after_then.iter().zip(&after_else).enumerate() {
            if a.is_some() != b.is_some() {
                return err(
                    s,
                    format!(
                        "Linear variable '{}' is consumed in one branch of the if but not in the other",
                        self.locals[i].name
                    ),
                );
            }
        }
        self.indent -= 1;
        self.emit("}".into());
        Ok(())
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
            _ => {}
        }
        Ok(())
    }
}

/// `(fn name (params ...) (ret T) (body stmts...))`
pub fn check_fn(ck: &mut Checker, d: &Sexp) -> R<FnOut> {
    let items = d.list().unwrap();
    if items.len() != 5 || items[3].head() != Some("ret") || items[4].head() != Some("body") {
        return err(d, "expected (fn name (params ...) (ret T) (body stmts...))");
    }
    let name = check_name(&items[1])?;
    ck.ensure_fresh(&items[1], &name)?;
    let mut ctx = Ctx::default();
    let ps = ck.params(&mut ctx, &items[2], true)?;
    let Some(rs) = items[3].list().filter(|l| l.len() == 2) else { return err(&items[3], "expected (ret T)") };
    let rt = ck.check_type(&ctx, &rs[1])?;
    let rv = ck.g.eval(&ctx.env, &rt);
    let Some(rct) = ctype(ck, &rv) else {
        return err(&rs[1], format!("return type {} has no runtime representation", ck.show_val(&ctx, &rv)));
    };
    ck.fns.insert(
        name.clone(),
        FnSig { params: ps.iter().map(|(m, x, t, _)| (*m, x.clone(), t.clone())).collect(), ret: rt.clone() },
    );
    let is_main = name == "main";
    if is_main && (!ps.is_empty() || !matches!(rv, Val::U32)) {
        return err(d, "fn main must have no params and return U32 (exit code)");
    }
    let mut fc = FnChecker {
        ck,
        fname: name.clone(),
        ret: rv.clone(),
        ctx: Ctx::default(),
        locals: vec![],
        stmt: 0,
        loop_depth: 0,
        out: vec![],
        indent: 1,
        cnames: vec![],
        is_main,
        pos: d.pos(),
    };
    let mut cparams = vec![];
    for (i, (m, x, _, p)) in ps.iter().enumerate() {
        let ty = ctx.types[i].clone();
        let (mode, ptr) = match m {
            PMode::Zero => (LMode::Erased, false),
            PMode::One => (LMode::Linear, false),
            PMode::Many => (LMode::Many, false),
            PMode::Inout => (LMode::Inout, !matches!(ty, Val::Array(..))),
            PMode::Read => (LMode::Read, matches!(ty, Val::Struct(_))),
        };
        if *m == PMode::Many && is_linear_ty(fc.ck, &ty) {
            return err(p, format!("parameter '{}' has linear type {}; use 1, inout or read", x, fc.ck.show_val(&fc.ctx, &ty)));
        }
        let idx = fc.push_local(x, ty.clone(), None, mode, ptr);
        let cn = fc.locals[idx].cname.clone();
        if mode == LMode::Erased {
            continue; // multiplicity 0: erased from the C signature
        }
        let cty = match (&ty, m) {
            (Val::Array(_, a), _) => {
                let Some(e) = ctype(fc.ck, a).filter(|_| matches!(**a, Val::U8 | Val::U32 | Val::Nat | Val::Bool)) else {
                    return err(p, "array elements must be U8, U32, Nat or Bool");
                };
                match m {
                    PMode::Inout => format!("{}* restrict", e),
                    PMode::Read => format!("const {}* restrict", e),
                    _ => return err(p, format!("array parameter '{}' must be passed as inout or read", x)),
                }
            }
            _ => {
                let Some(c) = ctype(fc.ck, &ty).filter(|c| c != "void") else {
                    return err(p, format!("parameter '{}' of type {} has no runtime representation; make it 0 (erased)", x, fc.ck.show_val(&fc.ctx, &ty)));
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
    let stmts = &items[4].list().unwrap()[1..];
    let has_return = stmts.last().map_or(false, |s| s.head() == Some("return"));
    fc.block(stmts, true).map_err(|e| format!("{}\n  in fn '{}'", e, name))?;
    if !has_return {
        if !matches!(rv, Val::Unit) {
            return err(d, format!("fn '{}' must end with (return x)", name));
        }
        fc.finish(None).map_err(|e| format!("{}\n  in fn '{}'", e, name))?;
    }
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
    let body = format!("{} {{\n{}\n}}\n", proto, fc.out.join("\n"));
    Ok(FnOut { proto, body })
}
