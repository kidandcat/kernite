//! Elaborator and type checker for the erased (σ=0) fragment:
//! types, `def`s and theorems. Dependent pattern matching on Nat and Vec
//! with index refinement, equality proofs, structural termination check.

use crate::core::*;
use crate::sexp::Sexp;
use std::collections::HashMap;
use std::rc::Rc;

pub type R<T> = Result<T, String>;

pub fn err<T>(s: &Sexp, msg: impl Into<String>) -> R<T> {
    Err(format!("{}: {}", s.pos(), msg.into()))
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum PMode {
    Zero,
    One,
    Many,
    Inout,
    Read,
}

impl PMode {
    pub fn parse(s: &Sexp) -> R<PMode> {
        match s {
            Sexp::Num(0, _) => Ok(PMode::Zero),
            Sexp::Num(1, _) => Ok(PMode::One),
            Sexp::Atom(a, _) if a == "w" => Ok(PMode::Many),
            Sexp::Atom(a, _) if a == "inout" => Ok(PMode::Inout),
            Sexp::Atom(a, _) if a == "read" => Ok(PMode::Read),
            _ => err(s, format!("expected a multiplicity (0, 1, w) or mode (inout, read), found '{}'", s)),
        }
    }
    pub fn mult(self) -> Mult {
        match self {
            PMode::Zero => Mult::Zero,
            PMode::One => Mult::One,
            _ => Mult::Many,
        }
    }
    pub fn show(self) -> &'static str {
        match self {
            PMode::Zero => "0",
            PMode::One => "1",
            PMode::Many => "w",
            PMode::Inout => "inout",
            PMode::Read => "read",
        }
    }
}

#[derive(Clone, Default)]
pub struct Ctx {
    pub env: Env,
    pub types: Vec<Val>,
    pub names: Vec<String>,
    /// (level, param index): level is a strict structural subterm of that parameter
    pub decreasing: Vec<(usize, usize)>,
}

impl Ctx {
    pub fn depth(&self) -> usize {
        self.env.len()
    }
    pub fn bind(&mut self, name: &str, ty: Val) -> usize {
        let l = self.depth();
        self.env.push(Val::var(l));
        self.types.push(ty);
        self.names.push(name.to_string());
        l
    }
    pub fn define(&mut self, name: &str, ty: Val, v: Val) -> usize {
        let l = self.depth();
        self.env.push(v);
        self.types.push(ty);
        self.names.push(name.to_string());
        l
    }
    pub fn lookup(&self, name: &str) -> Option<usize> {
        self.names.iter().rposition(|n| n == name)
    }
    pub fn var_term(&self, l: usize) -> Term {
        Term::Var(self.depth() - 1 - l)
    }
}

#[derive(Clone)]
pub struct FnSig {
    pub params: Vec<(PMode, String, Term)>,
    pub ret: Term,
    pub is_extern: bool,
}

pub struct StructDef {
    pub fields: Vec<(String, Val)>,
    pub linear: bool,
}

pub struct EnumDef {
    pub variants: Vec<(String, Vec<Val>)>,
    pub linear: bool,
}

#[derive(Default)]
pub struct Checker {
    pub g: Globals,
    pub fns: HashMap<String, FnSig>,
    pub structs: HashMap<String, StructDef>,
    pub enums: HashMap<String, EnumDef>,
    /// variant name -> (enum name, variant index)
    pub variants: HashMap<String, (String, usize)>,
    /// definition being checked (name, arity), for the termination check
    pub cur_def: Option<(String, usize)>,
    /// C codegen feature tracking (only emit headers/helpers actually used)
    pub used_str: bool,
    pub used_str_eq: bool,
    pub used_file: bool,
    pub used_open_file: bool,
    pub used_read_byte: bool,
    pub used_write_buf: bool,
    pub used_args: bool,
    pub used_argv_push: bool,
    pub dbuf_types: Vec<String>,
    pub dbuf_helpers: Vec<String>,
    pub helpers_c: Vec<String>,
    pub types_c: Vec<String>,
    pub c_includes: Vec<String>,
}

const RESERVED: &[&str] = &[
    "Type", "Nat", "U32", "U8", "Bool", "Unit", "Str", "File", "DynBuf", "Z", "S", "refl", "nil",
    "cons", "true", "false", "unit", "Pi", "->", "Eq", "Vec", "Fin", "Array", "match", "lam",
    "the", "cong", "sym", "trans", "subst", "w", "inout", "read",
];

