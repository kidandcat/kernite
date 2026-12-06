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
    Str(String, Pos),
    List(Vec<Sexp>, Pos),
}

impl Sexp {
    pub fn pos(&self) -> Pos {
        match self {
            Sexp::Atom(_, p) | Sexp::Num(_, p) | Sexp::Str(_, p) | Sexp::List(_, p) => *p,
        }
    }
    pub fn atom(&self) -> Option<&str> {
        match self {
            Sexp::Atom(s, _) => Some(s),
            _ => None,
        }
    }
    pub fn str_lit(&self) -> Option<&str> {
        match self {
            Sexp::Str(s, _) => Some(s),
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
            Sexp::Str(s, _) => {
                write!(f, "\"")?;
                for ch in s.chars() {
                    match ch {
                        '\n' => write!(f, "\\n")?,
                        '\r' => write!(f, "\\r")?,
                        '\t' => write!(f, "\\t")?,
                        '\\' => write!(f, "\\\\")?,
                        '"' => write!(f, "\\\"")?,
                        '\0' => write!(f, "\\0")?,
                        c => write!(f, "{}", c)?,
                    }
                }
                write!(f, "\"")
            }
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
    let bytes = src.as_bytes();
    let mut i = 0;
    let (mut line, mut col) = (1usize, 1usize);
    let mut stack: Vec<(Vec<Sexp>, Pos)> = vec![(Vec::new(), Pos::default())];
    while i < bytes.len() {
        let b = bytes[i];
        let pos = Pos { line, col };
        if b == b'\n' {
            line += 1;
            col = 1;
            i += 1;
            continue;
        }
        if b == b' ' || b == b'\t' || b == b'\r' {
            i += 1;
            col += 1;
            continue;
        }
        if b == b';' {
            while i < bytes.len() && bytes[i] != b'\n' {
                i += 1;
            }
            continue;
        }
        if b == b'(' {
            stack.push((Vec::new(), pos));
            i += 1;
            col += 1;
            continue;
        }
        if b == b')' {
            if stack.len() == 1 {
                return Err(format!("{}: unexpected ')'", pos));
            }
            let (items, p) = stack.pop().unwrap();
            stack.last_mut().unwrap().0.push(Sexp::List(items, p));
            i += 1;
            col += 1;
            continue;
        }
        if b == b'"' {
            i += 1;
            col += 1;
            let mut s = String::new();
            let mut closed = false;
            while i < bytes.len() {
                let c = bytes[i];
                if c == b'"' {
                    i += 1;
                    col += 1;
                    closed = true;
                    break;
                }
                if c == b'\n' {
                    return Err(format!("{}: unclosed string literal", pos));
                }
                if c == b'\\' {
                    i += 1;
                    col += 1;
                    if i >= bytes.len() {
                        return Err(format!("{}: unclosed escape in string literal", pos));
                    }
                    let esc = match bytes[i] {
                        b'n' => '\n',
                        b'r' => '\r',
                        b't' => '\t',
                        b'\\' => '\\',
                        b'"' => '"',
                        b'0' => '\0',
                        other => return Err(format!("{}: unknown escape '\\{}'", Pos { line, col }, other as char)),
                    };
                    s.push(esc);
                    i += 1;
                    col += 1;
                } else {
                    s.push(c as char);
                    i += 1;
                    col += 1;
                }
            }
            if !closed {
                return Err(format!("{}: unclosed string literal", pos));
            }
            stack.last_mut().unwrap().0.push(Sexp::Str(s, pos));
            continue;
        }
        if b == b'\'' {
            i += 1;
            col += 1;
            if i >= bytes.len() {
                return Err(format!("{}: unclosed char literal", pos));
            }
            let ch: u8 = if bytes[i] == b'\\' {
                i += 1;
                col += 1;
                if i >= bytes.len() {
                    return Err(format!("{}: unclosed char literal", pos));
                }
                let v = match bytes[i] {
                    b'n' => b'\n',
                    b'r' => b'\r',
                    b't' => b'\t',
                    b'\\' => b'\\',
                    b'\'' => b'\'',
                    b'0' => 0,
                    other => return Err(format!("{}: unknown char escape '\\{}'", pos, other as char)),
                };
                i += 1;
                col += 1;
                v
            } else {
                let v = bytes[i];
                i += 1;
                col += 1;
                v
            };
            if i >= bytes.len() || bytes[i] != b'\'' {
                return Err(format!("{}: unclosed char literal", pos));
            }
            i += 1;
            col += 1;
            stack.last_mut().unwrap().0.push(Sexp::Num(ch as u64, pos));
            continue;
        }
        let start = i;
        while i < bytes.len()
            && !matches!(bytes[i], b' ' | b'\t' | b'\r' | b'\n' | b'(' | b')' | b';' | b'"')
        {
            i += 1;
        }
        let tok = String::from_utf8_lossy(&bytes[start..i]).into_owned();
        col += i - start;
        if tok.bytes().all(|c| c.is_ascii_digit()) {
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
