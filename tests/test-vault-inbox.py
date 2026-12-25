#!/usr/bin/env python3
"""Tests for bin/vault-inbox. Run by hand after changing it:

    tests/test-vault-inbox.py

Uses throwaway folders and its own config, state folder and lock, so your real
vault and inbox are never touched. vault-inbox runs in a pseudo-terminal, so
its questions are real. Set PYTHON to test with another Python.
"""

import json
import os
import pty
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unicodedata
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent.parent / 'bin' / 'vault-inbox'
PYTHON = os.environ.get('PYTHON', sys.executable)
T = Path(os.path.realpath(tempfile.mkdtemp(prefix='vault-inbox-test.', dir='/tmp')))
V, G = T / "Bob's Vault", T / 'My Drive' / 'obsidian-gemini'
IN, STATE = G / 'inbox', T / 'state'
ENV = dict(os.environ, VAULT_MIRROR_CONFIG=str(T / 'config'),
           VAULT_INBOX_STATE=str(STATE), VAULT_INBOX_LOCK=str(T / 'lock'),
           VAULT_MIRROR_CLOUD_ONLY_FLAG='hidden', VAULT_INBOX_SETTLE_SECONDS='0')
PROMPT = '[a]pply, [r]eject or [s]kip? [s] '
passed = failed = 0
out = ''


def check(what, ok, detail=''):
    global passed, failed
    print(('PASS: ' if ok else 'FAIL: ') + what)
    if ok:
        passed += 1
    else:
        failed += 1
        print(f'    {detail!r}\n' + ''.join(f'    | {x}\n' for x in out.splitlines()))


def config(vault=V, mirror=G / 'vault-mirror', inbox=IN):
    (T / 'config').write_text(f'vault = {vault}\nmirror = {mirror}\ninbox = {inbox}\n')


def reset():
    for d in (V, T / 'My Drive', STATE):
        shutil.rmtree(d, ignore_errors=True)
    for d in (V / '.obsidian', V / 'notes', V / 'Journal', V / '.trash', V / 'sub/.git',
              G / 'vault-mirror', IN):
        d.mkdir(parents=True)
    (V / 'notes/a.md').write_text('# A\n\n- one\n- café\n- two\n')
    config()


def put(change, name='c.json'):
    data = change if isinstance(change, bytes) else json.dumps(change).encode()
    (IN / name).write_bytes(data)


def create(note, content='x\n'):
    return {'action': 'create', 'note': note, 'content': content}


def edit(*pairs, note='notes/a.md'):
    return {'action': 'replace', 'note': note,
            'edits': [{'old': a, 'new': b} for a, b in pairs]}


def tree(*roots):
    """Every file's contents and mode, and every folder."""
    return {str(p): (p.lstat().st_mode, p.read_bytes() if p.is_file() else None)
            for r in roots for p in sorted(r.rglob('*'))}


def run(*answers, args=(), patch='', env=()):
    """Run in a terminal. An answer is text to type, or a function to call
    (given the process) that may return text. Returns the exit code."""
    global out
    cmd = [PYTHON, str(SCRIPT), *args]
    if patch:      # run the script's code with some of it replaced
        cmd = [PYTHON, '-c', 'import sys\nsrc, code = sys.argv[1:3]\n'
               'sys.argv = [src]\ng = {"__name__": "vault_inbox"}\n'
               'exec(compile(open(src).read(), src, "exec"), g)\nexec(code, g)\n'
               'g["main"]()', str(SCRIPT), patch]
    parent, child = pty.openpty()
    proc = subprocess.Popen(cmd, stdin=child, stdout=child, stderr=child,
                            env={**ENV, **dict(env)}, start_new_session=True)
    os.close(child)
    answers, buf, seen, deadline = list(answers), b'', 0, time.time() + 20
    while time.time() < deadline:
        if select.select([parent], [], [], 0.1)[0]:
            try:
                chunk = os.read(parent, 65536)
            except OSError:
                break
            if not chunk:
                break
            buf += chunk
        elif proc.poll() is not None:
            break
        if buf.count(PROMPT.encode()) > seen:
            seen += 1
            a = answers.pop(0) if answers else '\n'
            a = a(proc) if callable(a) else a
            if a:
                os.write(parent, a.encode())
    else:
        proc.kill()
    code = proc.wait()
    os.close(parent)
    out = buf.decode(errors='replace').replace('\r\n', '\n')
    return code