pub fn check_name(s: &Sexp) -> R<String> {
    match s.atom() {
        Some(a) if !RESERVED.contains(&a) && a.chars().next().map_or(false, |c| c.is_alphabetic() || c == '_') => {
            Ok(a.to_string())
        }
        _ => err(s, format!("expected an identifier, found '{}'", s)),
    }
}

impl Checker {
    pub fn record_dbuf(&mut self, elem_ct: &str) -> String {
        let name = format!("DynBuf_{}", elem_ct);
        if !self.dbuf_types.contains(&name) {
            self.dbuf_types.push(name.clone());
            self.types_c.push(format!(
                "typedef struct {{\n    {}* data;\n    uint32_t len;\n    uint32_t cap;\n}} {};\n",
                elem_ct, name
            ));
        }
        name
    }

    pub fn record_dbuf_new(&mut self, elem_ct: &str) -> String {
        let name = self.record_dbuf(elem_ct);
        let key = format!("{}_new", name);
        if !self.dbuf_helpers.contains(&key) {
            self.dbuf_helpers.push(key);
            self.helpers_c.push(format!(
                "static inline {} {}_new(uint32_t cap) {{\n\
                     {} b;\n\
                     b.len = 0u;\n\
                     b.cap = cap;\n\
                     b.data = cap ? ({}*)malloc((size_t)cap * sizeof({})) : NULL;\n\
                     return b;\n\
                 }}\n",
                name, name, name, elem_ct, elem_ct
            ));
        }
        name
    }

    pub fn record_dbuf_push(&mut self, elem_ct: &str) -> String {
        let name = self.record_dbuf(elem_ct);
        let key = format!("{}_push", name);
        if !self.dbuf_helpers.contains(&key) {
            self.dbuf_helpers.push(key);
            self.helpers_c.push(format!(
                "static inline void {}_push({}* restrict b, {} v) {{\n\
                     if (b->len == b->cap) {{\n\
                         uint32_t nc = b->cap ? b->cap * 2u : 8u;\n\
                         b->data = ({}*)realloc(b->data, (size_t)nc * sizeof({}));\n\
                         b->cap = nc;\n\
                     }}\n\
                     b->data[b->len++] = v;\n\
                 }}\n",
                name, name, elem_ct, elem_ct, elem_ct
            ));
        }
        name
    }

    pub fn show_val(&self, ctx: &Ctx, v: &Val) -> String {
        let t = self.g.quote(ctx.depth(), v);
        show(&t, &mut ctx.names.clone())
    }

    pub fn eval(&self, ctx: &Ctx, t: &Term) -> Val {
        self.g.eval(&ctx.env, t)
    }

    pub fn check_type(&mut self, ctx: &Ctx, e: &Sexp) -> R<Term> {
        self.check(ctx, e, &Val::Type)
    }

    fn type_mismatch<T>(&self, ctx: &Ctx, e: &Sexp, expected: &Val, found: &Val) -> R<T> {
        err(
            e,
            format!(
                "type mismatch in '{}': expected {}, found {}",
                e,
                self.show_val(ctx, expected),
                self.show_val(ctx, found)
            ),
        )
    }

