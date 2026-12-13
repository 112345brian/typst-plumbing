//! `value |> step` becomes `step(value)`. The source is first turned into a
//! "shadow" that Typst's parser accepts, with `or` for each `|>`; the tree of
//! the shadow says what is code, text or a comment, and where each value
//! starts. The result is cut from the original source.

use std::borrow::Cow;
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};

use typst_syntax::{is_id_continue, parse, parse_code, SyntaxKind as K, SyntaxNode};

use crate::tree::{comment, kids, leaves, parts, trivia};

const KEYWORDS: [&str; 10] = ["let", "set", "show", "import", "include", "context", "if", "for", "while", "return"];
const NO_VALUE: &str = "nothing to pipe. Put a value before `|>`";
const NO_TEXT_VALUE: &str = "nothing to pipe. Put `text` or a #call before `|>`";
const NOT_A_FUNCTION: &str = "the step after `|>` must be a function";

/// The source with edits that keep track of where each byte came from.
struct Shadow {
    text: Vec<u8>,
    /// For each byte of `text`, and its end, the offset in the source.
    map: Vec<usize>,
    /// A `z` put before the `.` of `.len()`, which leaves the placeholder out.
    implied: HashSet<usize>,
}

impl Shadow {
    /// `or` for each `|>`, padded so that it stays a word of its own.
    fn new(source: &str) -> (Shadow, Vec<usize>) {
        let bytes = source.as_bytes();
        let mut text = Vec::with_capacity(bytes.len() + 64);
        let mut map = Vec::with_capacity(bytes.len() + 64);
        let mut pipes = Vec::new();
        let mut implied = HashSet::new();
        let mut i = 0;
        while i < bytes.len() {
            let escaped = bytes[..i].iter().rev().take_while(|b| **b == b'\\').count() % 2 == 1;
            if bytes[i..].starts_with(b"|>") && !escaped {
                text.push(b' ');
                map.push(i);
                pipes.push(text.len());
                text.extend_from_slice(b"or ");
                map.extend_from_slice(&[i, i + 1, i + 2]);
                i += 2;
            } else {
                if bytes[i] == b'.' && bytes.get(i + 1).is_some_and(|c| c.is_ascii_alphabetic()) && expects_value(&text) {
                    implied.insert(text.len());
                    text.push(b'z');
                    map.push(i);
                }
                text.push(bytes[i]);
                map.push(i);
                i += 1;
            }
        }
        map.push(bytes.len());
        (Shadow { text, map, implied }, pipes)
    }

    fn str(&self) -> &str {
        // SAFETY: `text` starts as a `str`, and edits only ever write ASCII
        // over whole characters. Checking it each time made big files slow.
        unsafe { std::str::from_utf8_unchecked(&self.text) }
    }

    fn blank(&mut self, from: usize, to: usize) {
        self.text[from..to].fill(b' ');
    }
}

/// Whether what comes after `before` has to be a value: after `(`, a comma,
/// an operator, and the like.
fn expects_value(before: &[u8]) -> bool {
    let end = before.iter().rposition(|c| !c.is_ascii_whitespace()).map_or(0, |k| k + 1);
    let before = &before[..end];
    if before.last().is_some_and(|c| b"([,:+-*/=<>!#".contains(c)) {
        return true;
    }
    let from = before.iter().rposition(|c| !c.is_ascii_alphanumeric() && *c != b'-' && *c != b'_').map_or(0, |k| k + 1);
    matches!(&before[from..], b"not" | b"and" | b"or" | b"in" | b"if" | b"return")
}

/// Whether `text` starts with a call, as in `upper()` or `str.rev()`.
fn calls(text: &[u8]) -> bool {
    let name = text.iter().take_while(|c| c.is_ascii_alphanumeric() || b"-_".contains(c) || !c.is_ascii()).count();
    match text.get(name) {
        Some(b'(') => true,
        Some(b'[') => name > 0,
        Some(b'.') => name > 0 && text.get(name + 1).is_some_and(|c| c.is_ascii_alphabetic()),
        _ => false,
    }
}

