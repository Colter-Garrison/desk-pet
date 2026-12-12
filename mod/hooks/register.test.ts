import { expect, mock, test, type TestBody } from 'claude-code/testing'

type On = Parameters<TestBody>[1]

const HOME = '/Users/tester'
const SESSION = `${HOME}/.desk-pet/sessions/s1.json`
const INBOX = `${HOME}/.desk-pet/inbox/s1`

// An in-memory disk standing for the host's.
const fakeDisk = (on: On) => {
  const files = new Map<string, string>()
  on('fs.write', (_, e) => (files.set(e.path, e.text), { value: undefined }))
  on('fs.rename', (_, e) => {
    files.set(e.to, files.get(e.from) ?? '')
    files.delete(e.from)
    return { value: undefined }
  })
  on('fs.read', (_, e) => ({ value: files.get(e.path) ?? '' }))
  on('fs.remove', (_, e) => (files.delete(e.path), { value: undefined }))
  on('fs.exists', (_, e) => ({ value: [...files.keys()].some(k => k.startsWith(`${e.path}/`)) }))
  on('fs.list', (_, e) => ({
    value: [...files.keys()]
      .filter(k => k.startsWith(`${e.path}/`))
      .map(k => ({ name: k.slice(e.path.length + 1), kind: 'file' as const, size: 1, mtimeMs: 0, isLink: false })),
  }))
  return files
}

// A git checkout: `root` is the working copy, `mainRoot` the repository's main folder.
const checkout = (root: string, mainRoot = root) => ({
  vcs: 'git', root, mainRoot, revision: null, branch: null, defaultBranch: null, remote: null,
})
type Checkout = ReturnType<typeof checkout>