def rejects(what, change, reason, name='c.json'):
    """The change is refused without asking, and nothing else happens."""
    put(change, name)
    before = tree(V)
    code = run('a\n')
    why = IN / 'rejected' / f'{name}.reason.txt'
    text = why.read_text() if why.exists() else ''
    check(f'rejects {what}', code == 0 and reason in text and PROMPT not in out
          and tree(V) == before and (IN / 'rejected' / name).exists()
          and not (IN / name).exists(), (code, text))
    shutil.rmtree(IN / 'rejected', ignore_errors=True)


def refuses(what, message):
    global out
    before = tree(T)
    code = run('a\n')
    check(f'refuses {what}', code == 1 and message in out
          and {k: v for k, v in tree(T).items() if k != str(T / 'lock')}
          == {k: v for k, v in before.items() if k != str(T / 'lock')}, code)


def test_config():
    reset()
    put(create('notes/n.md'))
    (T / 'config').unlink()
    refuses('no config', 'cannot read the config file')
    (T / 'config').write_text(f'vault = {V}\nmirror = {G}/vault-mirror\n')
    refuses('no inbox line', "no value for 'inbox'")
    config(inbox=T / 'nope/obsidian-gemini/inbox')
    refuses('a missing inbox', 'inbox folder not found')
    (T / 'x/inbox').mkdir(parents=True)
    config(inbox=T / 'x/inbox')
    refuses('an inbox elsewhere', "must be named 'inbox' inside 'obsidian-gemini'")
    config(inbox=G / 'vault-mirror')
    refuses('the mirror as inbox', "must be named 'inbox'")
    (V / 'obsidian-gemini/inbox').mkdir(parents=True)
    config(inbox=V / 'obsidian-gemini/inbox')
    refuses('an inbox in the vault', 'the inbox and the vault overlap')
    os.symlink(V / 'obsidian-gemini/inbox', T / 'x/link')
    config(inbox=T / 'x/link')
    refuses('...through a symlink', 'the inbox and the vault overlap')
    config(mirror=G)
    refuses('an inbox inside the mirror', 'the inbox and the mirror overlap')
    config(vault=T / 'x')
    refuses('a folder that is not a vault', 'not an Obsidian vault')
    config()
    code = run(env={'VAULT_INBOX_STATE': str(V / 'state')}.items())
    check('refuses a state folder in the vault', code == 1 and 'state folder overlaps' in out)
    import fcntl
    with open(T / 'lock', 'w') as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        refuses('a second run at once', 'another run is in progress')
    shutil.rmtree(T / 'x')