fn line(source: &str, at: usize) -> usize {
    source[..at.min(source.len())].matches('\n').count() + 1
}

fn fail<T>(source: &str, file: Option<&str>, at: usize, message: &str) -> Result<T, String> {
    let name = file.map(|f| format!("{f}, ")).unwrap_or_default();
    Err(format!("plumbing: {name}line {}: {message}", line(source, at)))
}

/// The `]` or `)` that closes a bracket opened just before `from`, read as code.
fn closer(text: &str, from: usize, want: &str) -> Option<usize> {
    let mut size = 256;
    loop {
        let mut end = (from + size).min(text.len());
        while !text.is_char_boundary(end) {
            end += 1;
        }
        let code = parse_code(&text[from..end]);
        let mut all = Vec::new();
        leaves(&code, 0, &mut all);
        let mut depth = 0;
        for (node, i) in all {
            match node.kind() {
                K::LeftBracket | K::LeftParen | K::LeftBrace => depth += 1,
                K::RightBracket | K::RightParen | K::RightBrace if depth > 0 => depth -= 1,
                K::Error if depth == 0 && node.leaf_text() == want => return Some(from + i),
                _ => {}
            }
        }
        if end == text.len() {
            return None;
        }
        size *= 4;
    }
}

/// Where each pipe stands.
#[derive(Clone, Copy, PartialEq)]
enum Place {
    /// In a string, comment, raw text, link or math: only characters.
    Dead,
    Text,
    Code,
}

fn places(tree: &SyntaxNode, pipes: &[usize]) -> Vec<Place> {
    fn walk(node: &SyntaxNode, at: usize, pipes: &[usize], math: bool, out: &mut [Place]) {
        let first = pipes.partition_point(|&p| p < at);
        let last = pipes.partition_point(|&p| p < at + node.len());
        if first == last {
            return;
        }
        let kind = node.kind();
        let math = match kind {
            K::Equation | K::Math => true,
            K::CodeBlock | K::ContentBlock | K::Code => false,
            _ => math,
        };
        if matches!(kind, K::Str | K::LineComment | K::BlockComment | K::Raw | K::Link) {
            out[first..last].fill(Place::Dead);
        } else if node.children().len() == 0 {
            let place = match kind {
                _ if math && kind != K::Or => Place::Dead,
                K::Text => Place::Text,
                _ => Place::Code,
            };
            out[first..last].fill(place);
        } else {
            for (child, i) in kids(node, at) {
                walk(child, i, pipes, math, out);
            }
        }
    }
    let mut out = vec![Place::Dead; pipes.len()];
    walk(tree, 0, pipes, false, &mut out);
    out
}

struct Doc<'a> {
    source: &'a str,
    file: Option<&'a str>,
    shadow: Shadow,
    /// The pipes that have to be used up: by the offset of their `or`.
    live: BTreeSet<usize>,
    /// Those whose step was written with a `#`.
    hashed: HashSet<usize>,
    /// Offsets of the `.` placeholders.
    dots: BTreeSet<usize>,
    /// The bytes of the source that change in the output: brackets of steps.
    brackets: BTreeMap<usize, u8>,
    used: std::cell::RefCell<HashSet<usize>>,
    keep_lines: bool,
    /// Every `|>`, whether or not it is one.
    pipes: Vec<usize>,
}

/// What an argument list is being rewritten for: the value for its `.`.
struct Hole<'v> {
    value: &'v str,
    filled: std::cell::Cell<bool>,
}

/// Where each pipe's step starts: after spaces.
fn after_spaces(text: &[u8], mut i: usize) -> usize {
    while text.get(i).is_some_and(|c| c.is_ascii_whitespace()) {
        i += 1;
    }
    i
}

