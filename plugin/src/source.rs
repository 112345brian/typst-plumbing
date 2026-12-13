//! What plumbing changes in plain Typst, so that a file still works when it is
//! run with `eval`: its paths, its `include`s and `import`s, and the names
//! `bold` and `italics`.

use std::collections::{HashMap, HashSet};

use serde::Serialize;
use typst_syntax::ast::{self, AstNode};
use typst_syntax::{parse, SyntaxKind as K, SyntaxNode};

use crate::pipes::quoted;
use crate::tree::{kids, leaves, parts};
use crate::Options;

const MODULES: [&str; 7] = ["calc", "math", "sym", "emoji", "std", "pdf", "html"];
const LOADERS: [&str; 11] = ["image", "read", "csv", "json", "yaml", "toml", "xml", "cbor", "bibliography", "plugin", "path"];
/// Named arguments that can name a file.
const FILE_ARGUMENTS: [(&str, &str); 4] = [("bibliography", "style"), ("cite", "style"), ("raw", "theme"), ("raw", "syntaxes")];
const FILE_TYPES: [&str; 4] = [".csl", ".tmTheme", ".tmtheme", ".sublime-syntax"];
const ALIASES: [(&str, &str); 2] = [("bold", "strong"), ("italics", "emph")];

/// An `include` or `import` of a local `.typ` file.
#[derive(Serialize)]
pub struct Found {
    pub kind: &'static str,
    pub path: String,
    pub alias: Option<String>,
    /// `"*"`, or the `(name there, name here)` pairs.
    pub items: Option<serde_json::Value>,
    /// Inside `#{ }` or other code, where an import cannot be replaced.
    pub nested: bool,
    /// An include in a function, `if` or loop: it may never run.
    pub lazy: bool,
}

#[derive(Serialize)]
pub struct Scan {
    /// Whether it uses `bold` or `italics` without defining them.
    pub aliased: bool,
    pub links: Vec<Found>,
    /// Where all the names are taken from, at the top level.
    pub stars: Vec<String>,
}

#[derive(Serialize)]
pub struct Bindings {
    pub names: Vec<String>,
    /// Files whose names are all imported at the top level.
    pub stars: Vec<String>,
    /// Some names come in that cannot be told from the source.
    pub unknown: bool,
    /// Loaders under another name: the name, and the loader it is.
    pub loaders: HashMap<String, String>,
}

struct Walk<'a> {
    options: &'a Options,
    /// The names the file has taken for itself, one set for each block.
    scopes: Vec<HashSet<String>>,
    /// `(from, to, new text)`, in order.
    edits: Vec<(usize, usize, String)>,
    links: Vec<Found>,
    stars: Vec<String>,
    /// Names came in that cannot be told from the source.
    unknown: bool,
    aliased: bool,
    /// Modules imported under a name: the name, and the file or package.
    modules: HashMap<String, String>,
    /// Loaders under another name, as in `#let img = image.with(..)`.
    loaders: HashMap<String, String>,
    /// How many functions, `if`s and loops this is inside.
    deferred: usize,
    /// How many `{ }` this is inside.
    code: usize,
}

impl<'a> Walk<'a> {
    fn new(options: &'a Options) -> Self {
        let bound = options.bound.iter().cloned().collect();
        Walk { options, scopes: vec![bound], edits: Vec::new(), links: Vec::new(), stars: Vec::new(), unknown: false, aliased: false, modules: HashMap::new(), loaders: options.loaders.clone(), deferred: 0, code: 0 }
    }

    fn own(&self, name: &str) -> bool {
        self.scopes.iter().any(|scope| scope.contains(name))
    }

    fn bind(&mut self, name: &str) {
        self.scopes.last_mut().expect("a scope").insert(name.to_string());
    }

