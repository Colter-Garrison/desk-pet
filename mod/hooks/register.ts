import type { EngineInterface as Engine, Register } from 'claude-code'

// Talks to the Desk Pet app through files under ~/.desk-pet:
//   sessions/<id>.json   this session's state, written here, read by the app
//   inbox/<id>/*.json    commands from the app (send a message, stop), read here

type EventKind = 'done' | 'error' | 'stopped' | 'permission' | 'input' | 'notice'

type PetEvent = { at: number; kind: EventKind; text: string }

type Snapshot = {
  version: 1
  sessionId: string
  title: string
  cwd: string
  status: 'busy' | 'waiting' | 'idle'
  waitingFor: string | null
  activity: string | null
  outcome: 'answer' | 'error' | 'aborted' | 'refusal' | null
  outcomeAt: number | null
  lastPrompt: string | null
  lastReply: string | null
  events: PetEvent[]
  updatedAt: number
  /** Opens this chat in the Claude desktop app; null for a session it doesn't host. */
  link: string | null
}

type Command = { type: 'message'; text: string } | { type: 'stop' }

const APP_NAME = 'Desk Pet'
const HEARTBEAT_MS = 4000
const POLL_MS = 900
const MAX_EVENTS = 25

let snap: Snapshot | undefined
let paths: { session: string; inbox: string } | undefined
let mainTurnId: string | undefined
let lastWrite = 0
let isWriting = false
let isWriteQueued = false
let isPolling = false

const basename = (p: string): string => p.replace(/\/+$/, '').split('/').pop() || p

const clip = (text: string, max: number): string => {
  const flat = text.replace(/\s+/g, ' ').trim()
  return flat.length > max ? `${flat.slice(0, max - 3)}...` : flat
}