/// A newline or comment next to a pipe does not end the statement: blank them.
/// Notes the pipes that a blank line cuts off, and those that are commented out.
fn join(shadow: &mut Shadow, tree: &SyntaxNode, pipes: &[usize], now: &[Place], commented: &mut HashSet<usize>, broken: &mut HashSet<usize>) {
    let mut all = Vec::new();
    leaves(tree, 0, &mut all);
    let starts: HashMap<usize, (usize, bool)> = all.iter().filter(|(n, _)| trivia(n.kind())).map(|(n, i)| (*i, (i + n.len(), comment(n.kind())))).collect();
    let ends: HashMap<usize, (usize, bool)> = starts.iter().map(|(a, (b, c))| (*b, (*a, *c))).collect();
    // A run of spaces and comments, unless a blank line is in it.
    let run = |text: &[u8], mut edge: usize, back: bool| {
        let mut spans = Vec::new();
        loop {
            let span = if back { ends.get(&edge).map(|&(a, c)| (a, edge, c)) } else { starts.get(&edge).map(|&(b, c)| (edge, b, c)) };
            let Some((a, b, c)) = span else { break };
            spans.push((a, b, c));
            edge = if back { a } else { b };
        }
        let (from, to) = match (spans.iter().map(|s| s.0).min(), spans.iter().map(|s| s.1).max()) {
            (Some(from), Some(to)) => (from, to),
            _ => return (Vec::new(), false),
        };
        let between = String::from_utf8_lossy(&text[from..to]);
        let lines: Vec<&str> = between.split('\n').collect();
        // A line with nothing on it, not even a comment.
        let blank = lines.len() > 2 && lines[1..lines.len() - 1].iter().any(|l| l.trim().is_empty());
        (spans, blank)
    };
    let mut joins = Vec::new();
    for (&p, &place) in pipes.iter().zip(now) {
        if place == Place::Dead || commented.contains(&p) {
            continue;
        }
        // The padding belongs to the whitespace on either side.
        let (mut back, gap_back) = run(&shadow.text, p, true);
        let (mut forward, gap_forward) = run(&shadow.text, p + 2, false);
        if gap_back || gap_forward {
            broken.insert(p);
            continue;
        }
        // In text, a line that starts with `|>` carries a chain on only if a
        // `#` or a call follows. Otherwise it is writing.
        let step = after_spaces(&shadow.text, p + 2);
        let starts_line = back.iter().any(|&(a, b, _)| shadow.text[a..b].contains(&b'\n'));
        if place == Place::Text && starts_line && shadow.text.get(step) != Some(&b'#') && !calls(&shadow.text[step..]) {
            continue;
        }
        joins.append(&mut back);
        joins.append(&mut forward);
    }
    for (a, b, is_comment) in joins {
        // A commented-out step stays commented out, though its comment goes.
        if is_comment {
            let first = pipes.partition_point(|&p| p < a);
            commented.extend(pipes[first..].iter().take_while(|&&p| p < b));
        }
        shadow.blank(a, b);
    }
}