def test_rejections():
    reset()
    secret = T / 'outside.md'
    secret.write_text('one\n')
    os.symlink(secret, V / 'notes/link.md')
    os.symlink(T, V / 'out')
    os.symlink(V / 'Journal', V / 'notes/diary')
    os.symlink(V / 'notes/nothing', V / 'notes/dangling.md')
    (V / 'Journal/j.md').write_text('one\n')
    (V / 'notes/AGENTS.md').write_text('one\n')
    os.symlink(V / 'notes/AGENTS.md', V / 'notes/innocent.md')
    (V / 'notes/dir.md').mkdir()
    (V / 'notes/latin.md').write_bytes(b'one caf\xe9\n')

    good = edit(('- one', '- 1'))
    rejects('an unknown action', dict(create('notes/n.md'), action='delete'), '"action" must be')
    rejects('an action of the wrong type', dict(good, action=['replace']), '"action" must be')
    rejects('an unknown field', dict(good, force=True), 'unknown fields: force')
    rejects('a missing field', {'action': 'create', 'note': 'notes/n.md'}, 'is missing: content')
    rejects('the old format', {'action': 'replace', 'note': 'notes/a.md', 'old': 'a', 'new': 'b'},
            'is missing: edits')
    rejects('a list', [good], 'must hold one JSON object')
    rejects('content of the wrong type', create('notes/n.md', ['x']), '"content" must be a string')
    rejects('a note of the wrong type', create(5), '"note" must be a string')
    rejects('edits of the wrong type', dict(good, edits={'old': 'a'}), 'non-empty list')
    rejects('no edits', dict(good, edits=[]), 'non-empty list')
    rejects('an edit with extra fields', dict(good, edits=[{'old': 'a', 'new': 'b', 'all': 1}]),
            'edit 1 has unknown fields: all')
    rejects('a repeated field', b'{"action": "create", "action": "create", "note": "notes/n.md", '
            b'"content": ""}', 'appears twice')
    rejects('a lone surrogate', create('notes/n.md', '\ud800'), 'invalid Unicode')
    rejects('an oversized file', create('notes/n.md', 'x' * 1_000_001), 'over the limit')
    rejects('deep nesting', b'[' * 400_000, 'JSON')
    rejects('broken JSON', b'{"action": ', 'not valid JSON')
    rejects('bytes that are not UTF-8', b'{"action": "\xff"}', 'not valid JSON')

    for note in ('../outside.md', 'notes/../../outside.md', 'notes/./a.md', 'notes//a.md', ''):
        rejects(f'the path {note!r}', edit(('one', 'x'), note=note), 'parts')
    for note in (str(secret), '/etc/x.md', '~/x.md'):
        rejects(f'the path {note.replace(str(T), "")!r}', edit(('one', 'x'), note=note),
                'relative to the vault')
    for note in ('notes/a\n.md', 'notes/a\u202e.md', 'notes\\a.md', 'notes/a:b.md', 'notes/\0.md'):
        rejects(f'the path {note!r}', create(note), 'not allowed in a path')
    rejects('a symlink out of the vault', edit(('one', 'x'), note='notes/link.md'), 'outside the vault')
    rejects('a linked folder out of the vault', create('out/n.md'), 'outside the vault')
    rejects('a dangling symlink', create('notes/dangling.md'), 'not a regular file')
    rejects('a folder named like a note', create('notes/dir.md'), 'not a regular file')
    for note in ('.obsidian/x.md', '.OBSIDIAN/x.md', '.trash/x.md', 'sub/.git/x.md', 'notes/.x.md'):
        rejects(note, create(note), 'hidden files and folders')
    for note in ('journal/j.md', 'JOURNAL/j.md', 'Journal/new.md', 'notes/diary/j.md'):
        rejects(note, edit(('one', 'x'), note=note), 'journal/ is off limits')
    for note in ('AGENTS.md', 'notes/agents.md', 'notes/Claude.MD', 'notes/GEMINI.md',
                 'notes/agent\u017f.md', 'notes/innocent.md'):
        rejects(note, edit(('one', 'x'), note=note), 'off limits')
    for note in ('notes/a.txt', 'notes/a', 'notes/a.MD', 'notes/a.md.js'):
        rejects(note, create(note), 'must be a .md file')
    rejects('creating over a note', create('notes/a.md'), 'already exists')
    rejects('...in other capitals', create('NOTES/A.md'), 'already exists')
    rejects('creating in a missing folder', create('new/a.md'), "folder doesn't exist")
    rejects('an overlong name', create(f'notes/{"x" * 300}.md'), 'not a usable path')
    rejects('editing a missing note', edit(('a', 'b'), note='notes/no.md'), "the note doesn't exist")
    rejects('editing a note that is not UTF-8', edit(('one', 'x'), note='notes/latin.md'), 'not UTF-8')

    rejects('text that is missing', edit(('- three', 'x')), 'edit 1: the "old" text is not in the note')
    rejects('text that differs in case', edit(('- One', 'x')), 'not in the note')
    rejects('text accented another way',
            edit((unicodedata.normalize('NFD', 'café'), 'x')), 'not in the note')
    rejects('text that appears twice', edit(('- ', 'x')), 'appears more than once')
    (V / 'notes/o.md').write_text('aaa')
    rejects('text that appears twice, overlapping', edit(('aa', 'x'), note='notes/o.md'),
            'appears more than once')
    rejects('empty old text', edit(('', 'x')), '"old" is empty')
    rejects('an edit with no effect', edit(('- one', '- one')), 'no difference')
    rejects('overlapping edits', edit(('- café\n- two', 'x'), ('# A', 'y'), ('- one\n- café', 'z')),
            'overlap')
    rejects('all edits if one fails', edit(('- one', '- 1'), ('- three', 'x')), 'edit 2')
    check('no state folder was needed', not STATE.exists())
    check('nothing outside the vault changed', secret.read_text() == 'one\n')
    secret.unlink()


