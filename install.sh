#!/usr/bin/env bash
# Installs the database-architect skill into a project repo (or for your user account).
#
# Usage:
#   ./install.sh /path/to/repo
#   ./install.sh /path/to/repo --tools claude,agents,gemini --with-ci
#   ./install.sh --user
#
# --tools    where to copy the skill (default: claude,agents)
#              claude -> .claude/skills   (Claude Code; also read by Copilot and Cursor)
#              agents -> .agents/skills   (Codex, Cursor, Copilot, other Agent Skills tools)
#              github -> .github/skills   (Copilot)
#              cursor -> .cursor/skills   (Cursor)
#              gemini -> .gemini/skills   (Gemini CLI; also appends GEMINI.md)
# --with-ci  also copy the PR template and the GitHub Actions database review workflow
# --force    overwrite an existing Cursor rule / workflow / PR template
# --user     install for your user account (~/.claude/skills and ~/.agents/skills), no repo files
#
# Re-run to update. The copied skill folder is replaced each time: put project-specific rules in
# docs/db/PROJECT_DB_RULES.md, never in the copied skill.
set -euo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILL_NAME="database-architect"
SKILL_SRC="$KIT_DIR/skills/$SKILL_NAME"
REPO_FILES="$KIT_DIR/repo-files"
START_MARK='<!-- database-architect:start -->'
END_MARK='<!-- database-architect:end -->'

TARGET=""
TOOLS="claude,agents"
WITH_CI=0
FORCE=0
USER_MODE=0

while [ $# -gt 0 ]; do
  case "$1" in
    --tools)   TOOLS="${2:?--tools needs a value}"; shift 2 ;;
    --with-ci) WITH_CI=1; shift ;;
    --force)   FORCE=1; shift ;;
    --user)    USER_MODE=1; shift ;;
    -h|--help) sed -n '2,21p' "$0"; exit 0 ;;
    -*)        echo "Unknown option: $1" >&2; exit 1 ;;
    *)         TARGET="$1"; shift ;;
  esac
done

[ -f "$SKILL_SRC/SKILL.md" ] || { echo "Skill not found at $SKILL_SRC" >&2; exit 1; }

tool_dir() {
  case "$1" in
    agents) echo ".agents/skills" ;;
    claude) echo ".claude/skills" ;;
    github) echo ".github/skills" ;;
    cursor) echo ".cursor/skills" ;;
    gemini) echo ".gemini/skills" ;;
    *) return 1 ;;
  esac
}

copy_skill() {
  local dest_root="$1"
  mkdir -p "$dest_root"
  rm -rf "${dest_root:?}/$SKILL_NAME"
  cp -R "$SKILL_SRC" "$dest_root/$SKILL_NAME"
  echo "  skill    -> $dest_root/$SKILL_NAME"
}

render() {  # render <source file> <skill path>  -> stdout
  sed "s#{{SKILL_PATH}}#$2#g" "$1"
}

# Adds the marked section to a markdown file, or replaces it if it is already there.
set_marked_section() {
  local file="$1" block_file="$2"
  mkdir -p "$(dirname "$file")"
  if [ ! -f "$file" ]; then
    cp "$block_file" "$file"
    echo "  created  -> $file"
  elif grep -qF "$START_MARK" "$file"; then
    awk -v bf="$block_file" -v s="$START_MARK" -v e="$END_MARK" '
      BEGIN { while ((getline line < bf) > 0) block = block line "\n" }
      index($0, s) { printf "%s", block; skip = 1; next }
      index($0, e) { skip = 0; next }
      !skip { print }' "$file" > "$file.tmp" && mv "$file.tmp" "$file"
    echo "  updated  -> $file"
  else
    printf '\n\n' >> "$file"
    cat "$block_file" >> "$file"
    echo "  appended -> $file"
  fi
}

# Copies a template file unless it already exists (then warns, or overwrites with --force).
copy_repo_file() {
  local rel="$1" never_overwrite="${2:-0}"
  local src="$REPO_FILES/$rel" dest="$REPO_ROOT/$rel"
  if [ -e "$dest" ]; then
    if [ "$never_overwrite" = 1 ]; then echo "  kept     -> $rel (already exists)"; return 0; fi
    if [ "$FORCE" = 0 ]; then
      echo "  WARNING: kept existing $rel - compare with repo-files/$rel, or re-run with --force" >&2
      return 0
    fi
  fi
  mkdir -p "$(dirname "$dest")"
  render "$src" "$SKILL_PATH" > "$dest"
  echo "  file     -> $dest"
}

# ---------- user-level install ----------
if [ "$USER_MODE" = 1 ]; then
  echo "Installing $SKILL_NAME for user $(id -un 2>/dev/null || echo "$USER")"
  copy_skill "$HOME/.claude/skills"
  copy_skill "$HOME/.agents/skills"
  echo "Done. Repo files (pointers, PROJECT_DB_RULES.md) are not added in --user mode."
  exit 0
fi

# ---------- repo install ----------
[ -n "$TARGET" ] || { echo "Give the path to the project repo, or --user." >&2; exit 1; }
[ -d "$TARGET" ] || { echo "Target folder not found: $TARGET" >&2; exit 1; }
REPO_ROOT="$(cd "$TARGET" && pwd)"

IFS=',' read -r -a TOOL_LIST <<< "$TOOLS"
for t in "${TOOL_LIST[@]}"; do
  tool_dir "$t" > /dev/null || { echo "Unknown tool: $t (use agents, claude, github, cursor, gemini)" >&2; exit 1; }
done
has_tool() { local t; for t in "${TOOL_LIST[@]}"; do [ "$t" = "$1" ] && return 0; done; return 1; }

echo "Installing $SKILL_NAME into $REPO_ROOT"

# 1. Skill copies (the first one in this order is the path written into pointer files)
SKILL_PATH=""
for key in agents claude github cursor gemini; do
  if has_tool "$key"; then
    dir="$(tool_dir "$key")"
    copy_skill "$REPO_ROOT/$dir"
    [ -n "$SKILL_PATH" ] || SKILL_PATH="$dir/$SKILL_NAME"
  fi
done

# 2. Pointer sections for tools that read instruction files
TMP_BLOCK="$(mktemp)"
trap 'rm -f "$TMP_BLOCK"' EXIT
render "$REPO_FILES/pointer-section.md" "$SKILL_PATH" > "$TMP_BLOCK"
set_marked_section "$REPO_ROOT/AGENTS.md" "$TMP_BLOCK"
set_marked_section "$REPO_ROOT/CLAUDE.md" "$TMP_BLOCK"
set_marked_section "$REPO_ROOT/.github/copilot-instructions.md" "$TMP_BLOCK"
if has_tool gemini; then set_marked_section "$REPO_ROOT/GEMINI.md" "$TMP_BLOCK"; fi

# 3. Cursor rule and project overrides file
copy_repo_file ".cursor/rules/database.mdc"
copy_repo_file "docs/db/PROJECT_DB_RULES.md" 1

# 4. Optional CI
if [ "$WITH_CI" = 1 ]; then
  copy_repo_file ".github/pull_request_template.md"
  copy_repo_file ".github/workflows/db-review.yml"
fi

echo
echo "Next steps:"
echo "  1. Fill in docs/db/PROJECT_DB_RULES.md (engine, tenant key, projects, overrides)."
[ "$WITH_CI" = 1 ] && echo "  2. In .github/workflows/db-review.yml set DATA_PROJECT, STARTUP_PROJECT, .NET version, and the ANTHROPIC_API_KEY secret."
echo '  Then commit. Ask your AI tool: "analyze our database" or "design the tables for <feature>".'
