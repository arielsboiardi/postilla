#!/bin/sh
# Makes beamer.pdf (pdfLaTeX) and article.pdf (XeLaTeX) in apple/TestData from the
# sources here, with fixed dates so that making them again gives the same bytes.
set -e
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export SOURCE_DATE_EPOCH=1767225600 FORCE_SOURCE_DATE=1
cp "$here/beamer.tex" "$here/article.tex" "$work/"
cd "$work"
for run in 1 2; do pdflatex -interaction=batchmode beamer.tex >/dev/null; done
for run in 1 2; do xelatex -interaction=batchmode article.tex >/dev/null; done
cp beamer.pdf article.pdf "$here/.."