    fn bind_all<'n>(&mut self, idents: impl IntoIterator<Item = ast::Ident<'n>>) {
        for ident in idents {
            self.bind(ident.as_str());
        }
    }

    fn replace(&mut self, at: usize, len: usize, text: impl Into<String>) {
        self.edits.push((at, at + len, text.into()));
    }

    fn walk(&mut self, node: &SyntaxNode, at: usize) {
        let later = matches!(node.kind(), K::Closure | K::Conditional | K::ForLoop | K::WhileLoop);
        self.deferred += usize::from(later);
        self.visit(node, at);
        self.deferred -= usize::from(later);
    }

    fn visit(&mut self, node: &SyntaxNode, at: usize) {
        match node.kind() {
            K::Ident => {
                if let Some((_, real)) = ALIASES.iter().find(|(alias, _)| node.leaf_text() == *alias) {
                    if !self.own(node.leaf_text()) {
                        self.aliased = true;
                        if self.options.aliases {
                            self.replace(at, node.len(), *real);
                        }
                    }
                }
            }
            K::CodeBlock | K::ContentBlock => {
                self.scopes.push(HashSet::new());
                self.code += usize::from(node.kind() == K::CodeBlock);
                self.children(node, at);
                self.code -= usize::from(node.kind() == K::CodeBlock);
                self.scopes.pop();
            }
            K::LetBinding => self.binding(node, at),
            K::Closure => self.closure(node, at),
            K::ForLoop => {
                self.scopes.push(HashSet::new());
                if let Some(loop_) = node.cast::<ast::ForLoop>() {
                    self.bind_all(loop_.pattern().bindings());
                }
                // The pattern comes first: its names are bindings, not uses.
                for (child, i) in parts(node, at).into_iter().skip_while(|c| c.0.kind() != K::In).skip(1) {
                    self.walk(child, i);
                }
                self.scopes.pop();
            }
            K::FieldAccess => {
                // The field's name is not a use of anything.
                if let Some(&(target, i)) = parts(node, at).first() {
                    self.walk(target, i);
                }
            }
            K::Named => {
                if let Some(&(value, i)) = parts(node, at).last() {
                    self.walk(value, i);
                }
            }
            K::FuncCall => {
                let children = kids(node, at);
                let (callee, _) = children[0];
                let (args, a) = children[children.len() - 1];
                // `read.with("file")` names a file as `read` does.
                let callee = match callee.cast::<ast::Expr>() {
                    Some(ast::Expr::FieldAccess(access)) if access.field().as_str() == "with" => kids(callee, 0)[0].0,
                    _ => callee,
                };
                if let Some(name) = self.builtin(callee) {
                    self.paths(&name, args, a);
                }
                self.children(node, at);
            }
            K::SetRule => {
                let found = parts(node, at);
                let target = found.iter().position(|(c, _)| c.kind() == K::Args);
                if let Some(k) = target.filter(|k| *k > 0) {
                    if let Some(name) = self.builtin(found[k - 1].0) {
                        self.paths(&name, found[k].0, found[k].1);
                    }
                }
                self.children(node, at);
            }
            K::ModuleInclude => self.include(node, at),
            K::ModuleImport => self.import(node, at),
            _ => self.children(node, at),
        }
    }

    fn children(&mut self, node: &SyntaxNode, at: usize) {
        for (child, i) in kids(node, at) {
            self.walk(child, i);
        }
    }

    /// The name of Typst's own function that `callee` is.
    fn builtin(&self, callee: &SyntaxNode) -> Option<String> {
        match callee.cast::<ast::Expr>()? {
            ast::Expr::Ident(name) if self.loaders.contains_key(name.as_str()) => self.loaders.get(name.as_str()).cloned(),
            ast::Expr::Ident(name) if !self.own(name.as_str()) => Some(name.as_str().to_string()),
            ast::Expr::FieldAccess(access) => match access.target() {
                ast::Expr::Ident(std) if std.as_str() == "std" => Some(access.field().as_str().to_string()),
                _ => None,
            },
            _ => None,
        }
    }

    fn binding(&mut self, node: &SyntaxNode, at: usize) {
        let Some(binding) = node.cast::<ast::LetBinding>() else { return self.children(node, at) };
        let names: Vec<String> = binding.kind().bindings().iter().map(|i| i.as_str().to_string()).collect();
        // `#let image = image.with(..)` is still Typst's `image`, only styled.
        let styled = names.len() == 1
            && binding.init().is_some_and(|init| match init {
                ast::Expr::FuncCall(call) => match call.callee() {
                    ast::Expr::FieldAccess(access) if access.field().as_str() == "with" => match access.target() {
                        ast::Expr::Ident(of) => of.as_str() == names[0],
                        ast::Expr::FieldAccess(inner) => inner.field().as_str() == names[0],
                        _ => false,
                    },
                    _ => false,
                },
                _ => false,
            });
        let children = parts(node, at);
        let after_eq = children.iter().position(|(c, _)| c.kind() == K::Eq);
        if let Some(k) = after_eq {
            for &(child, i) in &children[k + 1..] {
                self.walk(child, i);
            }
        } else if let Some(&(child, i)) = children.iter().find(|(c, _)| c.kind() == K::Closure) {
            self.walk(child, i);
        }
        let loader = match binding.init() {
            Some(ast::Expr::FuncCall(call)) => match call.callee() {
                ast::Expr::FieldAccess(access) if access.field().as_str() == "with" => match access.target() {
                    ast::Expr::Ident(of) if LOADERS.contains(&of.as_str()) && !self.own(of.as_str()) => Some(of.as_str().to_string()),
                    _ => None,
                },
                _ => None,
            },
            _ => None,
        };
        for name in &names {
            match &loader {
                Some(of) if of != name => self.loaders.insert(name.clone(), of.clone()),
                _ => self.loaders.remove(name),
            };
        }
        // `bold.with(..)` is a restyle of one's own, not Typst's loader.
        if !styled || ALIASES.iter().any(|(alias, _)| names[0] == *alias) {
            for name in &names {
                self.bind(name);
            }
        }
    }

    fn closure(&mut self, node: &SyntaxNode, at: usize) {
        let Some(closure) = node.cast::<ast::Closure>() else { return self.children(node, at) };
        // A function can call itself, so its name counts at once.
        if let Some(name) = closure.name() {
            self.bind(name.as_str());
        }
        let mut inner = HashSet::new();
        for param in closure.params().children() {
            match param {
                ast::Param::Pos(pattern) => inner.extend(pattern.bindings().iter().map(|i| i.as_str().to_string())),
                ast::Param::Named(named) => {
                    inner.insert(named.name().as_str().to_string());
                }
                ast::Param::Spread(spread) => inner.extend(spread.sink_ident().map(|i| i.as_str().to_string())),
            }
        }
        // Defaults are read outside the function; then its body, inside it.
        let children = parts(node, at);
        if let Some(&(params, p)) = children.iter().find(|(c, _)| c.kind() == K::Params) {
            for (param, i) in parts(params, p) {
                if param.kind() == K::Named {
                    self.walk(param, i);
                }
            }
        }
        if let Some(&(body, b)) = children.last() {
            self.scopes.push(inner);
            self.walk(body, b);
            self.scopes.pop();
        }
    }

    /// Resolve the arguments of a call to `name` that name one of the files.
    fn paths(&mut self, name: &str, args: &SyntaxNode, at: usize) {
        if self.options.folder.is_none() {
            return;
        }
        // A loader's file is its first argument that has no name.
        let mut first = LOADERS.contains(&name);
        for (arg, i) in parts(args, at) {
            if matches!(arg.kind(), K::LeftParen | K::RightParen | K::Comma | K::ContentBlock | K::Spread) {
                continue;
            }
            if let Some(named) = arg.cast::<ast::Named>() {
                let wanted = FILE_ARGUMENTS.contains(&(name, named.name().as_str()));
                if let Some(&(value, v)) = parts(arg, i).last() {
                    let is_file = value.cast::<ast::Str>().is_some_and(|s| FILE_TYPES.iter().any(|t| s.get().ends_with(t)));
                    if wanted && is_file {
                        self.path(value, v);
                    }
                }
            } else if first {
                first = false;
                self.path(arg, i);
            }
        }
    }

    /// Make a path of an argument that is a string, or starts with one.
    fn path(&mut self, node: &SyntaxNode, at: usize) {
        let Some(folder) = self.options.folder.as_deref() else { return };
        let mut start = (node, at);
        while start.0.kind() == K::Binary {
            start = kids(start.0, start.1)[0];
        }
        let (string, i) = start;
        let Some(value) = string.cast::<ast::Str>().map(|s| s.get()) else {
            // Held in a variable or put together: seen to while running.
            let folder = quoted(folder);
            self.replace(at, 0, format!("_pipe_path({folder}, "));
            self.replace(at + node.len(), 0, ")");
            return;
        };
        if value.starts_with('@') || value.is_empty() {
            return;
        }
        self.replace(at, 0, "_file(");
        if !value.starts_with('/') {
            let folder = quoted(folder);
            let inside = folder.trim_matches('"').trim_end_matches('/');
            self.replace(i + 1, 0, format!("{inside}/"));
        }
        self.replace(at + node.len(), 0, ")");
    }

    /// Where the module that `source` names comes from: `calc`, a file or
    /// package imported under a name, or `..#sub` for a module inside one.
    fn module(&self, source: &SyntaxNode) -> Option<String> {
        match source.cast::<ast::Expr>()? {
            ast::Expr::Ident(name) => match self.modules.get(name.as_str()) {
                Some(from) => Some(from.clone()),
                None => MODULES.contains(&name.as_str()).then(|| name.as_str().to_string()),
            },
            ast::Expr::FieldAccess(access) => {
                let from = self.module(access.to_untyped().children().next()?)?;
                (!from.ends_with(".typ")).then(|| format!("{from}#{}", access.field().as_str()))
            }
            _ => None,
        }
    }

    /// `("a.typ")` is `"a.typ"`.
    fn unparen(mut node: &SyntaxNode, mut at: usize) -> (&SyntaxNode, usize) {
        while node.kind() == K::Parenthesized {
            let Some(&inner) = parts(node, at).iter().find(|c| !matches!(c.0.kind(), K::LeftParen | K::RightParen)) else { break };
            (node, at) = inner;
        }
        (node, at)
    }

    /// Leave a source that is not a string to `eval`, but count a path it puts
    /// together from the file's folder, not from the package's.
    fn computed(&mut self, node: &SyntaxNode, at: usize) {
        if let Some(folder) = self.options.folder.as_deref().filter(|_| matches!(node.kind(), K::Binary | K::FuncCall)) {
            let folder = quoted(folder);
            self.replace(at, 0, format!("_pipe_path({folder}, "));
            self.walk(node, at);
            self.replace(at + node.len(), 0, ")");
        } else {
            self.walk(node, at);
        }
    }

    /// The local `.typ` file that a source string names.
    fn local(node: &SyntaxNode) -> Option<String> {
        let path = node.cast::<ast::Str>()?.get();
        (!path.starts_with('@') && path.ends_with(".typ")).then(|| path.to_string())
    }

    fn include(&mut self, node: &SyntaxNode, at: usize) {
        let found = parts(node, at);
        let Some(&(written, w)) = found.iter().find(|(c, _)| c.kind() != K::Include) else { return };
        let (source, i) = Self::unparen(written, w);
        if let Some(path) = Self::local(source) {
            let index = self.links.len();
            let lazy = self.deferred > 0;
            self.links.push(Found { kind: "include", path, alias: None, items: None, nested: false, lazy });
            if let Some(Some(link)) = self.options.links.get(index) {
                let helper = if lazy { "_pipe_maybe" } else { "_pipe_include" };
                let code = format!("{helper}({})", quoted(&link.target));
                return self.replace(at, node.len(), code + &padding(node));
            }
        }
        if source.kind() == K::Str {
            self.path(source, i);
        } else {
            self.computed(source, i);
        }
    }

    fn import(&mut self, node: &SyntaxNode, at: usize) {
        let Some(import) = node.cast::<ast::ModuleImport>() else { return self.children(node, at) };
        let found = parts(node, at);
        let Some(&(written, w)) = found.iter().find(|(c, _)| c.kind() != K::Import) else { return };
        let (source, i) = Self::unparen(written, w);
        let alias = import.new_name().map(|n| n.as_str().to_string());
        let (items, names): (Option<serde_json::Value>, Vec<String>) = match import.imports() {
            None => (None, Vec::new()),
            Some(ast::Imports::Wildcard) => (Some("*".into()), Vec::new()),
            Some(ast::Imports::Items(list)) => {
                let pairs: Vec<(String, String)> = list
                    .iter()
                    .map(|item| {
                        let there: Vec<&str> = item.path().iter().map(|part| part.as_str()).collect();
                        (there.join("."), item.bound_name().as_str().to_string())
                    })
                    .collect();
                let bound = pairs.iter().map(|p| p.1.clone()).collect();
                (Some(serde_json::json!(pairs)), bound)
            }
        };
        let path = Self::local(source);
        let bare = alias.is_none() && items.is_none();
        let mut replaced = false;
        if let Some(path) = &path {
            let index = self.links.len();
            let nested = self.code > 0;
            self.links.push(Found { kind: "import", path: path.clone(), alias: alias.clone(), items: items.clone(), nested, lazy: false });
            if let Some(Some(link)) = self.options.links.get(index) {
                let pairs = link.names.clone().unwrap_or_default();
                let here: String = pairs.iter().map(|p| format!("{}, ", p.1)).collect();
                let there: String = pairs.iter().map(|p| format!("{}, ", quoted(&p.0))).collect();
                let code = format!("let ({here}) = _pipe_import({}, ({there}))", quoted(&link.target));
                self.replace(at, node.len(), code + &padding(node));
                for (_, name) in &pairs {
                    self.bind(name);
                }
                replaced = true;
            }
        }
        if items == Some("*".into()) && self.scopes.len() == 1 {
            // A path already resolved is `_file("..")`.
            let resolved = source.cast::<ast::FuncCall>().and_then(|call| match (call.callee(), call.args().items().next()) {
                (ast::Expr::Ident(f), Some(ast::Arg::Pos(ast::Expr::Str(s)))) if f.as_str() == "_file" => Some(s.get().to_string()),
                _ => None,
            });
            // A file, a package, or a module.
            let package = source.cast::<ast::Str>().map(|s| s.get().to_string()).filter(|s| s.starts_with('@'));
            let module = self.module(source);
            match path.clone().or(package).or(module).or(resolved) {
                Some(from) => self.stars.push(from),
                None => self.unknown = true,
            }
        }
        for name in names.iter().chain(alias.iter()) {
            self.bind(name);
        }
        if let Some(alias) = &alias {
            let from = source.cast::<ast::Str>().map(|s| s.get().to_string()).or_else(|| self.module(source));
            if let Some(from) = from {
                self.modules.insert(alias.clone(), from);
            }
        }
        // `import "a/b.typ"` binds `b`.
        let module = source.cast::<ast::Str>().filter(|_| bare).and_then(|s| {
            let text = s.get();
            let last = text.rsplit('/').next()?.split(':').next()?;
            Some((last.trim_end_matches(".typ").to_string(), !text.starts_with('@')))
        });
        if let Some((name, _)) = &module {
            self.bind(name);
            if let Some(from) = source.cast::<ast::Str>() {
                self.modules.insert(name.clone(), from.get().to_string());
            }
        }
        if replaced {
            return;
        }
        if source.kind() == K::Str {
            self.path(source, i);
            // A path value needs to be told the module's name.
            if let Some((name, true)) = module {
                if self.options.folder.is_some() {
                    self.replace(w + written.len(), 0, format!(" as {name}"));
                }
            }
        } else {
            self.computed(source, i);
        }
    }
}

