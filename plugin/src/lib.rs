//! plumbing's plugin: everything that reads Typst source, on Typst's own parser.
//! Reading files and running documents is left to the Typst code.

mod pipes;
mod source;
mod tree;

#[cfg(target_arch = "wasm32")]
mod wasm {
    use wasm_minimal_protocol::*;
    initiate_protocol!();

    /// The source with each pipe turned into a call. The other functions
    /// read its result.
    #[wasm_func]
    fn desugar(source: &[u8], options: &[u8]) -> Result<Vec<u8>, String> {
        super::call(source, options, |text, o| super::pipes::desugar(text, o.file.as_deref(), o.keep_lines))
    }

    /// What the file refers to, and whether it uses `bold` or `italics`.
    #[wasm_func]
    fn scan(source: &[u8], options: &[u8]) -> Result<Vec<u8>, String> {
        super::call(source, options, |text, o| Ok(super::source::scan(text, o)))
    }

    /// A file that is ready to run, cut into pieces.
    #[wasm_func]
    fn split(source: &[u8], options: &[u8]) -> Result<Vec<u8>, String> {
        super::call(source, options, |text, _| Ok(super::source::split(text)))
    }

    /// The top-level names of a file, for `#import "it": *`.
    #[wasm_func]
    fn bindings(source: &[u8], options: &[u8]) -> Result<Vec<u8>, String> {
        super::call(source, options, |text, _| Ok(super::source::bindings(text)))
    }

    #[wasm_func]
    fn rewrite(source: &[u8], options: &[u8]) -> Result<Vec<u8>, String> {
        super::call(source, options, |text, o| Ok(super::source::apply(text, o)))
    }
}

use serde::{Deserialize, Serialize};

#[derive(Deserialize, Default)]
#[serde(default)]
pub struct Options {
    /// Named in error messages.
    pub file: Option<String>,
    /// Where the file is: with it, paths are resolved from here.
    pub folder: Option<String>,
    /// Write `bold` and `italics` as `strong` and `emph`.
    pub aliases: bool,
    /// Keep each top-level statement on its line.
    pub keep_lines: bool,
    /// Loaders that come in from other files under another name.
    pub loaders: std::collections::HashMap<String, String>,
    /// Names handed to the file from outside.
    pub bound: Vec<String>,
    /// What to put in place of each `include` or `import`, by its index in `scan`.
    pub links: Vec<Option<Link>>,
}

/// How to run an included or imported file that needs it.
#[derive(Deserialize)]
pub struct Link {
    pub target: String,
    #[serde(default)]
    pub lazy: bool,
    /// For an import: `(name in that file, name here)`.
    pub names: Option<Vec<(String, String)>>,
}

/// How deeply an expression may nest. Each `+`, method or `else if` of a long
/// one is a level, and past some 450 of them the plugin's stack runs out.
const MAX_DEPTH: usize = 400;

/// Refuse a source that would crash the plugin, naming the line.
fn depth_check(source: &str, file: Option<&str>) -> Result<(), String> {
    // With pipes read as the operator they are rewritten to.
    let source = source.replace("|>", "or");
    let tree = typst_syntax::parse(&source);
    // No recursion here: that is what this guards against.
    let mut stack = vec![(&tree, 0, 1)];
    while let Some((node, at, depth)) = stack.pop() {
        if depth > MAX_DEPTH {
            let line = source[..at].matches('\n').count() + 1;
            let name = file.map(|f| format!("{f}, ")).unwrap_or_default();
            let message = format!("plumbing: {name}line {line}: this expression is too long. Split it into smaller ones with `#let`");
            // Dropping so deep a tree would overflow too.
            std::mem::forget(tree);
            return Err(message);
        }
        stack.extend(tree::kids(node, at).into_iter().map(|(child, at)| (child, at, depth + 1)));
    }
    Ok(())
}

fn call<T: Serialize>(source: &[u8], options: &[u8], f: fn(&str, &Options) -> Result<T, String>) -> Result<Vec<u8>, String> {
    let text = std::str::from_utf8(source).map_err(|e| e.to_string())?;
    let options: Options = serde_json::from_slice(options).map_err(|e| e.to_string())?;
    let text = text.strip_prefix('\u{feff}').unwrap_or(text);
    depth_check(text, options.file.as_deref())?;
    let out = f(text, &options)?;
    serde_json::to_vec(&out).map_err(|e| e.to_string())
}