    pub fn infer(&mut self, ctx: &Ctx, e: &Sexp) -> R<(Term, Val)> {
        match e {
            Sexp::Num(n, _) => Ok((nat_term(*n), Val::Nat)),
            Sexp::Str(s, _) => Ok((Term::StrLit(s.clone()), Val::Str)),
            Sexp::Atom(a, _) => self.infer_atom(ctx, e, a),
            Sexp::List(items, _) => {
                if items.is_empty() {
                    return err(e, "empty expression '()'");
                }
                let args = &items[1..];
                let arity = |n: usize| -> R<()> {
                    if args.len() != n {
                        err(e, format!("'{}' expects {} arguments, got {}", items[0], n, args.len()))
                    } else {
                        Ok(())
                    }
                };
                match items[0].atom().unwrap_or("") {
                    "S" => {
                        arity(1)?;
                        let t = self.check(ctx, &args[0], &Val::Nat)?;
                        Ok((Term::Succ(Rc::new(t)), Val::Nat))
                    }
                    "Pi" => {
                        arity(2)?;
                        let b = args[0].list().filter(|l| l.len() == 3);
                        let Some(b) = b else { return err(&args[0], "expected binder (q x A)") };
                        let m = PMode::parse(&b[0])?;
                        if matches!(m, PMode::Inout | PMode::Read) {
                            return err(&b[0], "inout/read are parameter modes of fn, not Pi multiplicities");
                        }
                        let x = check_name(&b[1])?;
                        let at = self.check_type(ctx, &b[2])?;
                        let mut c2 = ctx.clone();
                        c2.bind(&x, self.eval(ctx, &at));
                        let bt = self.check_type(&c2, &args[1])?;
                        Ok((Term::Pi(m.mult(), x, Rc::new(at), Rc::new(bt)), Val::Type))
                    }
                    "->" => {
                        arity(2)?;
                        let at = self.check_type(ctx, &args[0])?;
                        let mut c2 = ctx.clone();
                        c2.bind("_", self.eval(ctx, &at));
                        let bt = self.check_type(&c2, &args[1])?;
                        Ok((Term::Pi(Mult::Many, "_".into(), Rc::new(at), Rc::new(bt)), Val::Type))
                    }
                    "Eq" => {
                        arity(3)?;
                        let at = self.check_type(ctx, &args[0])?;
                        let av = self.eval(ctx, &at);
                        let x = self.check(ctx, &args[1], &av)?;
                        let y = self.check(ctx, &args[2], &av)?;
                        Ok((Term::Eq(Rc::new(at), Rc::new(x), Rc::new(y)), Val::Type))
                    }
                    "Vec" | "Array" => {
                        arity(2)?;
                        let n = self.check(ctx, &args[0], &Val::Nat)?;
                        let a = self.check_type(ctx, &args[1])?;
                        let t = if items[0].atom() == Some("Vec") {
                            Term::Vec(Rc::new(n), Rc::new(a))
                        } else {
                            Term::Array(Rc::new(n), Rc::new(a))
                        };
                        Ok((t, Val::Type))
                    }
                    "DynBuf" => {
                        arity(1)?;
                        let a = self.check_type(ctx, &args[0])?;
                        Ok((Term::DynBuf(Rc::new(a)), Val::Type))
                    }
                    "Fin" => {
                        arity(1)?;
                        let n = self.check(ctx, &args[0], &Val::Nat)?;
                        Ok((Term::Fin(Rc::new(n)), Val::Type))
                    }
                    "the" => {
                        arity(2)?;
                        let t = self.check_type(ctx, &args[0])?;
                        let tv = self.eval(ctx, &t);
                        let x = self.check(ctx, &args[1], &tv)?;
                        Ok((x, tv))
                    }
                    "cons" => {
                        arity(2)?;
                        let (tt, tty) = self.infer(ctx, &args[1])?;
                        let Val::Vec(k, a) = tty else {
                            return err(&args[1], format!("cons: tail must be a Vec, found {}", self.show_val(ctx, &tty)));
                        };
                        let h = self.check(ctx, &args[0], &a)?;
                        let kt = self.g.quote(ctx.depth(), &k);
                        Ok((Term::Cons(Rc::new(kt), Rc::new(h), Rc::new(tt)), Val::Vec(Rc::new(Val::Succ(k)), a)))
                    }
                    "sym" => {
                        arity(1)?;
                        let (p, a, x, y) = self.infer_eq(ctx, &args[0])?;
                        Ok((Term::EqOp("sym", vec![p]), Val::Eq(a, y, x)))
                    }
                    "trans" => {
                        arity(2)?;
                        let (p, a, x, y) = self.infer_eq(ctx, &args[0])?;
                        let (q, _, y2, z) = self.infer_eq(ctx, &args[1])?;
                        if !self.g.conv(ctx.depth(), &y, &y2) {
                            return err(
                                e,
                                format!(
                                    "trans: middle terms differ: {} vs {}",
                                    self.show_val(ctx, &y),
                                    self.show_val(ctx, &y2)
                                ),
                            );
                        }
                        Ok((Term::EqOp("trans", vec![p, q]), Val::Eq(a, x, z)))
                    }
                    "cong" => {
                        arity(2)?;
                        let (p, a, x, y) = self.infer_eq(ctx, &args[1])?;
                        let (fv, bty) = self.cong_fn(ctx, &args[0], &a)?;
                        let fx = self.g.app(fv.clone(), (*x).clone());
                        let fy = self.g.app(fv, (*y).clone());
                        Ok((Term::EqOp("cong", vec![p]), Val::Eq(Rc::new(bty), Rc::new(fx), Rc::new(fy))))
                    }
                    "subst" => {
                        arity(3)?;
                        let (p, a, x, y) = self.infer_eq(ctx, &args[1])?;
                        let at = self.g.quote(ctx.depth(), &a);
                        let mot_ty = self.eval(ctx, &Term::Pi(Mult::Zero, "_".into(), Rc::new(at), Rc::new(Term::Type)));
                        let mt = self.check(ctx, &args[0], &mot_ty)?;
                        let mv = self.eval(ctx, &mt);
                        let px = self.g.app(mv.clone(), (*x).clone());
                        let ex = self.check(ctx, &args[2], &px)?;
                        let py = self.g.app(mv, (*y).clone());
                        Ok((Term::Subst(Rc::new(p), Rc::new(ex)), py))
                    }
                    "refl" | "nil" | "lam" | "match" => err(
                        e,
                        format!("cannot infer the type of '{}' here; use it where the type is known or annotate with (the T ...)", items[0]),
                    ),
                    _ => self.infer_app(ctx, e, &items[0], args),
                }
            }
        }
    }