fn walked<'a>(source: &str, options: &'a Options) -> Walk<'a> {
    let tree = parse(source);
    let mut walk = Walk::new(options);
    walk.walk(&tree, 0);
    walk
}

pub fn scan(source: &str, options: &Options) -> Scan {
    let walk = walked(source, options);
    Scan { aliased: walk.aliased, links: walk.links, stars: walk.stars }
}

pub fn bindings(source: &str) -> Bindings {
    let options = Options::default();
    let walk = walked(source, &options);
    let mut names: Vec<String> = walk.scopes[0].iter().filter(|n| *n != "_").cloned().collect();
    names.sort();
    Bindings { names, stars: walk.stars, unknown: walk.unknown, loaders: walk.loaders }
}

/// The source with its paths, links and aliases changed.
pub fn apply(source: &str, options: &Options) -> String {
    let mut walk = walked(source, options);
    walk.edits.sort_by_key(|e| (e.0, e.1));
    let mut out = String::with_capacity(source.len());
    let mut done = 0;
    for (from, to, text) in walk.edits {
        if from < done {
            continue;
        }
        out += &source[done..from];
        out += &text;
        done = to;
    }
    out + &source[done..]
}

/// Text to keep the lines of what `node` held after it is replaced.
fn padding(node: &SyntaxNode) -> String {
    match node.full_text().matches('\n').count() {
        0 => String::new(),
        lost => format!("/*{}*/", "\n".repeat(lost)),
    }
}

