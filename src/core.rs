//! Core QTT terms, values, Normalization by Evaluation (NbE) and
//! definitional equality (conversion).
//!
//! Terms use de Bruijn indices; values use de Bruijn levels.

use std::collections::HashMap;
use std::rc::Rc;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Mult {
    Zero,
    One,
    Many,
}

impl Mult {
    pub fn show(self) -> &'static str {
        match self {
            Mult::Zero => "0",
            Mult::One => "1",
            Mult::Many => "w",
        }
    }
}

pub type RcT = Rc<Term>;

#[derive(Clone, Debug)]
pub enum Term {
    Var(usize),
    Global(String),
    Type,
    Pi(Mult, String, RcT, RcT),
    Lam(String, RcT),
    App(RcT, RcT),
    Nat,
    Zero,
    Succ(RcT),
    U32,
    U8,
    Bool,
    Unit,
    Str,
    File,
    DynBuf(RcT),
    Lit(u64),
    BoolLit(bool),
    StrLit(String),
    TT,
    Eq(RcT, RcT, RcT),
    Refl,
    Vec(RcT, RcT),
    Nil,
    Cons(RcT, RcT, RcT),
    Fin(RcT),
    Array(RcT, RcT),
    Struct(String),
    Enum(String),
    /// scrutinee, zero branch, succ branch (binds 1: k)
    NatCase(RcT, RcT, RcT),
    /// scrutinee, nil branch, cons branch (binds 3: k h t)
    VecCase(RcT, RcT, RcT),
    /// proof combinator (cong/sym/trans): reduces to refl when all proofs are refl
    EqOp(&'static str, Vec<Term>),
    /// transport: (subst p e) reduces to e when p is refl
    Subst(RcT, RcT),
}

#[derive(Clone, Debug, PartialEq)]
pub enum Head {
    Var(usize),
    Global(String),
}

pub type Env = Vec<Val>;

#[derive(Clone, Debug)]
pub struct Closure {
    pub env: Env,
    pub body: RcT,
}

#[derive(Clone, Debug)]
pub enum Elim {
    App(Val),
    NatCase(Env, RcT, RcT),
    VecCase(Env, RcT, RcT),
}

#[derive(Clone, Debug)]
pub enum Val {
    Neu(Head, Vec<Elim>),
    Type,
    Pi(Mult, String, Rc<Val>, Closure),
    Lam(String, Closure),
    Nat,
    Zero,
    Succ(Rc<Val>),
    U32,
    U8,
    Bool,
    Unit,
    Str,
    File,
    DynBuf(Rc<Val>),
    Lit(u64),
    BoolLit(bool),
    StrLit(String),
    TT,
    Eq(Rc<Val>, Rc<Val>, Rc<Val>),
    Refl,
    Vec(Rc<Val>, Rc<Val>),
    Nil,
    Cons(Rc<Val>, Rc<Val>, Rc<Val>),
    Fin(Rc<Val>),
    Array(Rc<Val>, Rc<Val>),
    Struct(String),
    Enum(String),
    EqOp(&'static str, Vec<Val>),
    Subst(Rc<Val>, Rc<Val>),
}

impl Val {
    pub fn var(l: usize) -> Val {
        Val::Neu(Head::Var(l), vec![])
    }
}

pub struct GDef {
    pub ty: Val,
    /// None while the definition itself is being checked (no unfolding).
    pub term: Option<RcT>,
    pub arity: usize,
}

#[derive(Default)]
pub struct Globals {
    pub defs: HashMap<String, GDef>,
}

fn rc(v: Val) -> Rc<Val> {
    Rc::new(v)
}

impl Globals {
    pub fn eval(&self, env: &Env, t: &Term) -> Val {
        match t {
            Term::Var(i) => env[env.len() - 1 - i].clone(),
            Term::Global(n) => match self.defs.get(n) {
                Some(GDef { term: Some(body), arity: 0, .. }) => self.eval(&vec![], body),
                _ => Val::Neu(Head::Global(n.clone()), vec![]),
            },
            Term::Type => Val::Type,
            Term::Pi(q, x, a, b) => Val::Pi(
                *q,
                x.clone(),
                rc(self.eval(env, a)),
                Closure { env: env.clone(), body: b.clone() },
            ),
            Term::Lam(x, b) => Val::Lam(x.clone(), Closure { env: env.clone(), body: b.clone() }),
            Term::App(f, a) => {
                let fv = self.eval(env, f);
                let av = self.eval(env, a);
                self.app(fv, av)
            }
            Term::Nat => Val::Nat,
            Term::Zero => Val::Zero,
            Term::Succ(n) => Val::Succ(rc(self.eval(env, n))),
            Term::U32 => Val::U32,
            Term::U8 => Val::U8,
            Term::Bool => Val::Bool,
            Term::Unit => Val::Unit,
            Term::Str => Val::Str,
            Term::File => Val::File,
            Term::DynBuf(a) => Val::DynBuf(rc(self.eval(env, a))),
            Term::Lit(n) => Val::Lit(*n),
            Term::BoolLit(b) => Val::BoolLit(*b),
            Term::StrLit(s) => Val::StrLit(s.clone()),
            Term::TT => Val::TT,
            Term::Eq(a, x, y) => Val::Eq(
                rc(self.eval(env, a)),
                rc(self.eval(env, x)),
                rc(self.eval(env, y)),
            ),
            Term::Refl => Val::Refl,
            Term::Vec(n, a) => Val::Vec(rc(self.eval(env, n)), rc(self.eval(env, a))),
            Term::Nil => Val::Nil,
            Term::Cons(k, h, t) => Val::Cons(
                rc(self.eval(env, k)),
                rc(self.eval(env, h)),
                rc(self.eval(env, t)),
            ),
            Term::Fin(n) => Val::Fin(rc(self.eval(env, n))),
            Term::Array(n, a) => Val::Array(rc(self.eval(env, n)), rc(self.eval(env, a))),
            Term::Struct(s) => Val::Struct(s.clone()),
            Term::Enum(s) => Val::Enum(s.clone()),
            Term::NatCase(s, z, k) => {
                let sv = self.eval(env, s);
                self.nat_case(sv, env.clone(), z.clone(), k.clone())
            }
            Term::VecCase(s, n, c) => {
                let sv = self.eval(env, s);
                self.vec_case(sv, env.clone(), n.clone(), c.clone())
            }
            Term::EqOp(name, ps) => {
                let vs: Vec<Val> = ps.iter().map(|p| self.eval(env, p)).collect();
                if vs.iter().all(|v| matches!(v, Val::Refl)) {
                    Val::Refl
                } else {
                    Val::EqOp(name, vs)
                }
            }
            Term::Subst(p, e) => {
                let pv = self.eval(env, p);
                let ev = self.eval(env, e);
                if matches!(pv, Val::Refl) {
                    ev
                } else {
                    Val::Subst(rc(pv), rc(ev))
                }
            }
        }
    }