    fn infer_atom(&mut self, ctx: &Ctx, e: &Sexp, a: &str) -> R<(Term, Val)> {
        let simple = |t: Term, v: Val| Ok((t, v));
        match a {
            "Type" => simple(Term::Type, Val::Type),
            "Nat" => simple(Term::Nat, Val::Type),
            "U32" => simple(Term::U32, Val::Type),
            "U8" => simple(Term::U8, Val::Type),
            "Bool" => simple(Term::Bool, Val::Type),
            "Unit" => simple(Term::Unit, Val::Type),
            "Str" => simple(Term::Str, Val::Type),
            "File" => simple(Term::File, Val::Type),
            "Z" => simple(Term::Zero, Val::Nat),
            "true" => simple(Term::BoolLit(true), Val::Bool),
            "false" => simple(Term::BoolLit(false), Val::Bool),
            "unit" => simple(Term::TT, Val::Unit),
            "S" => {
                let t = Term::Lam("n".into(), Rc::new(Term::Succ(Rc::new(Term::Var(0)))));
                let ty = Term::Pi(Mult::Many, "n".into(), Rc::new(Term::Nat), Rc::new(Term::Nat));
                Ok((t, self.eval(ctx, &ty)))
            }
            "refl" | "nil" => err(e, format!("cannot infer the type of '{}' here; annotate with (the T {})", a, a)),
            _ => {
                if let Some(l) = ctx.lookup(a) {
                    return Ok((ctx.var_term(l), ctx.types[l].clone()));
                }
                if let Some(d) = self.g.defs.get(a) {
                    if let Some((cur, _)) = &self.cur_def {
                        if cur == a && d.arity > 0 {
                            return err(e, format!("recursive '{}' must be fully applied (termination check)", a));
                        }
                    }
                    return Ok((Term::Global(a.into()), d.ty.clone()));
                }
                if self.structs.contains_key(a) {
                    return Ok((Term::Struct(a.into()), Val::Type));
                }
                if self.enums.contains_key(a) {
                    return Ok((Term::Enum(a.into()), Val::Type));
                }
                if self.fns.contains_key(a) {
                    return err(
                        e,
                        format!("'{}' is a runtime fn; only defs/theorems can appear in types and proofs", a),
                    );
                }
                err(e, format!("unknown identifier '{}'", a))
            }
        }
    }