def test_apply():
    reset()
    a = V / 'notes/a.md'
    a.chmod(0o640)
    subprocess.run(['xattr', '-w', 'user.tag', 'blue', a], check=True)
    original = a.read_bytes()
    put(edit(('- two\n', '- 2\n- drei\n'), ('- one', '- naïve 🎉'), ('- café\n', '- café!\n')))
    code = run('a\n')
    check('applies several edits', code == 0 and '1 applied, 0 rejected, 0 skipped' in out
          and a.read_text() == '# A\n\n- naïve 🎉\n- café!\n- 2\n- drei\n', a.read_text())
    check('...shows a diff', '  -- one\n' in out and '  +- naïve 🎉\n' in out
          and 'replace notes/a.md: 4 lines added, 3 removed' in out)
    check('...moves the file', (IN / 'applied/c.json').exists() and not (IN / 'c.json').exists())
    copies = list((STATE / 'originals').glob('*/a.md'))
    check('...saves the original', len(copies) == 1 and copies[0].read_bytes() == original)
    tag = subprocess.run(['xattr', '-p', 'user.tag', a], capture_output=True, text=True).stdout
    check('...keeps permissions and tags', a.stat().st_mode & 0o777 == 0o640 and tag == 'blue\n')
    check('...leaves nothing else behind',
          sorted(p.name for p in V.rglob('*') if p.is_file()) == ['a.md']
          and [p.name for p in STATE.iterdir()] == ['originals'], os.listdir(STATE))
    check('...keeps the state folder private', STATE.stat().st_mode & 0o777 == 0o700)

    put(create('notes/Zoë ☀️.md', 'Größe\n'))       # name already taken in applied/
    code = run('apply\n')
    check('creates a note', code == 0 and (V / 'notes/Zoë ☀️.md').read_text() == 'Größe\n')
    check('...private', (V / 'notes/Zoë ☀️.md').stat().st_mode & 0o777 == 0o600)
    check('never overwrites in applied/', (IN / 'applied/c-2.json').exists()
          and b'replace' in (IN / 'applied/c.json').read_bytes())
    put(create('empty.md', ''))
    check('creates an empty note at the top', run('a\n') == 0 and (V / 'empty.md').read_bytes() == b'')

    raw = 'x\r\ny\x0b\u2028z\n\n  end'.encode()
    (V / 'notes/raw.md').write_bytes(raw)
    put(edit(('y\x0b\u2028z', 'Y\x0b\u2028z'), note='NOTES/RAW.md'))
    code = run('a\n')
    check('keeps other bytes, and no final newline',
          (V / 'notes/raw.md').read_bytes() == raw.replace(b'y', b'Y'))
    check('...says so', '\\ No newline at end of note' in out or 'end' not in out)
    check('...uses the real name', 'replace notes/raw.md' in out
          and 'raw.md' in os.listdir(V / 'notes'))
    put(edit(('  end', '  end\n'), note='notes/raw.md'))
    run('a\n')
    check('adds a final newline', (V / 'notes/raw.md').read_bytes().endswith(b'  end\n')
          and '\\ No newline at end of note' in out)

    put(create('notes/evil.md', 'a\x1b[2Kb\rc\u202ed\u200be\u00a0f\tg\n'))
    run('s\n')
    check('makes hidden characters visible', '\x1b' not in out and '\u202e' not in out and
          '+a⟨U+001B⟩[2Kb⟨U+000D⟩c⟨U+202E⟩d⟨U+200B⟩e⟨U+00A0⟩f⟨tab⟩g' in out)
    (IN / 'c.json').rename(IN / 'x\x1b[31m.json')
    run('s\n')
    check('...in file names too', '\x1b' not in out and 'x⟨U+001B⟩[31m.json' in out)


