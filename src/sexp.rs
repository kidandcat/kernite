//! S-expression reader. The whole surface syntax is flat S-expressions
//! (see the design PDF, section 6): no precedence, no ambiguity.

use std::fmt;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub struct Pos {
    pub line: usize,
    pub col: usize,
}

impl fmt::Display for Pos {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        write!(f, "{}:{}", self.line, self.col)
    }
}

#[derive(Clone, Debug)]
pub enum Sexp {
    Atom(String, Pos),
    Num(u64, Pos),
    List(Vec<Sexp>, Pos),
}

impl Sexp {
    pub fn pos(&self) -> Pos {
        match self {
            Sexp::Atom(_, p) | Sexp::Num(_, p) | Sexp::List(_, p) => *p,
        }
    }
    pub fn atom(&self) -> Option<&str> {
        match self {
            Sexp::Atom(s, _) => Some(s),
            _ => None,
        }
    }
    pub fn list(&self) -> Option<&[Sexp]> {
        match self {
            Sexp::List(v, _) => Some(v),
            _ => None,
        }
    }
    /// `(head ...)` -> Some(head)
    pub fn head(&self) -> Option<&str> {
        self.list().and_then(|l| l.first()).and_then(|h| h.atom())
    }
}

impl fmt::Display for Sexp {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        match self {
            Sexp::Atom(s, _) => write!(f, "{}", s),
            Sexp::Num(n, _) => write!(f, "{}", n),
            Sexp::List(v, _) => {
                write!(f, "(")?;
                for (i, x) in v.iter().enumerate() {
                    if i > 0 {
                        write!(f, " ")?;
                    }
                    write!(f, "{}", x)?;
                }
                write!(f, ")")
            }
        }
    }
}

pub fn parse(src: &str) -> Result<Vec<Sexp>, String> {
    let chars: Vec<char> = src.chars().collect();
    let mut i = 0;
    let (mut line, mut col) = (1, 1);
    let mut stack: Vec<(Vec<Sexp>, Pos)> = vec![(Vec::new(), Pos::default())];
    while i < chars.len() {
        let c = chars[i];
        let pos = Pos { line, col };
        if c == '\n' {
            line += 1;
            col = 1;
            i += 1;
            continue;
        }
        if c.is_whitespace() {
            i += 1;
            col += 1;
            continue;
        }
        if c == ';' {
            while i < chars.len() && chars[i] != '\n' {
                i += 1;
            }
            continue;
        }
        if c == '(' {
            stack.push((Vec::new(), pos));
            i += 1;
            col += 1;
            continue;
        }
        if c == ')' {
            if stack.len() == 1 {
                return Err(format!("{}: unexpected ')'", pos));
            }
            let (items, p) = stack.pop().unwrap();
            stack.last_mut().unwrap().0.push(Sexp::List(items, p));
            i += 1;
            col += 1;
            continue;
        }
        let start = i;
        while i < chars.len() && !chars[i].is_whitespace() && !"();".contains(chars[i]) {
            i += 1;
        }
        let tok: String = chars[start..i].iter().collect();
        col += i - start;
        if tok.chars().all(|c| c.is_ascii_digit()) {
            let n = tok
                .parse::<u64>()
                .map_err(|_| format!("{}: number too large '{}'", pos, tok))?;
            stack.last_mut().unwrap().0.push(Sexp::Num(n, pos));
        } else {
            stack.last_mut().unwrap().0.push(Sexp::Atom(tok, pos));
        }
    }
    if stack.len() != 1 {
        let (_, p) = stack.last().unwrap();
        return Err(format!("{}: unclosed '('", p));
    }
    Ok(stack.pop().unwrap().0)
}