// A reply as plain text for the pet's small card: no Markdown syntax.
const plain = (md: string): string =>
  md
    .replace(/```[^\n]*\n([\s\S]*?)```/g, '$1')
    .replace(/!?\[([^\]]*)\]\([^)]*\)/g, '$1')
    .replace(/`([^`]*)`/g, '$1')
    .replace(/(\*\*|__)(.+?)\1/g, '$2')
    .replace(/(^|\s)[*_](\S[^*_]*?)[*_](?=\s|[.,;:!?)]|$)/g, '$1$2')
    .replace(/^\s{0,3}#{1,6}\s+/gm, '')
    .replace(/^\s*(?:[-*+]|\d+\.)\s+/gm, '')
    .replace(/^\s*>\s?/gm, '')
    .replace(/^\s*\|?(?:\s*:?-{3,}:?\s*\|)+\s*$/gm, '')
    .replace(/\|/g, ' ')

const describeTool = (tool: string, input: Record<string, unknown>): string => {
  const str = (key: string): string => (typeof input[key] === 'string' ? (input[key] as string) : '')
  switch (tool) {
    case 'Bash':
      return clip(str('description') || `Running ${str('command')}`, 70)
    case 'Read':
      return `Reading ${basename(str('file_path'))}`
    case 'Edit':
    case 'MultiEdit':
    case 'Write':
    case 'NotebookEdit':
      return `Editing ${basename(str('file_path') || str('notebook_path'))}`
    case 'Grep':
    case 'Glob':
      return 'Searching the code'
    case 'WebSearch':
    case 'WebFetch':
      return 'Looking things up online'
    case 'Agent':
    case 'Task':
      return clip(str('description') ? `Subagent: ${str('description')}` : 'Working with a subagent', 70)
    case 'AskUserQuestion':
      return 'Has a question for you'
    case 'Skill':
      return `Using the ${str('skill')} skill`
    default: {
      const short = tool.startsWith('mcp__') ? tool.split('__').slice(2).join(' ') : tool
      return clip(`Using ${short.replace(/_/g, ' ')}`, 70)
    }
  }
}

const pushEvent = (kind: EventKind, text: string): void => {
  if (snap === undefined) return
  snap.events = [{ at: Date.now(), kind, text: clip(text, 280) }, ...snap.events].slice(0, MAX_EVENTS)
}

// Writes the snapshot, one write at a time; a change made during a write is
// written right after it.
const flush = async ($: Engine): Promise<void> => {
  if (snap === undefined || paths === undefined) return
  if (isSpare(snap.cwd) && mainTurnId === undefined) return
  if (isWriting) {
    isWriteQueued = true
    return
  }
  isWriting = true
  try {
    do {
      isWriteQueued = false
      snap.updatedAt = Date.now()
      const tmp = `${paths.session}.tmp`
      await $.fs.write(tmp, JSON.stringify(snap))
      await $.fs.rename(tmp, paths.session)
      lastWrite = Date.now()
    } while (isWriteQueued)
  } catch (err) {
    $.ui.log(`desk-pet: could not write state: ${String(err)}`, { to: 'debug' })
  } finally {
    isWriting = false
  }
}

const runCommand = async ($: Engine, cmd: Command): Promise<void> => {
  if (cmd.type === 'message' && cmd.text.trim() !== '') {
    await $.prompt.submit({ text: cmd.text.trim(), asUser: true })
  } else if (cmd.type === 'stop' && mainTurnId !== undefined && snap?.status === 'busy') {
    await $.turn.abort({ turnId: mainTurnId })
  }
}

const pollInbox = async ($: Engine): Promise<void> => {
  if (paths === undefined || isPolling) return
  isPolling = true
  try {
    if (await $.fs.exists(paths.inbox)) {
      const entries = (await $.fs.list(paths.inbox))
        .filter(entry => entry.kind === 'file' && entry.name.endsWith('.json'))
        .sort((a, b) => a.name.localeCompare(b.name))
      for (const entry of entries) {
        const file = `${paths.inbox}/${entry.name}`
        let cmd: Command | undefined
        try {
          cmd = JSON.parse(await $.fs.read(file)) as Command
        } catch {
          cmd = undefined
        }
        await $.fs.remove(file)
        if (cmd !== undefined) await runCommand($, cmd)
      }
    }
    if (Date.now() - lastWrite > HEARTBEAT_MS) await flush($)
  } catch (err) {
    $.ui.log(`desk-pet: inbox: ${String(err)}`, { to: 'debug' })
  } finally {
    isPolling = false
  }
}

// The desktop app keeps a session warmed up in a spare folder for the next chat and
// moves it to the chat's project when one starts. Until then it is nobody's chat.
const isSpare = (cwd: string): boolean => /\/\.claude\/spares\/[^/]+\/?$/.test(cwd)

// The name the pet shows for this session: the main folder of the repository its project
// root is in (so a worktree shows its project), else the project root. It asks about the
// root, not `$.session.repo()`, which follows a shell `cd` into some other repository.
// Read again each turn, since a spare session moves to its project when a chat starts.
const projectName = async ($: Engine, fallback?: string): Promise<{ title: string; cwd: string }> => {
  try {
    const root = await $.session.root()
    const copy = await $.vcs.detect({ path: root }).catch(() => null)
    return { title: basename(copy?.mainRoot ?? copy?.root ?? root), cwd: root }
  } catch {
    const cwd = fallback ?? ''
    return { title: basename(cwd), cwd }
  }
}

const refreshTitle = async ($: Engine): Promise<void> => {
  if (snap === undefined) return
  const { title, cwd } = await projectName($, snap.cwd)
  const link = await chatLink($)
  if (title !== '' && (title !== snap.title || cwd !== snap.cwd || link !== snap.link)) {
    snap.title = title
    snap.cwd = cwd
    snap.link = link
    void flush($)
  }
}

// The desktop app names each chat it hosts `local_<id>` and opens one from a
// claude://claude.ai/epitaxy/<id> link, the form it uses for its own links.
// Terminal sessions have no such id.
const chatLink = async ($: Engine): Promise<string | null> => {
  const host = await $.env.get('CLAUDE_CODE_HOST_SESSION_ID').catch(() => undefined)
  return host !== undefined && /^local_[A-Za-z0-9-]{1,64}$/.test(host)
    ? `claude://claude.ai/epitaxy/${host}`
    : null
}

// Opens the app in the background if it is not running, so quitting it lasts only
// until the next turn. A running app is left alone, hidden or not.
let launching: Promise<void> | undefined

const launchApp = ($: Engine): Promise<void> => {
  launching ??= (async () => {
    try {
      const running = await $.process.run(['/usr/bin/pgrep', '-x', 'DeskPet'])
      if (running.exitCode === 0) return
      const opened = await $.process.run(['/usr/bin/open', '-g', '-a', APP_NAME])
      if (opened.exitCode !== 0) $.ui.log(`desk-pet: ${APP_NAME} is not installed (${opened.stderr.trim()})`, { to: 'debug' })
    } catch {
      // Nothing to do: the pet is a nicety, never a reason for a turn to fail.
    } finally {
      launching = undefined
    }
  })()
  return launching
}