    fn infer_app(&mut self, ctx: &Ctx, e: &Sexp, head: &Sexp, args: &[Sexp]) -> R<(Term, Val)> {
        if let Some(h) = head.atom() {
            if let Some((cur, arity)) = self.cur_def.clone() {
                if h == cur && ctx.lookup(h).is_none() {
                    if args.len() != arity {
                        return err(e, format!("recursive call to '{}' must be fully applied", h));
                    }
                    let ok = args.iter().enumerate().any(|(i, a)| {
                        a.atom()
                            .and_then(|n| ctx.lookup(n))
                            .map_or(false, |l| ctx.decreasing.contains(&(l, i)))
                    });
                    if !ok {
                        return err(
                            e,
                            format!(
                                "termination check failed: recursive call '{}' has no argument that is a structural subterm (pattern variable) of the matching parameter",
                                e
                            ),
                        );
                    }
                }
            }
        }
        let (mut ft, mut fty) = if head.atom().map_or(false, |h| h != "S" && ctx.lookup(h).is_none() && self.cur_def.as_ref().map_or(false, |(c, _)| c == h)) {
            let h = head.atom().unwrap();
            (Term::Global(h.into()), self.g.defs[h].ty.clone())
        } else {
            self.infer(ctx, head)?
        };
        for a in args {
            let Val::Pi(_, _, aty, clos) = fty else {
                return err(e, format!("'{}' is applied to too many arguments", head));
            };
            let at = self.check(ctx, a, &aty)?;
            let av = self.eval(ctx, &at);
            fty = self.g.apply(&clos, &[av]);
            ft = Term::App(Rc::new(ft), Rc::new(at));
        }
        Ok((ft, fty))
    }

    fn infer_eq(&mut self, ctx: &Ctx, e: &Sexp) -> R<(Term, Rc<Val>, Rc<Val>, Rc<Val>)> {
        let (t, ty) = self.infer(ctx, e)?;
        match ty {
            Val::Eq(a, x, y) => Ok((t, a, x, y)),
            other => err(e, format!("expected an equality proof, found something of type {}", self.show_val(ctx, &other))),
        }
    }

    fn cong_fn(&mut self, ctx: &Ctx, f: &Sexp, a: &Val) -> R<(Val, Val)> {
        if let Some(l) = f.list() {
            if l.len() == 3 && l[0].atom() == Some("lam") {
                let xs = l[1].list().filter(|v| v.len() == 1);
                let Some(xs) = xs else { return err(f, "cong: expected (lam (x) body)") };
                let x = check_name(&xs[0])?;
                let mut c2 = ctx.clone();
                c2.bind(&x, a.clone());
                let (bt, bty) = self.infer(&c2, &l[2])?;
                let bty_t = self.g.quote(c2.depth(), &bty);
                if mentions_var0(&bty_t, 0) {
                    return err(f, "cong: the function's result type must not depend on its argument");
                }
                let lam = Term::Lam(x, Rc::new(bt));
                let mut env = ctx.env.clone();
                env.push(Val::var(ctx.depth()));
                let b = self.g.eval(&env, &bty_t);
                return Ok((self.eval(ctx, &lam), b));
            }
        }
        let (ft, fty) = self.infer(ctx, f)?;
        let Val::Pi(_, _, dom, cod) = fty else { return err(f, "cong: expected a function") };
        if !self.g.conv(ctx.depth(), &dom, a) {
            return self.type_mismatch(ctx, f, a, &dom);
        }
        let b = self.g.apply(&cod, &[Val::var(ctx.depth())]);
        Ok((self.eval(ctx, &ft), b))
    }