/// A part of a file that is run by itself, so that an error in it can be told
/// apart from one elsewhere.
#[derive(Serialize)]
pub struct Piece {
    /// The line it starts on.
    pub line: usize,
    pub code: String,
    /// What it defines or changes, for the pieces after it.
    pub names: Vec<String>,
    /// Files and modules it takes all the names of.
    pub stars: Vec<String>,
    /// Whether what follows has to run inside it: after a `set` or `show` rule.
    pub rules: bool,
}

#[derive(Serialize)]
pub struct Split {
    pub pieces: Vec<Piece>,
    /// Run the file in one go: it cannot be split safely.
    pub whole: bool,
}

const MAX_NESTED_RULES: usize = 100;

/// The names that `node` assigns to, or calls a changing method on.
fn changed(node: &SyntaxNode, out: &mut Vec<String>) {
    let target = if let Some(binary) = node.cast::<ast::Binary>() {
        use ast::BinOp::*;
        matches!(binary.op(), Assign | AddAssign | SubAssign | MulAssign | DivAssign).then(|| binary.lhs())
    } else if let Some(call) = node.cast::<ast::FuncCall>() {
        match call.callee() {
            ast::Expr::FieldAccess(access) if ["push", "pop", "insert", "remove"].contains(&access.field().as_str()) => Some(access.target()),
            _ => None,
        }
    } else {
        None
    };
    // `a.b.at(0) = 1` changes `a`.
    let mut target = target;
    while let Some(expr) = target {
        target = match expr {
            ast::Expr::Ident(name) => {
                out.push(name.as_str().to_string());
                None
            }
            ast::Expr::FieldAccess(access) => Some(access.target()),
            ast::Expr::FuncCall(call) => Some(call.callee()),
            ast::Expr::Parenthesized(inner) => Some(inner.expr()),
            _ => None,
        };
    }
    // `(a, b) = ..`: every name on the left.
    if node.kind() == K::DestructAssignment {
        if let Some(pattern) = node.children().find(|c| !matches!(c.kind(), K::Space)) {
            let mut all = Vec::new();
            leaves(pattern, 0, &mut all);
            out.extend(all.iter().filter(|(n, _)| n.kind() == K::Ident).map(|(n, _)| n.leaf_text().to_string()));
        }
    }
    for child in node.children() {
        changed(child, out);
    }
}