/// A step's `name[..]` holds arguments, written as code: turn its brackets into
/// parentheses, and its `.` into a name. `p` is the step's pipe.
fn step_brackets(doc: &mut Doc, p: usize) -> Result<(), String> {
    let (source, file) = (doc.source, doc.file);
    let shadow = &mut doc.shadow;
    let mut i = after_spaces(&shadow.text, p + 2);
    if shadow.text.get(i) == Some(&b'#') {
        i += 1;
    }
    let rest = &shadow.str()[i..];
    let name = i..i + rest.find(|c: char| !(is_id_continue(c) || c == '.')).unwrap_or(rest.len());
    let word = &shadow.str()[name.clone()];
    if KEYWORDS.contains(&word) {
        let message = format!("`{word}` cannot be a step");
        return fail(source, file, shadow.map[p], &message);
    }
    i = name.end;
    // The `)` of the group before, which a following `[..]` joins.
    let mut last: Option<usize> = None;
    while let Some(&open) = shadow.text.get(i).filter(|c| **c == b'[' || **c == b'(') {
        let want = if open == b'[' { "]" } else { ")" };
        let Some(end) = closer(shadow.str(), i + 1, want) else {
            let message = format!("unclosed `{}`", open as char);
            return fail(source, file, shadow.map[i], &message);
        };
        if open == b'[' {
            doc.brackets.insert(shadow.map[i], b'(');
            doc.brackets.insert(shadow.map[end], b')');
        }
        shadow.text[i] = b'(';
        shadow.text[end] = b')';
        // What is beside a `.` is judged with comments blanked.
        let mut bare = shadow.text[i..=end].to_vec();
        let code = parse_code(&shadow.str()[i + 1..end]);
        let mut all = Vec::new();
        leaves(&code, 1, &mut all);
        for (node, at) in all {
            if comment(node.kind()) {
                bare[at..at + node.len()].fill(b' ');
            }
        }
        for j in 1..bare.len() - 1 {
            if shadow.implied.contains(&(i + j)) {
                doc.dots.insert(i + j);
                continue;
            }
            // Not `..`, `.5`, or the `.` of a method.
            if bare[j] != b'.' || bare[j - 1] == b'.' || bare[j + 1] == b'.' || bare[j + 1].is_ascii_digit() {
                continue;
            }
            if expects_value(&bare[..j]) && !bare[j + 1].is_ascii_alphabetic() {
                shadow.text[i + j] = b'z';
                doc.dots.insert(i + j);
            }
        }
        if let (Some(close), b'[') = (last, open) {
            // `f(a)[b]` is `f(a, b)`.
            let mut k = close;
            while k > 0 && shadow.text[k - 1].is_ascii_whitespace() {
                k -= 1;
            }
            let comma = if matches!(shadow.text.get(k.wrapping_sub(1)), Some(b'(' | b',')) { b' ' } else { b',' };
            shadow.text[close] = comma;
            shadow.text[i] = b' ';
            doc.brackets.insert(shadow.map[close], comma);
            doc.brackets.insert(shadow.map[i], b' ');
        }
        last = Some(end);
        i = end + 1;
    }
    Ok(())
}

fn prepare<'a>(source: &'a str, file: Option<&'a str>) -> Result<(Doc<'a>, SyntaxNode), String> {
    let (shadow, pipes) = Shadow::new(source);
    let mut doc = Doc {
        source,
        file,
        shadow,
        live: Default::default(),
        hashed: Default::default(),
        dots: Default::default(),
        brackets: Default::default(),
        used: Default::default(),
        keep_lines: false,
        pipes: pipes.clone(),
    };
    let mut tree = parse(doc.shadow.str());
    // Where each pipe stands, as far as is known. A step not yet rewritten can
    // hide what follows it: a `"$"` in `#f[..]` reads as the start of math. So
    // go round until nothing more comes to light.
    let mut now = places(&tree, &pipes);
    let mut commented = HashSet::new();
    let mut broken = HashSet::new();
    let mut hashes: BTreeMap<usize, usize> = BTreeMap::new();
    let mut stepped = HashSet::new();
    let hidden = |place: Place| place == Place::Dead;
    loop {
        join(&mut doc.shadow, &tree, &pipes, &now, &mut commented, &mut broken);

        // In code the `#` before a step is optional: blank it where the pipe is
        // in code, and put it back if the pipe turns out to be in text.
        for (&p, &place) in pipes.iter().zip(&now) {
            if place == Place::Dead || commented.contains(&p) {
                continue;
            }
            let i = after_spaces(&doc.shadow.text, p + 2);
            if doc.shadow.text.get(i) == Some(&b'#') {
                hashes.insert(p, i);
            }
            if let (Place::Code, Some(&i)) = (place, hashes.get(&p)) {
                doc.shadow.text[i] = b' ';
            }
        }
        let mut seen = places(&parse(doc.shadow.str()), &pipes);
        for (&p, &i) in &hashes {
            if seen[pipes.binary_search(&p).expect("a pipe")] == Place::Text {
                doc.shadow.text[i] = b'#';
            }
        }

        let mut more = false;
        for (&p, &place) in pipes.iter().zip(&seen) {
            let step = place == Place::Code || (place == Place::Text && hashes.contains_key(&p));
            if step && !commented.contains(&p) && stepped.insert(p) {
                step_brackets(&mut doc, p)?;
                more = true;
            }
        }
        tree = parse(doc.shadow.str());
        seen = places(&tree, &pipes);
        // A pipe in code still has its `#` if it was only now found to be code.
        more |= hashes.iter().any(|(p, &i)| doc.shadow.text[i] == b'#' && seen[pipes.binary_search(p).expect("a pipe")] == Place::Code);
        more |= now.iter().zip(&seen).any(|(&a, &b)| hidden(a) && !hidden(b));
        for (known, &place) in now.iter_mut().zip(&seen) {
            if !hidden(place) || !hidden(*known) {
                *known = place;
            }
        }
        if !more {
            now = seen;
            break;
        }
    }

    for (&p, &place) in pipes.iter().zip(&now) {
        let is_hashed = hashes.contains_key(&p);
        match place {
            _ if commented.contains(&p) => continue,
            Place::Dead => continue,
            // In text a pipe is `|>` followed by `#`. Anything else is printed.
            Place::Text if !is_hashed => continue,
            Place::Text if broken.contains(&p) => return fail(source, file, doc.shadow.map[p], NO_TEXT_VALUE),
            Place::Code if broken.contains(&p) => return fail(source, file, doc.shadow.map[p], NO_VALUE),
            _ => {}
        }
        doc.live.insert(p);
        if is_hashed {
            doc.hashed.insert(p);
        }
    }
    Ok((doc, tree))
}