def test_whole_lines():
    reset()
    note = V / 'notes/w.md'
    whole = 'edit 1: the "old" text must be whole lines'

    def bad(what, text, old, reason=whole):
        note.write_bytes(text.encode())
        rejects(what, edit((old, 'NEW'), note='notes/w.md'), reason)

    def good(what, text, old, new, want):
        note.write_bytes(text.encode())
        put(edit((old, new), note='notes/w.md'))
        code = run('a\n')
        check(f'accepts {what}', code == 0 and note.read_bytes() == want.encode(),
              note.read_bytes())

    # The conflict from the first trial: a word was added after Gemini read it.
    bad('a line that had text added at its end', 'a\n- buy milk today\nb\n', '- buy milk')
    bad('a line that had text added at its start', 'a\n- [ ] buy milk\nb\n', 'buy milk')
    bad('...quoted with its line break', 'a\n- [ ] buy milk\nb\n', 'buy milk\n')
    bad('part of a line', 'a\n- buy milk today\nb\n', 'milk')
    bad('several lines, the last one longer now', 'a\nb\nc more\n', 'a\nb\nc')
    bad('several lines, the first one longer now', 'more a\nb\nc\n', 'a\nb\nc\n')
    bad('a last line that had text added', 'a\nb more', 'b')
    bad('a line that had a space added', 'a\nb \nc\n', 'b')
    bad('a line break and the next line', 'a\nb\nc\n', '\nb')
    bad('part of a CRLF line', 'a\r\nb more\r\n', 'b')
    bad('half of a CRLF line break', 'a\r\nb\r\n', 'b\r')
    bad('a whole line that is also part of another', 'b\nab\n', 'b', 'appears more than once')

    good('the first line', 'a\nb\n', 'a', 'A', 'A\nb\n')
    good('one line', 'a\nb\nc\n', 'b', 'B', 'a\nB\nc\n')
    good('one line with its line break', 'a\nb\nc\n', 'b\n', '', 'a\nc\n')
    good('several lines', 'a\nb\nc\nd\n', 'b\nc', 'X', 'a\nX\nd\n')
    good('several lines with a blank one', 'a\n\nc\nd\n', 'a\n\nc\n', 'X\n', 'X\nd\n')
    good('the last line', 'a\nb\n', 'b', 'B', 'a\nB\n')
    good('the last line with its line break', 'a\nb\n', 'b\n', 'B\n', 'a\nB\n')
    good('the last line of a note without a final one', 'a\nb', 'b', 'B', 'a\nB')
    good('the whole note', 'a\nb', 'a\nb', 'B', 'B')
    good('a CRLF line', 'a\r\nb\r\nc\r\n', 'b', 'B', 'a\r\nB\r\nc\r\n')
    good('a CRLF line with its line break', 'a\r\nb\r\nc\r\n', 'b\r\n', 'B\r\n',
         'a\r\nB\r\nc\r\n')


def test_answers():
    reset()
    put(edit(('- one', '- 1')))
    before = tree(V, IN)
    for what, answer in (('Enter', '\n'), ('s', 's\n'), ('Ctrl-D', '\x04')):
        code = run(answer)
        check(f'{what} skips', code == 0 and '1 skipped' in out and tree(V, IN) == before)
    code = run('yes\n', 's\n')
    check('an unknown answer asks again', out.count(PROMPT) == 2 and tree(V, IN) == before)
    code = run('a\n', args=['-n'])
    check('-n changes nothing', code == 0 and PROMPT not in out and '+- 1' in out
          and '1 waiting for your review' in out and tree(V, IN) == before and not STATE.exists())
    r = subprocess.run([PYTHON, SCRIPT], env=ENV, input=b'a\na\n', capture_output=True)
    check('without a terminal, changes nothing', r.returncode == 0
          and b'no terminal to ask on' in r.stdout and tree(V, IN) == before)
    put(dict(create('n.md'), x=1), 'bad.json')
    before = tree(V, IN)
    code = run(args=['-n'])
    check('-n only reports rejections', 'Would be rejected' in out and '1 to be rejected' in out
          and tree(V, IN) == before)
    (IN / 'bad.json').unlink()
    code = run('r\n')
    check('r rejects', code == 0 and (IN / 'rejected/c.json').exists()
          and 'on review' in (IN / 'rejected/c.json.reason.txt').read_text())
    (IN / 'rejected/c-2.json.reason.txt').write_text('mine')
    put(edit(('- one', '- 1')))
    run('r\n')
    check('never overwrites in rejected/', (IN / 'rejected/c-3.json.reason.txt').exists()
          and (IN / 'rejected/c-2.json.reason.txt').read_text() == 'mine')
    name = 'é' * 120 + '.json'
    put([], name)
    check('files away a very long name', run() == 0 and not (IN / name).exists())