    pub fn apply(&self, c: &Closure, args: &[Val]) -> Val {
        let mut env = c.env.clone();
        env.extend_from_slice(args);
        self.eval(&env, &c.body)
    }

    pub fn app(&self, f: Val, a: Val) -> Val {
        match f {
            Val::Lam(_, c) => self.apply(&c, &[a]),
            Val::Neu(h, mut sp) => {
                sp.push(Elim::App(a));
                if let Head::Global(name) = &h {
                    if let Some(GDef { term: Some(body), arity, .. }) = self.defs.get(name) {
                        if *arity == sp.len() && sp.iter().all(|e| matches!(e, Elim::App(_))) {
                            let mut v = self.eval(&vec![], body);
                            for e in &sp {
                                if let Elim::App(x) = e {
                                    v = self.app(v, x.clone());
                                }
                            }
                            let stuck = matches!(&v, Val::Neu(_, sp2)
                                if matches!(sp2.last(), Some(Elim::NatCase(..)) | Some(Elim::VecCase(..))));
                            if !stuck {
                                return v;
                            }
                        }
                    }
                }
                Val::Neu(h, sp)
            }
            other => panic!("internal: applying a non-function {:?}", other),
        }
    }

    pub fn nat_case(&self, s: Val, env: Env, z: RcT, k: RcT) -> Val {
        match s {
            Val::Zero => self.eval(&env, &z),
            Val::Succ(n) => {
                let mut e = env;
                e.push((*n).clone());
                self.eval(&e, &k)
            }
            Val::Neu(h, mut sp) => {
                sp.push(Elim::NatCase(env, z, k));
                Val::Neu(h, sp)
            }
            other => panic!("internal: Nat match on {:?}", other),
        }
    }