impl Doc<'_> {
    fn original(&self, from: usize, to: usize) -> Cow<'_, str> {
        let (from, to) = (self.shadow.map[from], self.shadow.map[to]);
        let mut changed = self.brackets.range(from..to).peekable();
        if changed.peek().is_none() {
            return Cow::Borrowed(&self.source[from..to]);
        }
        let mut bytes = self.source.as_bytes()[from..to].to_vec();
        for (&at, &byte) in changed {
            bytes[at - from] = byte;
        }
        // One ASCII byte for another.
        Cow::Owned(String::from_utf8(bytes).expect("UTF-8"))
    }

    fn fail<T>(&self, at: usize, message: &str) -> Result<T, String> {
        fail(self.source, self.file, self.shadow.map[at], message)
    }

    fn pipe(&self, node: &SyntaxNode, at: usize) -> bool {
        node.kind() == K::Or && self.live.contains(&at)
    }

    fn has_pipe(&self, node: &SyntaxNode, at: usize) -> bool {
        self.live.range(at..at + node.len()).next().is_some()
    }

    fn emit(&self, node: &SyntaxNode, at: usize, hole: Option<&Hole>) -> Result<String, String> {
        if node.kind() == K::Ident && self.dots.contains(&at) {
            let Some(hole) = hole else {
                return self.fail(at, "`.` is only for the step after `|>`");
            };
            hole.filled.set(true);
            // `10 * .` with `a + b` for the value.
            return Ok(if atomic(hole.value) { hole.value.to_string() } else { format!("({})", hole.value) });
        }
        // Nothing to change below: cut it out of the source.
        if !self.has_pipe(node, at) && (hole.is_none() || !self.has_dot(node, at)) {
            return Ok(self.original(at, at + node.len()).into_owned());
        }
        if node.children().len() == 0 {
            return Ok(self.original(at, at + node.len()).into_owned());
        }
        let children = kids(node, at);
        if node.kind() == K::Binary {
            if let Some(&(_, i)) = children.iter().find(|(c, i)| self.pipe(c, *i)) {
                let (value, step) = self.sides(&children, at)?;
                let value = self.value(value.0, value.1, hole)?;
                self.used.borrow_mut().insert(i);
                return self.step(step.0, step.1, &value);
            }
        }
        if node.kind() == K::Markup {
            return self.markup(&children, hole, false);
        }
        let mut out = String::new();
        for (child, i) in children {
            out += &self.emit(child, i, hole)?;
        }
        Ok(out)
    }

    fn has_dot(&self, node: &SyntaxNode, at: usize) -> bool {
        self.dots.range(at..at + node.len()).next().is_some()
    }

    /// The two sides of a pipe in code.
    #[allow(clippy::type_complexity)]
    fn sides<'n>(&self, children: &[(&'n SyntaxNode, usize)], at: usize) -> Result<((&'n SyntaxNode, usize), (&'n SyntaxNode, usize)), String> {
        let real: Vec<_> = children.iter().copied().filter(|(c, _)| !trivia(c.kind())).collect();
        match real[..] {
            [value, _, step] => Ok((value, step)),
            _ => self.fail(at, NO_VALUE),
        }
    }

    /// The left side of a pipe. `` `text` `` is a string.
    fn value(&self, node: &SyntaxNode, at: usize, hole: Option<&Hole>) -> Result<String, String> {
        // A ``` block has a language and layout of its own: it is passed as is.
        let block = |raw: &typst_syntax::ast::Raw| self.original(at, at + node.len()).starts_with("```") || raw.block();
        if node.cast::<typst_syntax::ast::Raw>().is_none_or(|raw| block(&raw)) {
            return self.emit(node, at, hole);
        }
        let written = parse(&self.original(at, at + node.len()));
        match written.children().find_map(|c| c.cast::<typst_syntax::ast::Raw>()) {
            Some(raw) => {
                let lines: Vec<String> = raw.lines().map(|l| l.get().to_string()).collect();
                Ok(quoted(&lines.join("\n")))
            }
            None => self.emit(node, at, hole),
        }
    }

    /// Put `value` into the step: its first call, or a bare name.
    fn step(&self, node: &SyntaxNode, at: usize, value: &str) -> Result<String, String> {
        let hole = Hole { value, filled: Default::default() };
        match node.kind() {
            K::Ident => Ok(format!("{}({value})", self.emit(node, at, None)?)),
            K::Parenthesized => Ok(format!("{}({value})", self.emit(node, at, None)?)),
            K::FieldAccess if !has_call(node) => Ok(format!("{}({value})", self.emit(node, at, None)?)),
            K::FieldAccess | K::Binary => {
                // `x |> f().len() == 2`: the step is the leftmost part.
                let children = kids(node, at);
                if let Some(&(_, i)) = children.iter().find(|(c, i)| self.pipe(c, *i)) {
                    // `x |> (f |> g)` and the like: the right side is its own chain.
                    let (left, right) = self.sides(&children, at)?;
                    let left = self.step(left.0, left.1, value)?;
                    self.used.borrow_mut().insert(i);
                    return self.step(right.0, right.1, &left);
                }
                let mut out = self.step(children[0].0, children[0].1, value)?;
                for &(child, i) in &children[1..] {
                    out += &self.emit(child, i, None)?;
                }
                Ok(out)
            }
            K::FuncCall => {
                let children = kids(node, at);
                let (callee, i) = children[0];
                if is_with(node) {
                    return Ok(format!("{}({value})", self.emit(node, at, None)?));
                }
                let plain = matches!(callee.kind(), K::Ident | K::Parenthesized)
                    || (callee.kind() == K::FieldAccess && !has_call(callee))
                    || is_with(callee);
                if !plain {
                    let mut rest = String::new();
                    for &(child, i) in &children[1..] {
                        rest += &self.emit(child, i, Some(&hole))?;
                    }
                    let first = if hole.filled.get() { self.emit(callee, i, None)? } else { self.step(callee, i, value)? };
                    return Ok(first + &rest);
                }
                let (args, a) = children[children.len() - 1];
                let mut list = Vec::new();
                for (arg, i) in parts(args, a) {
                    if matches!(arg.kind(), K::LeftParen | K::RightParen | K::Comma) {
                        continue;
                    }
                    list.push(self.emit(arg, i, Some(&hole))?);
                }
                if !hole.filled.get() {
                    list.insert(0, value.to_string());
                }
                Ok(format!("{}({})", self.emit(callee, i, None)?, list.join(", ")))
            }
            K::SetRule => self.fail(at, "`set` cannot be a step"),
            _ => self.fail(at, NOT_A_FUNCTION),
        }
    }

    /// In text, `a |> #f()` is a row of siblings.
    fn markup(&self, children: &[(&SyntaxNode, usize)], hole: Option<&Hole>, root: bool) -> Result<String, String> {
        // What has been written, with the kind of what it came from.
        let mut out: Vec<(String, K)> = Vec::new();
        // For each, where in the shadow it started.
        let mut starts: Vec<usize> = Vec::new();
        let pad = |from: usize, to: usize, new: &str| {
            let lost = newlines(&self.original(from, to)).saturating_sub(newlines(new));
            (root && self.keep_lines && lost > 0).then(|| {
                let lines = "\n".repeat(lost);
                // After `*` or `/`, the start of a comment would read as its end.
                if new.ends_with(['*', '/']) {
                    format!("#{{{lines}}}")
                } else {
                    format!("/*{lines}*/")
                }
            })
        };
        let mut j = 0;
        while j < children.len() {
            let (child, i) = children[j];
            let pipe = (child.kind() == K::Text && child.len() >= 2)
                .then(|| i + child.len() - 2)
                .filter(|p| self.live.contains(p));
            let Some(p) = pipe else {
                // `#context x |> #f()`: the step applies to the whole statement.
                let text = if child.kind() == K::Contextual && out.last().is_some_and(|last| last.1 == K::Hash) {
                    self.hoisted(child, i, hole)?
                } else {
                    self.emit(child, i, hole)?
                };
                let padding = pad(i, i + child.len(), &text);
                out.push((text, child.kind()));
                starts.push(i);
                if let Some(padding) = padding {
                    out.push((padding, K::BlockComment));
                    starts.push(i + child.len());
                }
                j += 1;
                continue;
            };
            // Words before the pipe in the same piece of text are not a value.
            let mut back = out.len();
            while back > 0 && (trivia(out[back - 1].1) || out[back - 1].1 == K::Semicolon) && out[back - 1].1 != K::Parbreak {
                back -= 1;
            }
            let is_value = p == i
                && back > 0
                && (out[back - 1].1 == K::Raw || (back > 1 && out[back - 2].1 == K::Hash));
            let mut k = j + 1;
            while k < children.len() && trivia(children[k].0.kind()) {
                k += 1;
            }
            if !is_value || k + 1 >= children.len() || children[k].0.kind() != K::Hash {
                // `a |> f() |> #g()`: the first step is only writing.
                let unused = self.pipes.iter().any(|&q| q < p && !self.live.contains(&q) && !self.original(q, p).contains('\n'));
                return self.fail(p, if unused { "every step in text needs a `#`, as in `|> #upper()`" } else { NO_TEXT_VALUE });
            }
            let (value, kind) = out[back - 1].clone();
            let (value, start) = if kind == K::Raw {
                let (raw, r) = children_at(children, j, K::Raw);
                let start = if back > 1 && out[back - 2].1 == K::Hash { back - 2 } else { back - 1 };
                (self.value(raw, r, hole)?, start)
            } else {
                (value, back - 2)
            };
            self.used.borrow_mut().insert(p);
            let (step, s) = children[k + 1];
            let call = self.step(step, s, &value)?;
            let from = starts[start];
            out.truncate(start);
            starts.truncate(start);
            out.push(("#".into(), K::Hash));
            starts.push(from);
            let end = s + step.len();
            let padding = pad(from, end, &call);
            out.push((call, K::FuncCall));
            starts.push(from);
            j = k + 2;
            // The call ends with `;`, so that the text after it stays text.
            if children.get(j).is_some_and(|c| c.0.kind() == K::Semicolon) {
                j += 1;
            }
            let chained = children[j..]
                .iter()
                .find(|c| !trivia(c.0.kind()))
                .is_some_and(|c| c.0.kind() == K::Text && c.0.len() == 2 && self.live.contains(&c.1));
            if !chained {
                out.push((";".into(), K::Semicolon));
                starts.push(end);
                if let Some(padding) = padding {
                    out.push((padding, K::BlockComment));
                    starts.push(end);
                }
            }
        }
        Ok(out.into_iter().map(|part| part.0).collect())
    }

    /// A `context` statement whose pipes were written `|> #step`: those steps
    /// go around it, not inside.
    fn hoisted(&self, node: &SyntaxNode, at: usize, hole: Option<&Hole>) -> Result<String, String> {
        let children = parts(node, at);
        let Some(&(body, b)) = children.last() else { return self.emit(node, at, hole) };
        let mut steps = Vec::new();
        let (mut body, mut b) = (body, b);
        while body.kind() == K::Binary {
            let inner = kids(body, b);
            let Some(&(_, i)) = inner.iter().find(|(c, i)| self.pipe(c, *i) && self.hashed.contains(i)) else { break };
            let (value, step) = self.sides(&inner, b)?;
            self.used.borrow_mut().insert(i);
            steps.push(step);
            (body, b) = value;
        }
        if steps.is_empty() {
            return self.emit(node, at, hole);
        }
        let mut out = format!("context {}", self.value(body, b, hole)?);
        for (step, s) in steps.into_iter().rev() {
            out = self.step(step, s, &out)?;
        }
        Ok(out)
    }
}