pub fn split(source: &str) -> Split {
    let tree = parse(source);
    let line = |at: usize| source[..at].matches('\n').count() + 1;
    // A syntax error is reported where it is found.
    if !tree.errors_and_warnings().0.is_empty() {
        let mut all = Vec::new();
        leaves(&tree, 0, &mut all);
        let at = all.iter().find(|(n, _)| n.kind() == K::Error).map_or(0, |(_, i)| *i);
        let piece = Piece { line: line(at), code: source.to_string(), names: Vec::new(), stars: Vec::new(), rules: false };
        return Split { pieces: vec![piece], whole: false };
    }
    let children = kids(&tree, 0);
    // A new piece starts on a new line that runs code, or after a blank line.
    // Each as (child, offset).
    let mut starts = vec![(0, 0)];
    let mut fresh = false;
    let mut blank = false;
    for (k, (child, i)) in children.iter().enumerate() {
        if matches!(child.kind(), K::Space | K::Parbreak) {
            fresh |= child.kind() == K::Parbreak || child.full_text().contains('\n');
            blank |= child.kind() == K::Parbreak;
            continue;
        }
        if fresh && k > 0 && !matches!(child.kind(), K::Label | K::Semicolon | K::LineComment | K::BlockComment) {
            let code = children[k..]
                .iter()
                .take_while(|(c, _)| !(matches!(c.kind(), K::Space | K::Parbreak) && c.full_text().contains('\n')))
                .any(|(c, _)| matches!(c.kind(), K::Hash | K::Equation));
            if code || blank {
                starts.push((k, *i));
            }
        }
        fresh = false;
        blank = false;
    }
    starts.dedup_by_key(|s| s.1);
    // What follows a rule runs inside it, and Typst's stack has room for only so
    // many levels: past them, the rest of the file is one piece.
    let mut rules = 0;
    if let Some(last) = starts.iter().enumerate().position(|(n, &(first, _))| {
        let to = starts.get(n + 1).map_or(children.len(), |s| s.0);
        rules += usize::from(children[first..to].iter().any(|(c, _)| matches!(c.kind(), K::SetRule | K::ShowRule)));
        rules > MAX_NESTED_RULES
    }) {
        starts.truncate(last + 1);
    }
    // Counted along the way: counting from the top each time is too slow.
    let (mut at_line, mut counted) = (1, 0);
    let options = Options::default();
    let mut whole = false;
    // Top-level names so far: a change to any other name is to a local one.
    let mut defined = std::collections::HashSet::new();
    let mut modules = HashMap::new();
    let pieces = starts
        .iter()
        .enumerate()
        .map(|(n, &(first, from))| {
            let (last, to) = starts.get(n + 1).copied().unwrap_or((children.len(), source.len()));
            at_line += source[counted..from].matches('\n').count();
            counted = from;
            let mut walk = Walk::new(&options);
            walk.modules = modules.clone();
            let mut names = Vec::new();
            let mut assigned = Vec::new();
            let mut rules = false;
            for &(child, i) in &children[first..last] {
                walk.walk(child, i);
                changed(child, &mut assigned);
                rules |= matches!(child.kind(), K::SetRule | K::ShowRule);
                whole |= matches!(child.kind(), K::FuncReturn | K::LoopBreak | K::LoopContinue);
            }
            modules = std::mem::take(&mut walk.modules);
            names.extend(walk.scopes[0].iter().cloned());
            defined.extend(names.iter().cloned());
            names.extend(assigned.into_iter().filter(|name| defined.contains(name)));
            names.retain(|name| name != "_");
            names.sort();
            names.dedup();
            whole |= walk.unknown;
            Piece { line: at_line, code: source[from..to].to_string(), names, stars: walk.stars, rules }
        })
        .collect();
    Split { pieces, whole }
}