    pub fn vec_case(&self, s: Val, env: Env, n: RcT, c: RcT) -> Val {
        match s {
            Val::Nil => self.eval(&env, &n),
            Val::Cons(k, h, t) => {
                let mut e = env;
                e.push((*k).clone());
                e.push((*h).clone());
                e.push((*t).clone());
                self.eval(&e, &c)
            }
            Val::Neu(hd, mut sp) => {
                sp.push(Elim::VecCase(env, n, c));
                Val::Neu(hd, sp)
            }
            other => panic!("internal: Vec match on {:?}", other),
        }
    }

    pub fn quote(&self, d: usize, v: &Val) -> Term {
        let q = |v: &Val| Rc::new(self.quote(d, v));
        match v {
            Val::Neu(h, sp) => {
                let mut t = match h {
                    Head::Var(l) => Term::Var(d - 1 - l),
                    Head::Global(n) => Term::Global(n.clone()),
                };
                for e in sp {
                    t = match e {
                        Elim::App(a) => Term::App(Rc::new(t), q(a)),
                        Elim::NatCase(env, z, k) => {
                            let zv = self.eval(env, z);
                            let mut e2 = env.clone();
                            e2.push(Val::var(d));
                            let kv = self.eval(&e2, k);
                            Term::NatCase(Rc::new(t), q(&zv), Rc::new(self.quote(d + 1, &kv)))
                        }
                        Elim::VecCase(env, n, c) => {
                            let nv = self.eval(env, n);
                            let mut e2 = env.clone();
                            e2.extend([Val::var(d), Val::var(d + 1), Val::var(d + 2)]);
                            let cv = self.eval(&e2, c);
                            Term::VecCase(Rc::new(t), q(&nv), Rc::new(self.quote(d + 3, &cv)))
                        }
                    }
                }
                t
            }
            Val::Type => Term::Type,
            Val::Pi(m, x, a, b) => {
                let bv = self.apply(b, &[Val::var(d)]);
                Term::Pi(*m, x.clone(), q(a), Rc::new(self.quote(d + 1, &bv)))
            }
            Val::Lam(x, b) => {
                let bv = self.apply(b, &[Val::var(d)]);
                Term::Lam(x.clone(), Rc::new(self.quote(d + 1, &bv)))
            }
            Val::Nat => Term::Nat,
            Val::Zero => Term::Zero,
            Val::Succ(n) => Term::Succ(q(n)),
            Val::U32 => Term::U32,
            Val::U8 => Term::U8,
            Val::Bool => Term::Bool,
            Val::Unit => Term::Unit,
            Val::Str => Term::Str,
            Val::File => Term::File,
            Val::DynBuf(a) => Term::DynBuf(q(a)),
            Val::Lit(n) => Term::Lit(*n),
            Val::BoolLit(b) => Term::BoolLit(*b),
            Val::StrLit(s) => Term::StrLit(s.clone()),
            Val::TT => Term::TT,
            Val::Eq(a, x, y) => Term::Eq(q(a), q(x), q(y)),
            Val::Refl => Term::Refl,
            Val::Vec(n, a) => Term::Vec(q(n), q(a)),
            Val::Nil => Term::Nil,
            Val::Cons(k, h, t) => Term::Cons(q(k), q(h), q(t)),
            Val::Fin(n) => Term::Fin(q(n)),
            Val::Array(n, a) => Term::Array(q(n), q(a)),
            Val::Struct(s) => Term::Struct(s.clone()),
            Val::Enum(s) => Term::Enum(s.clone()),
            Val::EqOp(n, ps) => Term::EqOp(n, ps.iter().map(|p| self.quote(d, p)).collect()),
            Val::Subst(p, e) => Term::Subst(q(p), q(e)),
        }
    }