// Sets up this session's state file and inbox once. Runs from `session.start`, or
// from whichever hook comes first when the mod loads or reloads mid-session.
let starting: Promise<boolean> | undefined

const ensureStarted = ($: Engine, cwd?: string): Promise<boolean> => {
  starting ??= (async () => {
    const home = (await $.env.get('HOME')) ?? ''
    if (home === '') return false
    const id = await $.session.id()
    const { title, cwd: dir } = await projectName($, cwd)
    const root = `${home}/.desk-pet`
    paths = { session: `${root}/sessions/${id}.json`, inbox: `${root}/inbox/${id}` }
    snap = {
      version: 1,
      sessionId: id,
      title,
      cwd: dir,
      status: 'idle',
      waitingFor: null,
      activity: null,
      outcome: null,
      outcomeAt: null,
      lastPrompt: null,
      lastReply: null,
      events: [],
      updatedAt: Date.now(),
      link: await chatLink($),
    }
    await flush($)

    if (!isSpare(dir)) void launchApp($)
    $.clock.every(POLL_MS, () => void pollInbox($))
    return true
  })().catch(err => {
    $.ui.log(`desk-pet: could not start: ${String(err)}`, { to: 'debug' })
    return false
  })
  return starting
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    // Every session reports, the desktop app's too: it runs sessions as an SDK
    // host, so `isInteractive` is false and no surface may be attached.
    const started = await next(e)
    await ensureStarted($, started.cwd)
    return started
  })

  on('session.state', async ($, e, next) => {
    if (await ensureStarted($) && snap !== undefined) {
      const wasWaiting = snap.waitingFor
      snap.status = e.status
      snap.waitingFor = e.waitingFor ?? null
      if (e.status === 'busy' && snap.outcome !== null) {
        snap.outcome = null
        snap.outcomeAt = null
      }
      if (e.status === 'waiting' && e.waitingFor !== wasWaiting) {
        if (e.waitingFor === 'permission prompt') pushEvent('permission', 'Needs your permission')
        else pushEvent('input', e.waitingFor === 'input needed' ? 'Has a question for you' : `Waiting: ${e.waitingFor ?? 'on you'}`)
      }
      if (e.status === 'idle') snap.activity = null
      void flush($)
    }
    return next(e)
  })

  on('turn.start', async ($, e, next) => {
    if (await ensureStarted($) && snap !== undefined && e.agentId === undefined) {
      void launchApp($)
      void refreshTitle($)
      mainTurnId = e.turnId
      snap.activity = 'Thinking'
      snap.lastPrompt = clip(e.text, 200)
      snap.outcome = null
      snap.outcomeAt = null
      void flush($)
    }
    return next(e)
  })

  on('tool.call', async ($, e, next) => {
    if (await ensureStarted($) && snap !== undefined && e.agentId === undefined) {
      snap.activity = describeTool(e.tool, e as unknown as Record<string, unknown>)
      void flush($)
    }
    return next(e)
  }).catch(($, e, next) => next(e))

  on('turn.complete', async ($, e, next) => {
    const done = await next(e)
    if (snap !== undefined && e.turnId === mainTurnId) {
      void refreshTitle($)
      snap.outcome = e.reason
      snap.outcomeAt = Date.now()
      snap.activity = null
      const reply = clip(plain(done.text || e.answer || ''), 600)
      snap.lastReply = reply === '' ? null : reply
      if (e.reason === 'answer') pushEvent('done', reply === '' ? 'Finished' : reply)
      else if (e.reason === 'aborted') pushEvent('stopped', 'Stopped')
      else pushEvent('error', e.reason === 'refusal' ? 'Declined the request' : 'Ran into an error')
      void flush($)
    }
    return done
  })

  on('ui.notify', async ($, e, next) => {
    if (await ensureStarted($) && snap !== undefined) {
      pushEvent('notice', e.title ? `${e.title}: ${e.text}` : e.text)
      void flush($)
    }
    return next(e)
  }).catch(($, e, next) => next(e))

  on('session.end', async ($, e, next) => {
    if (paths !== undefined) {
      const { session } = paths
      await $.fs.remove(session).catch(() => undefined)
      snap = undefined
      paths = undefined
    }
    starting = undefined
    return next(e)
  })
}