def test_left_alone():
    reset()
    put(b'{"url": ""}', 'a.md.gdoc')
    put(b'', '.DS_Store')
    put(b'{"action": "cre', 'half.json')
    (IN / 'folder.json').mkdir()
    os.symlink(V / 'notes/a.md', IN / 'link.json')
    before = tree(V, IN)
    code = run(env={'VAULT_INBOX_SETTLE_SECONDS': '600'}.items())
    check('leaves other files, folders and half-synced JSON', code == 0
          and tree(V, IN) == before and '4 left alone' in out and 'may still be syncing' in out)
    (IN / 'half.json').unlink()
    put([], 'half.json')
    run(env={'VAULT_INBOX_SETTLE_SECONDS': '600'}.items())
    check('...but rejects complete JSON at once', (IN / 'rejected/half.json').exists())


def test_order():
    reset()
    put(create('notes/n.md', 'first\n'), '1.json')
    put(edit(('first', 'second'), note='notes/n.md'), '2.json')
    put(edit(('nope', 'x')), '3.json')
    code = run('a\n', 'a\n')
    check('works through files in order', code == 0 and '2 applied, 1 rejected, 0 skipped' in out
          and (V / 'notes/n.md').read_text() == 'second\n')


def test_changed_meanwhile():
    a = V / 'notes/a.md'

    def changing(what, action, change, want):
        reset()
        put(change)

        def meanwhile(proc):
            action()
            return 'a\n'
        code = run(meanwhile)
        check(what, code == 1 and want() and (IN / 'c.json').exists()
              and '1 failed' in out and 'run again' in out
              and not (STATE / 'pending.json').exists(), code)

    one = edit(('- one', '- 1'))
    changing('note edited elsewhere meanwhile', lambda: a.write_text('- one\nnew\n'), one,
             lambda: a.read_text() == '- one\nnew\n')
    changing('text gone meanwhile', lambda: a.write_text('new\n'), one, lambda: a.read_text() == 'new\n')
    changing('note deleted meanwhile', a.unlink, one, lambda: not a.exists())
    changing('note created meanwhile', lambda: (V / 'notes/n.md').write_text('mine'),
             create('notes/n.md'), lambda: (V / 'notes/n.md').read_text() == 'mine')
    changing('change file edited meanwhile', lambda: put(edit(('- one', '- 11'))), one,
             lambda: '- one' in a.read_text())

    reset()       # created between the last check and the write
    put(create('notes/n.md'))
    code = run('a\n', patch='''
real = move_new
def move_new(src, dst):
    if dst.name == "n.md": dst.write_text("mine")
    real(src, dst)
''')
    check('create never overwrites, even at the last moment', code == 1
          and (V / 'notes/n.md').read_text() == 'mine' and (IN / 'c.json').exists()
          and not (STATE / 'pending.json').exists())


def test_cloud_only():
    reset()
    a = V / 'notes/a.md'
    put(edit(('- one', '- 1')), '1.json')
    put(create('notes/n.md'), '2.json')
    os.chflags(a, 0x8000)
    before = tree(V, IN)
    code = run('a\n', 'a\n')
    check('stops at a cloud-only note', code == 1 and 'is cloud-only' in out
          and PROMPT not in out and tree(V, IN) == before)
    os.chflags(a, 0)