    pub fn check(&mut self, ctx: &Ctx, e: &Sexp, ty: &Val) -> R<Term> {
        match (e, ty) {
            (Sexp::Atom(a, _), Val::Eq(_, x, y)) if a == "refl" => {
                if self.g.conv(ctx.depth(), x, y) {
                    Ok(Term::Refl)
                } else {
                    err(
                        e,
                        format!(
                            "refl cannot prove {} = {}: both sides are not definitionally equal",
                            self.show_val(ctx, x),
                            self.show_val(ctx, y)
                        ),
                    )
                }
            }
            (Sexp::Atom(a, _), Val::Vec(n, _)) if a == "nil" => {
                if matches!(**n, Val::Zero) {
                    Ok(Term::Nil)
                } else {
                    err(e, format!("nil has length 0, but the expected length is {}", self.show_val(ctx, n)))
                }
            }
            (Sexp::Num(n, _), Val::U32) => {
                if *n > u32::MAX as u64 {
                    return err(e, "literal does not fit in U32");
                }
                Ok(Term::Lit(*n))
            }
            (Sexp::Num(n, _), Val::U8) => {
                if *n > 255 {
                    return err(e, "literal does not fit in U8");
                }
                Ok(Term::Lit(*n))
            }
            (Sexp::List(items, _), _) if e.head() == Some("lam") => {
                if items.len() != 3 {
                    return err(e, "expected (lam (x ...) body)");
                }
                let Some(xs) = items[1].list() else { return err(&items[1], "expected parameter list") };
                let mut c2 = ctx.clone();
                let mut ty = ty.clone();
                let mut names = vec![];
                for x in xs {
                    let n = check_name(x)?;
                    let Val::Pi(_, _, a, clos) = ty else {
                        return err(e, format!("lambda checked against non-function type {}", self.show_val(ctx, &ty)));
                    };
                    let l = c2.bind(&n, (*a).clone());
                    ty = self.g.apply(&clos, &[Val::var(l)]);
                    names.push(n);
                }
                let mut body = self.check(&c2, &items[2], &ty)?;
                for n in names.into_iter().rev() {
                    body = Term::Lam(n, Rc::new(body));
                }
                Ok(body)
            }
            (Sexp::List(items, _), Val::Vec(n, a)) if e.head() == Some("cons") && items.len() == 3 => {
                let Val::Succ(k) = &**n else {
                    return err(e, format!("cons builds a non-empty Vec, but the expected length is {}", self.show_val(ctx, n)));
                };
                let h = self.check(ctx, &items[1], a)?;
                let t = self.check(ctx, &items[2], &Val::Vec(k.clone(), a.clone()))?;
                let kt = self.g.quote(ctx.depth(), k);
                Ok(Term::Cons(Rc::new(kt), Rc::new(h), Rc::new(t)))
            }
            (Sexp::List(_, _), _) if e.head() == Some("match") => self.check_match(ctx, e, ty),
            _ => {
                let (t, found) = self.infer(ctx, e)?;
                if self.g.conv(ctx.depth(), &found, ty) {
                    Ok(t)
                } else {
                    self.type_mismatch(ctx, e, ty, &found)
                }
            }
        }
    }

    fn refine(&self, ctx: &Ctx, subs: &[(usize, Val)], goal: &Val) -> (Ctx, Val) {
        let d = ctx.depth();
        let mut c = ctx.clone();
        for (l, v) in subs {
            c.env[*l] = v.clone();
        }
        for j in 0..d {
            if subs.iter().any(|(l, _)| *l == j) {
                continue;
            }
            let t = self.g.quote(d, &ctx.env[j]);
            c.env[j] = self.g.eval(&c.env, &t);
        }
        for j in 0..d {
            let t = self.g.quote(d, &ctx.types[j]);
            c.types[j] = self.g.eval(&c.env, &t);
        }
        let gt = self.g.quote(d, goal);
        let g2 = self.g.eval(&c.env, &gt);
        (c, g2)
    }

    fn decreasing_for(&self, ctx: &Ctx, l: Option<usize>) -> Vec<usize> {
        let Some(l) = l else { return vec![] };
        let mut ps: Vec<usize> = ctx.decreasing.iter().filter(|(x, _)| *x == l).map(|(_, p)| *p).collect();
        if let Some((_, arity)) = &self.cur_def {
            if l < *arity {
                ps.push(l);
            }
        }
        ps
    }