/// The nearest child of a kind before index `j`.
fn children_at<'n>(children: &[(&'n SyntaxNode, usize)], j: usize, kind: K) -> (&'n SyntaxNode, usize) {
    *children[..j].iter().rev().find(|c| c.0.kind() == kind).expect("a child of this kind")
}

/// Whether an expression keeps its meaning beside an operator.
fn atomic(value: &str) -> bool {
    let code = parse_code(value);
    let mut found = code.children().filter(|c| !trivia(c.kind()));
    let first = found.next().map(|c| c.kind());
    found.next().is_none()
        && !matches!(first, Some(K::Binary | K::Unary | K::Closure | K::Conditional | K::Contextual | K::ForLoop | K::WhileLoop))
}

fn newlines(text: &str) -> usize {
    text.matches('\n').count()
}

fn has_call(node: &SyntaxNode) -> bool {
    node.kind() == K::FuncCall || node.children().any(has_call)
}

/// `f.with(..)` is a function, not a step that takes the value.
fn is_with(node: &SyntaxNode) -> bool {
    node.kind() == K::FuncCall
        && node.children().next().is_some_and(|callee| {
            callee.kind() == K::FieldAccess && callee.children().last().is_some_and(|name| name.leaf_text() == "with")
        })
}

/// A Typst string literal.
pub fn quoted(text: &str) -> String {
    let mut out = String::from("\"");
    for c in text.chars() {
        match c {
            '\\' => out += "\\\\",
            '"' => out += "\\\"",
            '\n' => out += "\\n",
            '\r' => out += "\\r",
            '\t' => out += "\\t",
            c => out.push(c),
        }
    }
    out + "\""
}

/// The source with each pipe turned into a call.
/// With `keep_lines`, each top-level statement still starts on the line it did:
/// lines lost in joining a chain come back as an empty comment after it.
pub fn desugar(source: &str, file: Option<&str>, keep_lines: bool) -> Result<String, String> {
    if !source.contains("|>") {
        return Ok(source.to_string());
    }
    let (mut doc, tree) = prepare(source, file)?;
    doc.keep_lines = keep_lines;
    let out = if tree.kind() == K::Markup { doc.markup(&kids(&tree, 0), None, true)? } else { doc.emit(&tree, 0, None)? };
    let used = doc.used.borrow();
    if let Some(&p) = doc.live.iter().find(|p| !used.contains(p)) {
        let text = places(&parse(doc.shadow.str()), &[p])[0] == Place::Text;
        return doc.fail(p, if text { NO_TEXT_VALUE } else { NO_VALUE });
    }
    Ok(out)
}
