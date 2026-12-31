"""Offline regression checks for the handoff. No account or network required."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
MOCK = r'''#!/usr/bin/env python3
import sys, os, json
from pathlib import Path

args = sys.argv[1:]
if args == ["auth", "status"]:
    sys.exit(0)
assert args[0] == "-p" and args[args.index("--permission-mode")+1] == "dontAsk"
assert "--no-session-persistence" in args and "--strict-mcp-config" in args
assert ".claude/CLAUDE.md" in sys.stdin.read() and Path(".claude/CLAUDE.md").is_file()
case = os.environ["TEST_CASE"]
expected = {"swift-test":"Read,Glob,Grep,Bash","review":"Read,Glob,Grep",
            "swift-fix":"Read,Glob,Grep,Edit"}
assert args[args.index("--tools")+1] == expected[os.environ["TEST_MODE"]]
assert Path.cwd().name == "checkout"
if case == "test":
    assert "Bash(zsh tools/native-check.zsh)" in args
if case == "edit":
    assert "Edit(/native/Sources/*.swift)" in args
    Path("native/Sources/Sample.swift").write_text("let x = 2\n")
if case == "unexpected":
    Path("outside.swift").write_text("// out of scope")
if case == "bad-json":
    print("malformed")
else:
    print(json.dumps({"subtype":"success","result":"Mock report","is_error":False,
                      "permission_denials":["Bash"] if case == "denied" else []}))
'''

with tempfile.TemporaryDirectory() as tmp:
    folder = Path(tmp).resolve()
    repo = folder / 'Sample repo'
    repo.mkdir()
    mock = folder / 'claude'
    mock.write_text(MOCK)
    mock.chmod(0o700)
    env = dict(os.environ, PATH=str(folder) + os.pathsep + os.environ['PATH'],
               GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1')
    assert shutil.which('claude', path=env['PATH']) == str(mock)
    for name in ('tools/claude.mjs', 'tools/agy.mjs', '.claude/CLAUDE.md', 'docs/team/TASKS.md', '.gitignore'):
        (repo / name).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(ROOT / name, repo / name)
    sample = repo / 'native/Sources/Sample.swift'
    sample.parent.mkdir(parents=True)
    sample.write_text('let x = 1\n')

    def git(*args):
        return subprocess.check_output(['git', *args], cwd=repo, env=env, text=True)

    def invoke(mode, case, error=None):
        proc = subprocess.run(['node', 'tools/claude.mjs', mode, 'Offline test'],
                              cwd=repo, env=dict(env, TEST_MODE=mode, TEST_CASE=case),
                              text=True, capture_output=True, timeout=30)
        if error:
            assert proc.returncode and error in proc.stderr, proc
        else:
            assert proc.returncode == 0 and 'Mock report' in proc.stdout, proc

    git('init', '-q')
    git('add', '.')
    git('-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
        'commit', '-qm', 'Fixture')
    agy = folder / 'agy'
    agy.write_text("""#!/usr/bin/env python3
import sys, os
from pathlib import Path
assert Path.cwd().name == 'checkout'
assert '--mode=plan' in sys.argv and '--sandbox' in sys.argv
if os.getenv('EDIT'):
    Path('unexpected').touch()
print('{"status":"SUCCESS","response":"Mock QA"}')
""")
    agy.chmod(0o700)
    assert shutil.which('agy', path=env['PATH']) == str(agy)
    def review(edit=''):
        return subprocess.run(['node', 'tools/agy.mjs', 'review'], cwd=repo,
                              env=dict(env, EDIT=edit), text=True, capture_output=True, timeout=30)
    assert review().returncode == 0
    task = next((repo / '.team').glob('agy-*'))
    assert (task / 'report.md').read_text() == 'Mock QA'
    assert not (task / 'checkout').exists()
    invoke('review', 'review')
    # Uncommitted task notes must not block a dispatch.
    notes = repo / 'docs/team/TASKS.md'
    saved = notes.read_text()
    notes.write_text(saved + 'local note\n')
    invoke('review', 'review')
    notes.write_text(saved)
    invoke('swift-test', 'test')
    invoke('swift-test', 'denied', 'denied')
    invoke('review', 'bad-json', 'did not confirm')
    assert git('worktree', 'list', '--porcelain').count('worktree ') == 1
    invoke('swift-fix', 'edit')
    task = next((repo / '.team').glob('swift-fix-*'))
    assert (task / 'checkout/native/Sources/Sample.swift').read_text() == 'let x = 2\n'
    git('apply', '--check', str(task / 'changes.patch'))
    invoke('review', 'unexpected', 'Unexpected edits')
    assert sample.read_text() == 'let x = 1\n' and not git('status', '--porcelain')
    assert 'Unexpected edits' in review('yes').stderr
    assert not (repo / 'unexpected').exists()
    assert list((repo / '.team').glob('agy-*/checkout/unexpected'))
    sample.write_text('let x = 3\n')
    assert 'clean checkout' in review().stderr
    invoke('swift-test', 'test', 'Uncommitted inputs')
    assert sample.read_text() == 'let x = 3\n'
    print('Offline team checks passed (mock CLI, permissions, worktrees, patch and dirty inputs).')