    fn check_match(&mut self, ctx: &Ctx, e: &Sexp, goal: &Val) -> R<Term> {
        let items = e.list().unwrap();
        if items.len() < 2 {
            return err(e, "expected (match x clauses...)");
        }
        let scrut = &items[1];
        let svar = scrut.atom().and_then(|a| ctx.lookup(a));
        let (st, sty) = self.infer(ctx, scrut)?;
        let svar = svar.filter(|l| matches!(ctx.env[*l], Val::Neu(Head::Var(x), ref sp) if x == *l && sp.is_empty()));
        let mut clauses: HashMap<String, (Vec<String>, &Sexp)> = HashMap::new();
        for c in &items[2..] {
            let Some(cl) = c.list().filter(|l| l.len() == 2) else {
                return err(c, "expected clause (pattern body)");
            };
            let (ctor, vars) = match &cl[0] {
                Sexp::Atom(a, _) => (a.clone(), vec![]),
                Sexp::List(p, _) if !p.is_empty() => {
                    let vs: R<Vec<String>> = p[1..].iter().map(check_name).collect();
                    (p[0].atom().unwrap_or("").to_string(), vs?)
                }
                _ => return err(&cl[0], "bad pattern"),
            };
            if clauses.insert(ctor.clone(), (vars, &cl[1])).is_some() {
                return err(c, format!("duplicate clause for '{}'", ctor));
            }
        }
        let decr = self.decreasing_for(ctx, svar);
        match sty {
            Val::Nat => {
                for k in clauses.keys() {
                    if k != "Z" && k != "S" {
                        return err(e, format!("unknown Nat constructor '{}' (expected Z or S)", k));
                    }
                }
                let Some((zv, zb)) = clauses.get("Z") else { return err(e, "non-exhaustive match: missing clause Z") };
                let Some((sv, sb)) = clauses.get("S") else { return err(e, "non-exhaustive match: missing clause (S k)") };
                if !zv.is_empty() || sv.len() != 1 {
                    return err(e, "patterns are Z and (S k)");
                }
                let subs: Vec<(usize, Val)> = svar.map(|l| (l, Val::Zero)).into_iter().collect();
                let (cz, gz) = self.refine(ctx, &subs, goal);
                let zt = self.check(&cz, zb, &gz)?;
                let mut cs = ctx.clone();
                let kl = cs.bind(&sv[0], Val::Nat);
                for p in &decr {
                    cs.decreasing.push((kl, *p));
                }
                let subs: Vec<(usize, Val)> =
                    svar.map(|l| (l, Val::Succ(Rc::new(Val::var(kl))))).into_iter().collect();
                let (cs, gs) = self.refine(&cs, &subs, goal);
                let s_t = self.check(&cs, sb, &gs)?;
                Ok(Term::NatCase(Rc::new(st), Rc::new(zt), Rc::new(s_t)))
            }
            Val::Vec(n, a) => {
                for k in clauses.keys() {
                    if k != "nil" && k != "cons" {
                        return err(e, format!("unknown Vec constructor '{}' (expected nil or cons)", k));
                    }
                }
                let nvar = match &*n {
                    Val::Neu(Head::Var(l), sp) if sp.is_empty() => Some(*l),
                    Val::Zero | Val::Succ(_) => None,
                    other => {
                        return err(
                            scrut,
                            format!(
                                "cannot match on a Vec whose length index {} is neither a variable nor Z/S",
                                self.show_val(ctx, other)
                            ),
                        )
                    }
                };
                let nil_possible = !matches!(*n, Val::Succ(_));
                let cons_possible = !matches!(*n, Val::Zero);
                let nil_t = if nil_possible {
                    let Some((nv, nb)) = clauses.get("nil") else { return err(e, "non-exhaustive match: missing clause nil") };
                    if !nv.is_empty() {
                        return err(e, "nil pattern takes no variables");
                    }
                    let mut subs = vec![];
                    if let Some(l) = nvar {
                        subs.push((l, Val::Zero));
                    }
                    if let Some(l) = svar {
                        subs.push((l, Val::Nil));
                    }
                    let (c, g) = self.refine(ctx, &subs, goal);
                    self.check(&c, nb, &g)?
                } else {
                    Term::Refl
                };
                let cons_t = if cons_possible {
                    let Some((cv, cb)) = clauses.get("cons") else {
                        return err(e, "non-exhaustive match: missing clause (cons k h t)");
                    };
                    if cv.len() != 3 {
                        return err(e, "cons pattern is (cons k h t) where k is the tail length");
                    }
                    let mut c = ctx.clone();
                    let kl = match &*n {
                        Val::Succ(m) => c.define(&cv[0], Val::Nat, (**m).clone()),
                        _ => c.bind(&cv[0], Val::Nat),
                    };
                    let hl = c.bind(&cv[1], (*a).clone());
                    let tl = c.bind(&cv[2], Val::Vec(Rc::new(c.env[kl].clone()), a.clone()));
                    for p in &decr {
                        c.decreasing.push((kl, *p));
                        c.decreasing.push((tl, *p));
                    }
                    let mut subs = vec![];
                    if let Some(l) = nvar {
                        subs.push((l, Val::Succ(Rc::new(Val::var(kl)))));
                    }
                    if let Some(l) = svar {
                        subs.push((
                            l,
                            Val::Cons(Rc::new(c.env[kl].clone()), Rc::new(Val::var(hl)), Rc::new(Val::var(tl))),
                        ));
                    }
                    let (c, g) = self.refine(&c, &subs, goal);
                    self.check(&c, cb, &g)?
                } else {
                    Term::Refl
                };
                Ok(Term::VecCase(Rc::new(st), Rc::new(nil_t), Rc::new(cons_t)))
            }
            other => err(scrut, format!("cannot match on a value of type {}", self.show_val(ctx, &other))),
        }
    }