// Stands for the engine around the mod. `root` is read each time it is asked; a folder is
// in the nearest of `checkouts` above it.
const start = async (
  on: On,
  root: () => string = () => '/work/loaded-late',
  checkouts: Checkout[] = [],
  env: Record<string, string> = {},
) => {
  mock.env(on, { HOME, ...env })
  on('ui.log', () => ({ value: undefined }))
  on('session.id', () => ({ value: 's1' }))
  on('session.root', () => ({ value: root() }))
  on('vcs.detect', (_, e) =>
    checkouts
      .filter(c => `${e.path}/`.startsWith(`${c.root}/`))
      .sort((a, b) => b.root.length - a.root.length)[0] ?? null,
  )
  on('process.run', () => ({ value: { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
}

const read = (files: Map<string, string>) => JSON.parse(files.get(SESSION) ?? '{}')

test('reports status, activity and the finished reply', async ($, on) => {
  const files = fakeDisk(on)
  const clock = mock.clock(on)
  await start(on, () => '/work/tiny-app')
  on('session.state', (_, e) => ({ status: e.status }))
  on('turn.start', (_, e) => ({ turnId: e.turnId }))
  on('tool.call', () => ({ result: {} }))
  on('turn.complete', () => ({
    text: '**Done.** It stopped at the `Password:` prompt in [the terminal](#terminal/0).\n\n- Type it there',
  }))

  await $.session.start({ cwd: '/work/tiny-app', surface: 'desktop', isInteractive: true })
  expect(read(files).title).toBe('tiny-app')
  expect(read(files).status).toBe('idle')

  await $.session.state({ status: 'busy' })
  await $.turn.start({ text: 'run the tests', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'npm test', description: 'Run the test suite' })
  await clock.advance(50)
  expect(read(files).status).toBe('busy')
  expect(read(files).activity).toBe('Run the test suite')

  await $.session.state({ status: 'waiting', waitingFor: 'permission prompt' })
  await clock.advance(50)
  expect(read(files).events[0].kind).toBe('permission')

  await $.turn.complete({ turnId: 't1', reason: 'answer', answer: 'All tests pass.', durationMs: 5, isAborted: false })
  await $.session.state({ status: 'idle' })
  await clock.advance(50)
  const done = read(files)
  expect(done.outcome).toBe('answer')
  expect(done.lastReply).toBe('Done. It stopped at the Password: prompt in the terminal. Type it there')
  expect(done.activity).toBe(null)
  expect(done.events[0].kind).toBe('done')
})

test('a message left in the inbox is submitted as the user typed it', async ($, on) => {
  const files = fakeDisk(on)
  const clock = mock.clock(on)
  await start(on, () => '/work/tiny-app')
  const submitted: string[] = []
  on('prompt.submit', (_, e) => {
    submitted.push(e.text)
    return { text: e.text }
  })

  await $.session.start({ cwd: '/work/tiny-app', surface: 'desktop', isInteractive: true })
  files.set(`${INBOX}/1-a.json`, JSON.stringify({ type: 'message', text: 'also update the docs' }))
  files.set(`${INBOX}/2-b.tmp`, 'half written')
  await clock.advance(1000)

  expect(submitted).toEqual(['also update the docs'])
  expect(files.has(`${INBOX}/1-a.json`)).toBe(false)
  expect(files.has(`${INBOX}/2-b.tmp`)).toBe(true)
})

test('a session the desktop app runs reports too', async ($, on) => {
  const files = fakeDisk(on)
  mock.clock(on)
  await start(on, () => '/work/app-session')
  await $.session.start({ cwd: '/work/app-session', surface: null, isInteractive: false })
  expect(read(files).title).toBe('app-session')
})

test('a mod loaded mid-session starts on the first hook it hears', async ($, on) => {
  const files = fakeDisk(on)
  mock.clock(on)
  await start(on)
  on('tool.call', () => ({ result: {} }))

  await $.tool.call({ tool: 'Read', file_path: '/work/loaded-late/notes.md' })
  expect(read(files).title).toBe('loaded-late')
  expect(read(files).activity).toBe('Reading notes.md')
})

test('a new turn reopens the app if it was quit, and leaves a running one alone', async ($, on) => {
  fakeDisk(on)
  mock.clock(on)
  mock.env(on, { HOME })
  on('ui.log', () => ({ value: undefined }))
  on('session.id', () => ({ value: 's1' }))
  on('session.root', () => ({ value: '/work/app' }))
  on('vcs.detect', () => null)
  on('turn.start', (_, e) => ({ turnId: e.turnId }))
  let isRunning = false
  const opened: string[][] = []
  on('process.run', (_, e) => {
    if (e.argv[0] === '/usr/bin/open') {
      opened.push([...e.argv])
      isRunning = true
    }
    const exitCode = e.argv[0] === '/usr/bin/pgrep' && !isRunning ? 1 : 0
    return { value: { exitCode, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  })

  await $.turn.start({ text: 'one', turnId: 't1' })
  await $.turn.start({ text: 'two', turnId: 't2' })
  expect(opened.length).toBe(1)

  isRunning = false // the person quit the app
  await $.turn.start({ text: 'three', turnId: 't3' })
  expect(opened.length).toBe(2)
  expect(opened[1]).toEqual(['/usr/bin/open', '-g', '-a', 'Desk Pet'])
})

test('a spare session stays off the pet until a chat starts in it, and a worktree shows its project', async ($, on) => {
  const files = fakeDisk(on)
  const clock = mock.clock(on)
  let root = '/Users/tester/.claude/spares/spare-abc123'
  on('turn.start', (_, e) => ({ turnId: e.turnId }))
  await start(on, () => root, [checkout('/work/garden-app/.claude/worktrees/quiet-fern', '/work/garden-app')])

  await $.session.start({ cwd: root, surface: null, isInteractive: false })
  await clock.advance(10_000) // past the heartbeat
  expect(files.has(SESSION)).toBe(false)

  root = '/work/garden-app/.claude/worktrees/quiet-fern'
  await $.turn.start({ text: 'hi', turnId: 't1' })
  await clock.advance(50)
  expect(read(files).title).toBe('garden-app')
})

test('a chat in a folder of repositories keeps its own name', async ($, on) => {
  const files = fakeDisk(on)
  const clock = mock.clock(on)
  on('turn.start', (_, e) => ({ turnId: e.turnId }))
  // The shell has moved into a repository inside the project folder.
  on('session.repo', () => ({ value: { root: '/work/clients/garden-app', remote: null, internal: false, name: null } }))
  await start(on, () => '/work/clients', [checkout('/work/clients/garden-app')])

  await $.session.start({ cwd: '/work/clients', surface: null, isInteractive: false })
  await $.turn.start({ text: 'hi', turnId: 't1' })
  await clock.advance(50)
  expect(read(files).title).toBe('clients')
})

test('a chat the desktop app hosts carries a link back to itself', async ($, on) => {
  const files = fakeDisk(on)
  mock.clock(on)
  await start(on, () => '/work/app-session', [], { CLAUDE_CODE_HOST_SESSION_ID: 'local_1234-abcd' })
  await $.session.start({ cwd: '/work/app-session', surface: null, isInteractive: false })
  expect(read(files).link).toBe('claude://claude.ai/epitaxy/local_1234-abcd')
})

test('a terminal session has no link', async ($, on) => {
  const files = fakeDisk(on)
  mock.clock(on)
  await start(on, () => '/work/app-session')
  await $.session.start({ cwd: '/work/app-session', surface: null, isInteractive: false })
  expect(read(files).link).toBeNull()
})