    /// Definitional equality (beta, eta for functions, unfolding of definitions).
    pub fn conv(&self, d: usize, a: &Val, b: &Val) -> bool {
        use Val::*;
        match (a, b) {
            (Lam(_, c1), Lam(_, c2)) => {
                let x = Val::var(d);
                self.conv(d + 1, &self.apply(c1, &[x.clone()]), &self.apply(c2, &[x]))
            }
            (Lam(_, c), f) | (f, Lam(_, c)) => {
                let x = Val::var(d);
                let fx = self.app(f.clone(), x.clone());
                self.conv(d + 1, &self.apply(c, &[x]), &fx)
            }
            (Pi(m1, _, a1, b1), Pi(m2, _, a2, b2)) => {
                let x = Val::var(d);
                m1 == m2
                    && self.conv(d, a1, a2)
                    && self.conv(d + 1, &self.apply(b1, &[x.clone()]), &self.apply(b2, &[x]))
            }
            (Neu(h1, s1), Neu(h2, s2)) => {
                h1 == h2 && s1.len() == s2.len() && s1.iter().zip(s2).all(|(e1, e2)| self.conv_elim(d, e1, e2))
            }
            (Succ(x), Succ(y)) => self.conv(d, x, y),
            (Lit(x), Lit(y)) => x == y,
            (BoolLit(x), BoolLit(y)) => x == y,
            (StrLit(x), StrLit(y)) => x == y,
            (DynBuf(a1), DynBuf(a2)) => self.conv(d, a1, a2),
            (Eq(a1, x1, y1), Eq(a2, x2, y2)) => {
                self.conv(d, a1, a2) && self.conv(d, x1, x2) && self.conv(d, y1, y2)
            }
            (Vec(n1, a1), Vec(n2, a2)) | (Array(n1, a1), Array(n2, a2)) => {
                self.conv(d, n1, n2) && self.conv(d, a1, a2)
            }
            (Cons(k1, h1, t1), Cons(k2, h2, t2)) => {
                self.conv(d, k1, k2) && self.conv(d, h1, h2) && self.conv(d, t1, t2)
            }
            (Fin(n1), Fin(n2)) => self.conv(d, n1, n2),
            (Struct(x), Struct(y)) => x == y,
            (Enum(x), Enum(y)) => x == y,
            (EqOp(n1, p1), EqOp(n2, p2)) => {
                n1 == n2 && p1.len() == p2.len() && p1.iter().zip(p2).all(|(x, y)| self.conv(d, x, y))
            }
            (Subst(p1, e1), Subst(p2, e2)) => self.conv(d, p1, p2) && self.conv(d, e1, e2),
            (Type, Type) | (Nat, Nat) | (Zero, Zero) | (U32, U32) | (U8, U8) | (Bool, Bool)
            | (Unit, Unit) | (Str, Str) | (File, File) | (TT, TT) | (Refl, Refl) | (Nil, Nil) => true,
            _ => false,
        }
    }