    /// Parse `(params (q x T) ...)` into a context; returns modes, names, type terms.
    pub fn params(&mut self, ctx: &mut Ctx, ps: &Sexp, allow_borrow: bool) -> R<Vec<(PMode, String, Term, Sexp)>> {
        if ps.head() != Some("params") {
            return err(ps, "expected (params (q x T) ...)");
        }
        let mut out = vec![];
        for p in &ps.list().unwrap()[1..] {
            let Some(b) = p.list().filter(|l| l.len() == 3) else {
                return err(p, "expected parameter (q x T) with q in 0, 1, w, inout, read");
            };
            let m = PMode::parse(&b[0])?;
            if !allow_borrow && matches!(m, PMode::Inout | PMode::Read) {
                return err(&b[0], "inout/read parameters are only allowed in fn (runtime code)");
            }
            let x = check_name(&b[1])?;
            let t = self.check_type(ctx, &b[2])?;
            let tv = self.eval(ctx, &t);
            ctx.bind(&x, tv);
            out.push((m, x, t, p.clone()));
        }
        Ok(out)
    }

    /// `(def name (params ...) (ret T) body)` — erased (σ=0) definition or theorem.
    pub fn def(&mut self, d: &Sexp) -> R<()> {
        let items = d.list().unwrap();
        if items.len() != 5 || items[3].head() != Some("ret") || items[3].list().unwrap().len() != 2 {
            return err(d, format!("expected ({} name (params ...) (ret T) body)", items[0]));
        }
        let name = check_name(&items[1])?;
        self.ensure_fresh(&items[1], &name)?;
        let mut ctx = Ctx::default();
        let ps = self.params(&mut ctx, &items[2], false)?;
        let rt = self.check_type(&ctx, &items[3].list().unwrap()[1])?;
        let mut ty = rt.clone();
        for (m, x, t, _) in ps.iter().rev() {
            ty = Term::Pi(m.mult(), x.clone(), Rc::new(t.clone()), Rc::new(ty));
        }
        let tyv = self.g.eval(&vec![], &ty);
        self.g.defs.insert(name.clone(), GDef { ty: tyv, term: None, arity: ps.len() });
        self.cur_def = Some((name.clone(), ps.len()));
        let rv = self.eval(&ctx, &rt);
        let body = self.check(&ctx, &items[4], &rv);
        self.cur_def = None;
        let mut body = match body {
            Ok(b) => b,
            Err(e) => {
                self.g.defs.remove(&name);
                return Err(format!("{}\n  in {} '{}'", e, items[0], name));
            }
        };
        for (_, x, _, _) in ps.iter().rev() {
            body = Term::Lam(x.clone(), Rc::new(body));
        }
        self.g.defs.get_mut(&name).unwrap().term = Some(Rc::new(body));
        Ok(())
    }

    pub fn ensure_fresh(&self, s: &Sexp, name: &str) -> R<()> {
        if self.g.defs.contains_key(name)
            || self.fns.contains_key(name)
            || self.structs.contains_key(name)
            || self.enums.contains_key(name)
            || self.variants.contains_key(name)
        {
            return err(s, format!("'{}' is already defined", name));
        }
        Ok(())
    }
}

/// Does `t` mention the variable with de Bruijn index `i`?
pub fn mentions_var0(t: &Term, i: usize) -> bool {
    use Term::*;
    let m = |x: &Term| mentions_var0(x, i);
    match t {
        Var(j) => *j == i,
        Pi(_, _, a, b) => m(a) || mentions_var0(b, i + 1),
        Lam(_, b) => mentions_var0(b, i + 1),
        App(f, a) => m(f) || m(a),
        Succ(x) | Fin(x) | DynBuf(x) => m(x),
        Eq(a, x, y) | Cons(a, x, y) => m(a) || m(x) || m(y),
        Vec(a, b) | Array(a, b) | Subst(a, b) => m(a) || m(b),
        NatCase(s, z, k) => m(s) || m(z) || mentions_var0(k, i + 1),
        VecCase(s, n, c) => m(s) || m(n) || mentions_var0(c, i + 3),
        EqOp(_, ps) => ps.iter().any(m),
        _ => false,
    }
}
