#!/bin/sh

set -eux

LLVM_PATH=""

current_llvm_stable() {
  HOMEBREW_NO_AUTO_UPDATE="" brew info --json llvm |
    jq --exit-status --raw-output '.[0].versions.stable | split(".")[0]'
}

install_llvm() {
  llvm_formula="llvm@$1"

  HOMEBREW_NO_AUTO_UPDATE="" brew install "$llvm_formula"

  tmpfile="$(mktemp)"
  echo "$(brew --prefix "$llvm_formula")/bin" >>"$tmpfile"
  cat "$GITHUB_PATH" >>"$tmpfile"
  cat "$tmpfile" >"$GITHUB_PATH"
  rm -f -- "$tmpfile"
  PATH="$(brew --prefix "$llvm_formula")/bin:$PATH"
  export PATH

  LLVM_PATH="$(brew --prefix "$llvm_formula")"
}

sanity_check() {
  llvm_version="$(llvm-config --version)"
  if [ "$(echo "$llvm_version" | cut -d. -f1)" != "$1" ]; then
    echo "Expected LLVM major version $1, got $llvm_version" >&2
    exit 1
  fi
}

LLVM_VERSION="${LLVM_VERSION:-$(current_llvm_stable)}"
install_llvm "$LLVM_VERSION"
sanity_check "$LLVM_VERSION"

echo "LLVM $LLVM_VERSION has been installed to $LLVM_PATH"
echo "LLVM_PATH=$LLVM_PATH" >>"$GITHUB_ENV"