    fn conv_elim(&self, d: usize, a: &Elim, b: &Elim) -> bool {
        match (a, b) {
            (Elim::App(x), Elim::App(y)) => self.conv(d, x, y),
            (Elim::NatCase(e1, z1, k1), Elim::NatCase(e2, z2, k2)) => {
                let x = Val::var(d);
                let (mut f1, mut f2) = (e1.clone(), e2.clone());
                f1.push(x.clone());
                f2.push(x);
                self.conv(d, &self.eval(e1, z1), &self.eval(e2, z2))
                    && self.conv(d + 1, &self.eval(&f1, k1), &self.eval(&f2, k2))
            }
            (Elim::VecCase(e1, n1, c1), Elim::VecCase(e2, n2, c2)) => {
                let xs = [Val::var(d), Val::var(d + 1), Val::var(d + 2)];
                let (mut f1, mut f2) = (e1.clone(), e2.clone());
                f1.extend(xs.clone());
                f2.extend(xs);
                self.conv(d, &self.eval(e1, n1), &self.eval(e2, n2))
                    && self.conv(d + 3, &self.eval(&f1, c1), &self.eval(&f2, c2))
            }
            _ => false,
        }
    }
}

/// Numeric value of a closed Nat (S^k Z).
pub fn nat_value(v: &Val) -> Option<u64> {
    match v {
        Val::Zero => Some(0),
        Val::Succ(n) => nat_value(n).map(|k| k + 1),
        _ => None,
    }
}

pub fn nat_term(n: u64) -> Term {
    let mut t = Term::Zero;
    for _ in 0..n {
        t = Term::Succ(Rc::new(t));
    }
    t
}

/// Pretty printer; `names` are the names of the variables in scope (level order).
pub fn show(t: &Term, names: &mut Vec<String>) -> String {
    match t {
        Term::Var(i) => {
            if *i < names.len() {
                names[names.len() - 1 - i].clone()
            } else {
                format!("#{}", i)
            }
        }
        Term::Global(n) => n.clone(),
        Term::Type => "Type".into(),
        Term::Pi(m, x, a, b) => {
            let sa = show(a, names);
            names.push(x.clone());
            let sb = show(b, names);
            names.pop();
            format!("(Pi ({} {} {}) {})", m.show(), x, sa, sb)
        }
        Term::Lam(x, b) => {
            names.push(x.clone());
            let sb = show(b, names);
            names.pop();
            format!("(lam ({}) {})", x, sb)
        }
        Term::App(..) => {
            let mut args = vec![];
            let mut f = t;
            while let Term::App(g, a) = f {
                args.push(show(a, names));
                f = g;
            }
            args.reverse();
            format!("({} {})", show(f, names), args.join(" "))
        }
        Term::Nat => "Nat".into(),
        Term::Zero => "0".into(),
        Term::Succ(n) => {
            let mut k = 1;
            let mut cur = n;
            while let Term::Succ(m) = &**cur {
                k += 1;
                cur = m;
            }
            if let Term::Zero = &**cur {
                format!("{}", k)
            } else {
                let mut s = show(cur, names);
                for _ in 0..k {
                    s = format!("(S {})", s);
                }
                s
            }
        }
        Term::U32 => "U32".into(),
        Term::U8 => "U8".into(),
        Term::Bool => "Bool".into(),
        Term::Unit => "Unit".into(),
        Term::Str => "Str".into(),
        Term::File => "File".into(),
        Term::DynBuf(a) => format!("(DynBuf {})", show(a, names)),
        Term::Lit(n) => format!("{}", n),
        Term::BoolLit(b) => format!("{}", b),
        Term::StrLit(s) => format!("\"{}\"", s),
        Term::TT => "unit".into(),
        Term::Eq(a, x, y) => format!("(Eq {} {} {})", show(a, names), show(x, names), show(y, names)),
        Term::Refl => "refl".into(),
        Term::Vec(n, a) => format!("(Vec {} {})", show(n, names), show(a, names)),
        Term::Nil => "nil".into(),
        Term::Cons(_, h, tl) => format!("(cons {} {})", show(h, names), show(tl, names)),
        Term::Fin(n) => format!("(Fin {})", show(n, names)),
        Term::Array(n, a) => format!("(Array {} {})", show(n, names), show(a, names)),
        Term::Struct(s) => s.clone(),
        Term::Enum(s) => s.clone(),
        Term::NatCase(s, z, k) => {
            let ss = show(s, names);
            let sz = show(z, names);
            names.push("k".into());
            let sk = show(k, names);
            names.pop();
            format!("(match {} (Z {}) ((S k) {}))", ss, sz, sk)
        }
        Term::VecCase(s, n, c) => {
            let ss = show(s, names);
            let sn = show(n, names);
            names.extend(["k".to_string(), "h".into(), "t".into()]);
            let sc = show(c, names);
            names.truncate(names.len() - 3);
            format!("(match {} (nil {}) ((cons k h t) {}))", ss, sn, sc)
        }
        Term::EqOp(n, ps) => {
            let v: Vec<String> = ps.iter().map(|p| show(p, names)).collect();
            format!("({} {})", n, v.join(" "))
        }
        Term::Subst(p, e) => format!("(subst {} {})", show(p, names), show(e, names)),
    }
}