def test_interrupted():
    a = V / 'notes/a.md'
    # Adding a line keeps the old text, so applying this twice would show.
    add = edit(('- one\n', '- one\n- more\n'))

    def interrupt(proc):
        proc.send_signal(signal.SIGINT)

    reset()
    put(add)
    before = tree(V, IN)
    code = run(interrupt)
    check('Ctrl-C at the question changes nothing', code == 130 and 'Interrupted' in out
          and '0 applied' in out and tree(V, IN) == before)

    code = run('a\n', patch='''
real = put_in_place
def put_in_place(temp, change):
    os.kill(os.getpid(), signal.SIGINT)
    real(temp, change)
''')
    check('Ctrl-C while applying finishes that change', code == 130 and '1 applied' in out
          and a.read_text().count('more') == 1 and (IN / 'applied/c.json').exists()
          and not (STATE / 'pending.json').exists())

    reset()
    put(add)
    before = tree(V, IN)
    run('a\n', patch='def put_in_place(temp, change): os._exit(9)')
    check('crash before writing leaves the note alone', tree(V, IN) == before
          and (STATE / 'pending.json').exists())
    code = run('a\n')
    check('...the next run applies it', code == 0 and 'had not yet changed' in out
          and a.read_text().count('more') == 1)
    check('...and tidies up', [p.name for p in STATE.iterdir()] == ['originals'], os.listdir(STATE))

    reset()
    put(add)
    run('a\n', patch='def file_away(*a): os._exit(9)')
    check('crash after writing', a.read_text().count('more') == 1 and (IN / 'c.json').exists())
    before = tree(V, IN, STATE)
    code = run(args=['-n'])
    check('...-n says so and changes nothing', 'had already changed' in out and '+- more' not in out
          and tree(V, IN, STATE) == before)
    code = run('a\n')
    check('...the next run does not apply it twice', code == 0 and PROMPT not in out
          and a.read_text().count('more') == 1 and (IN / 'applied/c.json').exists()
          and not (STATE / 'pending.json').exists())

    # The note is changed, but its file can't be moved to applied/.
    reset()
    b = V / 'notes/b.md'
    b.write_text('- one\n')
    put(add, '1.json')
    put(dict(add, note='notes/b.md'), '2.json')
    (IN / 'applied').write_text('in the way')
    code = run('a\n', 'a\n')
    check('stops if a changed note\'s file cannot be filed', code == 1 and out.count(PROMPT) == 1
          and 'notes/a.md WAS changed' in out and 'next run will finish' in out
          and a.read_text().count('more') == 1 and b.read_text() == '- one\n'
          and (IN / '1.json').exists() and (STATE / 'pending.json').exists(), code)
    before = tree(V, IN, STATE)
    code = run('a\n', 'a\n')
    check('...and again while it still cannot be', code == 1 and PROMPT not in out
          and tree(V, IN, STATE) == before)
    (IN / 'applied').unlink()
    code = run('a\n', 'a\n')
    check('...then finishes it, and applies each change once', code == 0 and out.count(PROMPT) == 1
          and a.read_text().count('more') == 1 and b.read_text().count('more') == 1
          and sorted(os.listdir(IN / 'applied')) == ['1.json', '2.json']
          and not (STATE / 'pending.json').exists())

    reset()
    put(add)
    code = run('a\n', patch='''
real = put_in_place
def put_in_place(temp, change):
    real(temp, change)
    (temp.parent / "extra").touch()
''')
    check('a leftover temp folder is not a failure', code == 0 and '1 applied' in out
          and (IN / 'applied/c.json').exists() and not (STATE / 'pending.json').exists())

    reset()
    put(add)
    STATE.mkdir()
    (STATE / 'pending.json').write_text('someone else\'s')
    before = tree(V, IN, STATE)
    code = run('a\n', patch='def finish_interrupted(*a): return ""')
    check('never overwrites or deletes an existing record', code == 1 and 'STOPPED' in out
          and tree(V, IN, STATE) == before)

    reset()
    put(add)
    before = tree(V, IN)
    code = run('a\n', patch='def put_in_place(temp, change): raise OSError(28, "disk full")')
    check('a failed write changes nothing', code == 1 and 'disk full' in out
          and tree(V, IN) == before and not (STATE / 'pending.json').exists())


# A shell's background jobs ignore Ctrl-C, and would pass that on to vault-inbox.
signal.signal(signal.SIGINT, signal.default_int_handler)
try:
    for test in (test_config, test_rejections, test_apply, test_whole_lines, test_answers,
                 test_left_alone, test_order, test_changed_meanwhile, test_cloud_only, test_interrupted):
        test()
finally:
    shutil.rmtree(T, ignore_errors=True)
print(f'\n{passed} passed, {failed} failed')
sys.exit(1 if failed else 0)
