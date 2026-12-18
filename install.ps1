<#
.SYNOPSIS
  Installs the database-architect skill into a project repo (or for your user account).

.EXAMPLE
  .\install.ps1 -Target C:\src\MyShop
  .\install.ps1 -Target C:\src\MyHotel -Tools claude,agents,gemini -WithCI
  .\install.ps1 -User

.NOTES
  -Tools   where to copy the skill (default: claude,agents)
             claude -> .claude/skills   (Claude Code; also read by Copilot and Cursor)
             agents -> .agents/skills   (Codex, Cursor, Copilot, other Agent Skills tools)
             github -> .github/skills   (Copilot)
             cursor -> .cursor/skills   (Cursor)
             gemini -> .gemini/skills   (Gemini CLI; also appends GEMINI.md)
  -WithCI  also copy the PR template and the GitHub Actions database review workflow
  -Force   overwrite an existing Cursor rule / workflow / PR template
  -User    install for your user account (~/.claude/skills and ~/.agents/skills), no repo files

  Re-run to update. The copied skill folder is replaced each time: put project-specific
  rules in docs/db/PROJECT_DB_RULES.md, never in the copied skill.
#>
[CmdletBinding()]
param(
    [string]$Target,
    [string[]]$Tools = @('claude', 'agents'),
    [switch]$WithCI,
    [switch]$Force,
    [switch]$User
)

$ErrorActionPreference = 'Stop'
$KitDir    = $PSScriptRoot
$SkillName = 'database-architect'
$SkillSrc  = Join-Path $KitDir "skills\$SkillName"
$RepoFiles = Join-Path $KitDir 'repo-files'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$StartMark = '<!-- database-architect:start -->'
$EndMark   = '<!-- database-architect:end -->'

$ToolDirs = [ordered]@{
    agents = '.agents/skills'
    claude = '.claude/skills'
    github = '.github/skills'
    cursor = '.cursor/skills'
    gemini = '.gemini/skills'
}

function Write-Step([string]$Message) { Write-Host "  $Message" }

function Copy-Skill([string]$DestRoot) {
    $dest = Join-Path $DestRoot $SkillName
    if (Test-Path $dest) { Remove-Item -Recurse -Force $dest }
    New-Item -ItemType Directory -Force -Path $DestRoot | Out-Null
    Copy-Item -Recurse -Path $SkillSrc -Destination $dest
    Write-Step "skill    -> $dest"
}

function Get-Rendered([string]$SourceFile, [string]$SkillPath) {
    $text = [IO.File]::ReadAllText($SourceFile)
    return $text.Replace('{{SKILL_PATH}}', $SkillPath)
}

function Write-TextFile([string]$Path, [string]$Text) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [IO.File]::WriteAllText($Path, $Text, $Utf8NoBom)
}

# Adds the marked section to a markdown file, or replaces it if it is already there.
function Set-MarkedSection([string]$Path, [string]$Block) {
    $Block = $Block.TrimEnd() + "`n"
    if (-not (Test-Path $Path)) {
        Write-TextFile $Path $Block
        Write-Step "created  -> $Path"
        return
    }
    $text = [IO.File]::ReadAllText($Path)
    $pattern = [regex]::Escape($StartMark) + '.*?' + [regex]::Escape($EndMark) + '\r?\n?'
    $regex = New-Object System.Text.RegularExpressions.Regex($pattern, [System.Text.RegularExpressions.RegexOptions]::Singleline)
    if ($regex.IsMatch($text)) {
        $evaluator = [System.Text.RegularExpressions.MatchEvaluator] { param($m) $Block }
        $text = $regex.Replace($text, $evaluator, 1)
        Write-Step "updated  -> $Path"
    } else {
        $text = $text.TrimEnd() + "`n`n" + $Block
        Write-Step "appended -> $Path"
    }
    Write-TextFile $Path $text
}

# Copies a template file unless it already exists (then warns, or overwrites with -Force).
function Copy-RepoFile([string]$Relative, [string]$SkillPath, [string]$RepoRoot, [switch]$NeverOverwrite) {
    $src  = Join-Path $RepoFiles $Relative
    $dest = Join-Path $RepoRoot $Relative
    if (Test-Path $dest) {
        if ($NeverOverwrite) { Write-Step "kept     -> $Relative (already exists)"; return }
        if (-not $Force) { Write-Warning "kept existing $Relative - compare with repo-files/$Relative, or re-run with -Force"; return }
    }
    Write-TextFile $dest (Get-Rendered $src $SkillPath)
    Write-Step "file     -> $dest"
}

if (-not (Test-Path (Join-Path $SkillSrc 'SKILL.md'))) { throw "Skill not found at $SkillSrc" }

# ---------- user-level install ----------
if ($User) {
    Write-Host "Installing $SkillName for user $env:USERNAME"
    Copy-Skill (Join-Path $HOME '.claude\skills')
    Copy-Skill (Join-Path $HOME '.agents\skills')
    Write-Host "Done. Repo files (pointers, PROJECT_DB_RULES.md) are not added in -User mode."
    return
}

# ---------- repo install ----------
if (-not $Target) { throw 'Give -Target <path to the project repo>, or -User.' }
if (-not (Test-Path $Target -PathType Container)) { throw "Target folder not found: $Target" }
$RepoRoot = (Resolve-Path $Target).Path

$Tools = @($Tools | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
$unknown = @($Tools | Where-Object { -not $ToolDirs.Contains($_) })
if ($unknown.Count -gt 0) { throw "Unknown tool(s): $($unknown -join ', '). Use: $($ToolDirs.Keys -join ', ')" }

Write-Host "Installing $SkillName into $RepoRoot"

# 1. Skill copies
$SkillPath = $null
foreach ($key in $ToolDirs.Keys) {
    if ($Tools -contains $key) {
        Copy-Skill (Join-Path $RepoRoot $ToolDirs[$key])
        if (-not $SkillPath) { $SkillPath = "$($ToolDirs[$key])/$SkillName" }
    }
}

# 2. Pointer sections for tools that read instruction files
$block = Get-Rendered (Join-Path $RepoFiles 'pointer-section.md') $SkillPath
Set-MarkedSection (Join-Path $RepoRoot 'AGENTS.md') $block
Set-MarkedSection (Join-Path $RepoRoot 'CLAUDE.md') $block
Set-MarkedSection (Join-Path $RepoRoot '.github\copilot-instructions.md') $block
if ($Tools -contains 'gemini') { Set-MarkedSection (Join-Path $RepoRoot 'GEMINI.md') $block }

# 3. Cursor rule and project overrides file
Copy-RepoFile '.cursor/rules/database.mdc' $SkillPath $RepoRoot
Copy-RepoFile 'docs/db/PROJECT_DB_RULES.md' $SkillPath $RepoRoot -NeverOverwrite

# 4. Optional CI
if ($WithCI) {
    Copy-RepoFile '.github/pull_request_template.md' $SkillPath $RepoRoot
    Copy-RepoFile '.github/workflows/db-review.yml' $SkillPath $RepoRoot
}

Write-Host ''
Write-Host 'Next steps:'
Write-Host '  1. Fill in docs/db/PROJECT_DB_RULES.md (engine, tenant key, projects, overrides).'
if ($WithCI) { Write-Host '  2. In .github/workflows/db-review.yml set DATA_PROJECT, STARTUP_PROJECT, .NET version, and the ANTHROPIC_API_KEY secret.' }
Write-Host '  Then commit. Ask your AI tool: "analyze our database" or "design the tables for <feature>".'
