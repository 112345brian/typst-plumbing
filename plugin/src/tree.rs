//! Small helpers over Typst's syntax tree.

use typst_syntax::{SyntaxKind as K, SyntaxNode};

/// Children with their byte offsets.
pub fn kids(node: &SyntaxNode, at: usize) -> Vec<(&SyntaxNode, usize)> {
    let mut next = at;
    node.children()
        .map(|child| {
            let here = next;
            next += child.len();
            (child, here)
        })
        .collect()
}

pub fn leaves<'a>(node: &'a SyntaxNode, at: usize, out: &mut Vec<(&'a SyntaxNode, usize)>) {
    if node.children().len() == 0 {
        out.push((node, at));
        return;
    }
    for (child, i) in kids(node, at) {
        leaves(child, i, out);
    }
}

pub fn trivia(kind: K) -> bool {
    matches!(kind, K::Space | K::Parbreak | K::LineComment | K::BlockComment)
}

pub fn comment(kind: K) -> bool {
    matches!(kind, K::LineComment | K::BlockComment)
}

/// The children that carry meaning.
pub fn parts(node: &SyntaxNode, at: usize) -> Vec<(&SyntaxNode, usize)> {
    kids(node, at).into_iter().filter(|(child, _)| !trivia(child.kind())).collect()
}
