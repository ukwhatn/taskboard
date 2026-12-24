// 拡張機能（mod）の JavaScript 側の土台。アプリの専用のスレッドの JSContext に最初に読み込む（ModEngine.swift）。
// Swift との受け渡しは JSON の文字列だけにする。mod に見せる API の説明は taskboard-mods.d.ts と guide.md
//
// ここにある名前・引数・値の語彙は、利用者の mod との約束（API の版 1）。足すのは自由だが、消す・改名する・意味を変えるのは、
// アプリの更新で利用者の mod が壊れるのでしない。約束の一覧は scripts/mods/api-v1.json で、scripts/ui/check-mods.sh が照らす。
// アプリの中の型や画面を変えたら、mod に見せる形はここと ModSnapshot で元のまま保つ。試している物は $.experimental に置く（約束の外）
(() => {
  'use strict'
  const API_VERSION = 1
  const LIMITS = { nodes: 4000, writesPerMinute: 30, effectsPerMinute: 30, logs: 50, text: 20000 }

  // MARK: 部品

  const NODE = Symbol('node')
  const isNode = value => !!value && value[NODE] === true
  const ELEMENTS = [
    'Row', 'Column', 'Layer', 'Grid', 'Flow', 'Scroll', 'Box', 'Card', 'Spacer', 'Divider', 'Text', 'Icon', 'Image', 'Badge', 'Button', 'Toggle',
    'Input', 'Picker', 'Menu', 'Progress', 'Chart', 'Html', 'Native', 'Canvas', 'Place', 'Line', 'Path', 'Circle', 'Rect', 'Time',
  ]
  const EVENTS = ['ui.render', 'command.run', 'task.created', 'task.moved', 'task.updated', 'task.removed', 'conversation.changed', 'document.published', 'work.changed']
  /** 描き替えられる場所。包む・置き換えるもの、値だけを変えるもの、足すだけのもの、mod の画面 */
  const WRAPS = ['TaskCard', 'ConversationCard']
  const VALUES = { HomeGroup: ['title', 'style', 'hidden'], BoardColumn: ['title', 'color', 'icon', 'limit'], SidebarTask: ['title', 'color', 'icon', 'suffix'] }
  const PLACES = ['HomeTop', 'HomeBottom', 'SidebarBottom', 'TaskTop', 'ComposerTop', 'WindowOverlay']
  const COMPONENTS = [...WRAPS, ...Object.keys(VALUES), ...PLACES, 'Pane']
  const clean = list => list.flat(Infinity).filter(child => child !== null && child !== undefined && typeof child !== 'boolean' && child !== '')
  const isProps = value => value !== null && typeof value === 'object' && !Array.isArray(value) && !isNode(value)
  const make = (type, props, children) => {
    if (!ELEMENTS.includes(type)) throw new Error(`「${String(type)}」という部品はありません。使える部品: ${ELEMENTS.join(', ')}`)
    return { [NODE]: true, mod: current, type, props: props || {}, children: clean(children) }
  }
  const elements = {}
  for (const type of ELEMENTS) elements[type] = (...args) => (isProps(args[0]) ? make(type, args[0], args.slice(1)) : make(type, {}, args))

  // MARK: 登録と記録

  const mods = new Map()
  let hooks = []
  let current = null // 今動いている mod（時間切れで止めたとき、Swift がどの mod かを読む）
  let gesture = false // 人が押した操作の中か（リンクを開く・クリップボードに書くのは、このときだけ）
  let outbox = []
  let logs = []
  let state = emptyState()

  function emptyState() {
    return { machines: [], boards: [], tasks: [], conversations: [], pullRequests: [], usage: [], app: {} }
  }

  const post = (mod, op, args) => outbox.push({ mod: mod.name, op, args: args === undefined ? {} : args })
  const describe = error => {
    if (error && error.message !== undefined) {
      const line = error.line || error.lineNumber
      return `${error.name || 'Error'}: ${error.message}${line ? `（${line}行目）` : ''}`
    }
    return String(error)
  }
  const report = (mod, error, where) => {
    mod.errors += 1
    logs.push({ mod: mod.name, level: 'error', text: `${where}: ${describe(error)}` })
  }
  const inside = (mod, body) => {
    const previous = current
    current = mod
    try { return body() } finally { current = previous }
  }
  /** 呼び出しの数を 1 分ごとに数え、超えた分を断る（mod どうし・自分自身の輪で書き込みが止まらなくなるのを防ぐ） */
  const spend = (mod, kind, limit) => {
    if (gesture) return true
    const minute = Math.floor(Date.now() / 60000)
    const key = `${kind}:${minute}`
    if (mod.spent.key?.[kind] !== key) mod.spent = { ...mod.spent, key: { ...mod.spent.key, [kind]: key }, [kind]: 0 }
    mod.spent[kind] = (mod.spent[kind] || 0) + 1
    if (mod.spent[kind] <= limit) return true
    if (mod.spent[kind] === limit + 1) report(mod, new Error(`1 分に ${limit} 回を超えたので止めました`), kind)
    return false
  }

  const matches = (matcher, e) => {
    if (!matcher) return true
    if (typeof matcher === 'function') return !!matcher(e)
    return Object.entries(matcher).every(([key, want]) => {
      const have = e[key]
      if (Array.isArray(want)) return want.includes(have)
      if (want instanceof RegExp) return want.test(String(have))
      return want === have
    })
  }

  /**
   * 同じ出来事の hook を、後から読み込んだ mod を外側にして重ねる。失敗した hook は飛ばして、内側をそのまま使う。
   * `owner` は、mod が持つ物（画面とコマンド）の持ち主。id は mod の中でだけ重ならないので、ほかの mod の hook には渡さない
   */
  const chain = (event, e, base, owner) => {
    const list = hooks.filter(hook => {
      if (hook.event !== event || !hook.mod.alive || (owner && hook.mod.name !== owner)) return false
      try { return matches(hook.matcher, e) } catch (error) { report(hook.mod, error, `${event} の条件`); return false }
    })
    const run = (index, input) => {
      if (index < 0) return base(input)
      const hook = list[index]
      let inner
      const next = value => (inner = run(index - 1, value === undefined ? input : value))
      try {
        const result = inside(hook.mod, () => hook.run(hook.mod.$, input, next))
        if (result && typeof result.then === 'function') {
          if (event === 'ui.render') throw new Error('ui.render の hook は async にできません')
          result.then(undefined, error => report(hook.mod, error, event))
          return undefined
        }
        // 何も返さない hook は、見ているだけとみなす
        return result === undefined ? (inner !== undefined ? inner : event === 'ui.render' ? run(index - 1, input) : undefined) : result
      } catch (error) {
        report(hook.mod, error, event === 'ui.render' ? `ui.render ${e.component}${e.id ? ` ${e.id}` : ''}` : event)
        return inner !== undefined ? inner : run(index - 1, input)
      }
    }
    return run(list.length - 1, e)
  }

  // MARK: mod に渡す $

  const taskKey = value => {
    const task = typeof value === 'object' && value ? value : lookup.task(value)
    if (!task || !task.id) throw new Error(`タスクが見つかりません: ${JSON.stringify(value)}`)
    return task.id
  }
  const pick = (value, keys) => Object.fromEntries(keys.filter(key => value?.[key] !== undefined).map(key => [key, value[key]]))
  const need = (value, name) => {
    if (typeof value !== 'string' || !value.trim()) throw new Error(`${name} は空でない文字列で渡してください`)
    return value
  }
  let index = { tasks: new Map(), numbers: new Map(), boards: new Map(), conversations: new Map(), machines: new Map() }
  const lookup = {
    task: id => index.tasks.get(id) ?? index.numbers.get(Number(id)) ?? null,
    board: id => index.boards.get(id) ?? null,
    conversation: id => index.conversations.get(id) ?? null,
    machine: id => index.machines.get(id) ?? null,
  }

  const HOMES = ['conversations', 'columns']
  const makeInterface = mod => {
    const write = (op, args) => { if (spend(mod, '書き込み', LIMITS.writesPerMinute)) post(mod, op, args) }
    const effect = (op, args) => { if (spend(mod, '効果', LIMITS.effectsPerMinute)) post(mod, op, args) }
    const pressed = (name, op, args) => {
      if (!gesture) throw new Error(`${name} は、人が押した操作（onPress・コマンド）の中だけで使えます`)
      post(mod, op, args)
    }
    const timer = (ms, repeat, run) => {
      const id = `${mod.name}#${(mod.nextTimer += 1)}`
      mod.timers.set(id, { run, repeat })
      post(mod, 'timer.start', { id, seconds: Math.max(ms, repeat ? 1000 : 50) / 1000, repeat })
      return () => { if (mod.timers.delete(id)) post(mod, 'timer.stop', { id }) }
    }
    return Object.freeze({
      mod: Object.freeze({ name: mod.name, version: mod.version }),
      options: Object.freeze(mod.options),
      /** この版のアプリにあるか。出来事・場所・部品の名前で聞く（後の版で足された物を、古いアプリで避けるため） */
      supports: name => EVENTS.includes(name) || COMPONENTS.includes(name) || ELEMENTS.includes(name),
      get data() { return Object.freeze({ ...state, ...lookup }) },
      ui: Object.freeze({
        pane: pane => {
          need(pane?.id, 'pane の id'); need(pane?.title, 'pane の title')
          const place = pane.place || 'home'
          if (!['home', 'side', 'task', 'none'].includes(place)) throw new Error(`pane の place は home・side・task・none のどれかです: ${place}`)
          mod.panes.set(pane.id, { mod: mod.name, id: pane.id, title: pane.title, icon: pane.icon || 'puzzlepiece.extension', place, width: Number(pane.width) || 0, padding: pane.padding !== false, scroll: pane.scroll !== false })
        },
        /** 自分の画面か、アプリのホームの形（`conversations`・`columns`）を出す */
        open: (id, options) => post(mod, 'pane.open', { id: HOMES.includes(id) ? id : `${mod.name}/${need(id, 'pane の id')}`, as: options?.as || 'auto' }),
        close: id => post(mod, 'pane.close', { id: `${mod.name}/${need(id, 'pane の id')}` }),
        toast: text => effect('toast', { text: String(text) }),
        notify: note => effect('notify', { title: String(note?.title ?? mod.title), body: String(note?.body ?? '') }),
        effect: (kind, options) => effect('effect', { ...(options || {}), kind: String(kind) }),
        sound: name => effect('sound', { name: String(name || 'Glass') }),
      }),
      /** 約束の外。名前も働きも、予告なく変わるか無くなる */
      experimental: Object.freeze({ theme: theme => { mod.theme = { ...mod.theme, ...(theme || {}) } } }),
      command: Object.freeze({
        register: command => {
          need(command?.id, 'command の id'); need(command?.title, 'command の title')
          mod.commands.set(command.id, {
            mod: mod.name, id: command.id, title: command.title, icon: command.icon || 'puzzlepiece.extension', shortcut: command.shortcut || '',
            keywords: (command.keywords || []).map(String), places: command.places || ['palette'],
          })
        },
      }),
      app: Object.freeze({
        /** タスク・会話・taskboard:// の URL は画面を移り、http・https・mailto は外で開く（外で開くのは、人が押した操作の中だけ） */
        open: target => {
          const id = typeof target === 'object' && target ? target.id : target
          if (index.tasks.has(id)) return post(mod, 'navigate', { task: id })
          if (index.conversations.has(id)) return post(mod, 'navigate', { conversation: id })
          if (/^taskboard:/i.test(need(id, '行き先'))) return post(mod, 'navigate', { url: id })
          pressed('$.app.open（外のURL）', 'openURL', { url: id })
        },
        newTask: draft => post(mod, 'newTask', draft || {}),
        copy: text => pressed('$.app.copy', 'copy', { text: String(text) }),
      }),
      tasks: Object.freeze({
        create: task => write('task.create', { ...pick(task, ['board', 'column', 'note', 'due', 'links']), title: need(task?.title, 'title') }),
        move: (task, column) => write('task.update', { task: taskKey(task), column: need(typeof column === 'object' ? column?.id : column, '列の id') }),
        update: (task, changes) => write('task.update', { ...pick(changes, ['title', 'note', 'due']), task: taskKey(task) }),
        pin: (task, pinned) => write('task.pin', { task: taskKey(task), pinned: pinned !== false }),
      }),
      work: Object.freeze({
        add: (task, title) => write('work.add', { task: taskKey(task), title: need(title, 'title') }),
        update: (task, item, changes) => write('work.update', { ...pick(changes, ['title', 'state']), task: taskKey(task), id: Number(item?.id ?? item) }),
      }),
      store: Object.freeze({
        get: (key, fallback) => (key in mod.store ? mod.store[key] : fallback),
        set: (key, value) => {
          const text = JSON.stringify(value)
          if (text === undefined) delete mod.store[key]
          else mod.store[key] = JSON.parse(text)
          mod.storeDirty = true
        },
        delete: key => { delete mod.store[key]; mod.storeDirty = true },
        keys: () => Object.keys(mod.store),
      }),
      clock: Object.freeze({
        now: () => Date.now(),
        every: (ms, run) => timer(ms, true, run),
        after: (ms, run) => timer(ms, false, run),
      }),
      log: (...args) => logs.push({ mod: mod.name, level: 'log', text: args.map(value => (typeof value === 'string' ? value : JSON.stringify(value))).join(' ').slice(0, 2000) }),
    })
  }

  // MARK: 木を JSON にする

  const TEXT_PARENTS = ['Text', 'Badge']
  /** 部品の木を Swift が読む形にする。関数の属性は、場所で決まる id に置き換える（描き直しても同じ id なので、木の比較が変わらない） */
  const serialize = (owner, root) => {
    let count = 0
    const plain = value => {
      if (value === null || typeof value === 'string' || typeof value === 'boolean') return value
      if (typeof value === 'number') return Number.isFinite(value) ? value : null
      if (value instanceof Date) return value.getTime()
      if (Array.isArray(value)) return value.map(plain)
      if (typeof value === 'object') return Object.fromEntries(Object.entries(value).filter(([, v]) => v !== undefined && typeof v !== 'function').map(([k, v]) => [k, plain(v)]))
      return null
    }
    const visit = (node, path) => {
      if ((count += 1) > LIMITS.nodes) throw new Error(`部品が ${LIMITS.nodes} 個を超えました`)
      if (typeof node === 'string' || typeof node === 'number') return { t: 'Text', p: { text: String(node) } }
      if (!isNode(node)) throw new Error(`部品でない値が入っています: ${JSON.stringify(node)?.slice(0, 80)}`)
      const props = {}
      for (const [key, value] of Object.entries(node.props)) {
        if (value === undefined) continue
        if (key === 'task' || key === 'conversation' || key === 'draggable') props[key] = typeof value === 'object' && value ? value.id : value
        else if (typeof value === 'function') {
          const id = `${owner}|${path}.${key}`
          handlers.set(id, { mod: node.mod || current, run: value })
          props[key] = { fn: id }
        } else props[key] = plain(value)
      }
      let children = node.children
      if (TEXT_PARENTS.includes(node.type)) {
        const text = children.filter(child => !isNode(child)).join('')
        if (text) props.text = text
        children = []
      }
      const out = { t: node.type, p: props }
      if (children.length) out.c = children.map((child, i) => visit(child, `${path}.${child?.props?.key ?? i}`))
      return out
    }
    const nodes = clean([root])
    if (nodes.length === 0) return null
    return nodes.length === 1 ? visit(nodes[0], '0') : visit(make('Column', { gap: 'row' }, nodes), '0')
  }
  const handlers = new Map()

  // MARK: Swift が呼ぶ口

  const input = request => {
    const e = { component: request.component, ...request.input }
    if (request.component === 'Pane' || request.component === 'HomeGroup') e.id = request.id
    if (request.task) e.task = lookup.task(request.task)
    if (request.conversation) e.conversation = lookup.conversation(request.conversation)
    if (request.board) e.board = lookup.board(request.board)
    if (e.board && e.column) e.column = e.board.columns.find(column => column.id === e.column) ?? null
    if (e.task && !e.board) e.board = lookup.board(e.task.board)
    return e
  }
  const renderOne = request => {
    const e = input(request)
    for (const key of ['task', 'conversation', 'board']) if (request[key] && !e[key]) return null
    const values = VALUES[request.component]
    if (values) {
      const result = chain('ui.render', e, x => x) || e
      const changed = {}
      for (const key of values) if (result[key] !== undefined && result[key] !== request.input?.[key]) changed[key] = result[key]
      return Object.keys(changed).length ? { v: changed } : null
    }
    // 元の表示は Native の Original。そのまま返ってきたら、アプリの表示に手を加えない
    let original = null
    const wraps = WRAPS.includes(request.component)
    const result = chain('ui.render', e, () => (wraps ? (original = make('Native', { name: 'Original' }, [])) : null), request.mod)
    if (result === null || result === undefined || result === original) return null
    const tree = inside(mods.get(request.mod) || current, () => serialize(request.key, result))
    return tree ? { n: tree } : null
  }

  const drain = () => {
    const out = { ops: outbox, logs: logs.slice(0, LIMITS.logs), stores: {} }
    for (const mod of mods.values()) if (mod.storeDirty) { out.stores[mod.name] = mod.store; mod.storeDirty = false }
    outbox = []
    logs = []
    return out
  }
  const byGesture = body => { gesture = true; try { return body() } finally { gesture = false } }

  return {
    current: () => current?.name ?? null,
    /** 時間切れで止めた後の片付け。止めた mod の名前を返す */
    recover: () => { const name = current?.name ?? null; current = null; gesture = false; return name },
    stop: name => { const mod = mods.get(name); if (mod) mod.alive = false },
    /** `body` は Swift が mod のファイルを包んで作った関数（書き方の誤りは Swift が見つけ、`failure` で渡す） */
    load: (text, body, failure) => {
      const info = JSON.parse(text)
      const mod = {
        name: info.name, title: info.title || info.name, version: info.version || '', options: info.options || {}, store: info.store || {}, storeDirty: false,
        alive: true, errors: 0, spent: {}, nextTimer: 0, timers: new Map(), panes: new Map(), commands: new Map(), theme: {},
      }
      mod.$ = makeInterface(mod)
      mods.set(mod.name, mod)
      const on = (event, matcher, run) => {
        if (typeof matcher === 'function' && run === undefined) { run = matcher; matcher = null }
        if (typeof event !== 'string' || typeof run !== 'function') throw new Error('on(出来事, 条件?, 関数) の形で書いてください')
        // 知らない名前は誤りにせず、記録だけ残す（後の版の mod を古いアプリで読んでも、ほかの部分は動く）
        const unknown = !EVENTS.includes(event) ? event : event === 'ui.render' && matcher && typeof matcher === 'object' ? [matcher.component].flat().find(name => name && !COMPONENTS.includes(name)) : null
        if (unknown) logs.push({ mod: mod.name, level: 'log', text: `「${unknown}」はこの版のアプリにありません（無視します）` })
        hooks.push({ mod, event, matcher, run })
      }
      try {
        if (failure) throw new Error(failure)
        inside(mod, () => body(on, mod.$, ...ELEMENTS.map(type => elements[type])))
        return true
      } catch (error) {
        report(mod, error, '読み込み')
        mod.alive = false
        hooks = hooks.filter(hook => hook.mod !== mod)
        mod.panes.clear(); mod.commands.clear(); mod.theme = {}
        return false
      }
    },
    setState: text => {
      state = JSON.parse(text)
      for (const list of Object.values(state)) if (Array.isArray(list)) list.forEach(Object.freeze)
      const numbers = new Map()
      const repeated = new Set()
      for (const task of state.tasks) { if (numbers.has(task.number)) repeated.add(task.number); numbers.set(task.number, task) }
      repeated.forEach(number => numbers.delete(number))
      const byID = list => new Map(list.map(item => [item.id, item]))
      index = { tasks: byID(state.tasks), numbers, boards: byID(state.boards), conversations: byID(state.conversations), machines: byID(state.machines) }
    },
    /** 出来事を配る。`task` などの id は、今の状態の中身に置き換える（消えたものは前の値を渡す） */
    dispatch: text => {
      for (const { event, detail } of JSON.parse(text)) {
        const e = { ...detail }
        if (typeof e.task === 'string') e.task = lookup.task(e.task) ?? detail.before ?? null
        if (typeof e.conversation === 'string') e.conversation = lookup.conversation(e.conversation) ?? detail.before ?? null
        chain(event, Object.freeze(e), () => undefined)
      }
    },
    command: text => {
      const { mod, id, task, conversation } = JSON.parse(text)
      byGesture(() => chain('command.run', { mod, id, task: task ? lookup.task(task) : null, conversation: conversation ? lookup.conversation(conversation) : null }, () => undefined, mod))
    },
    invoke: text => {
      const { handler, value } = JSON.parse(text)
      const found = handlers.get(handler)
      if (!found) return false
      const argument = value && typeof value === 'object' && value.task ? { ...value, task: lookup.task(value.task) } : value
      byGesture(() => {
        try {
          const result = inside(found.mod, () => found.run(argument))
          if (result && typeof result.then === 'function') result.then(undefined, error => report(found.mod, error, '操作'))
        } catch (error) { report(found.mod, error, '操作') }
      })
      return true
    },
    timer: id => {
      const mod = mods.get(id.slice(0, id.lastIndexOf('#')))
      const timer = mod?.timers.get(id)
      if (!timer || !mod.alive) return
      if (!timer.repeat) mod.timers.delete(id)
      try {
        const result = inside(mod, () => timer.run())
        if (result && typeof result.then === 'function') result.then(undefined, error => report(mod, error, 'clock'))
      } catch (error) { report(mod, error, 'clock') }
    },
    /** 今の登録（画面・コマンド・見た目・使っている画面の名前） */
    manifest: () => {
      const alive = [...mods.values()].filter(mod => mod.alive)
      /** mod が描く場所の名前。条件に場所を書かない hook は `*` */
      const drawn = mod => {
        const names = new Set()
        for (const hook of hooks) {
          if (hook.event !== 'ui.render' || hook.mod !== mod || !mod.alive) continue
          const want = hook.matcher && typeof hook.matcher === 'object' ? hook.matcher.component : null
          if (Array.isArray(want)) want.forEach(name => names.add(name))
          else names.add(typeof want === 'string' ? want : '*')
        }
        return [...names]
      }
      return JSON.stringify({
        panes: alive.flatMap(mod => [...mod.panes.values()]), commands: alive.flatMap(mod => [...mod.commands.values()]),
        theme: Object.assign({}, ...alive.map(mod => mod.theme)), components: [...new Set(alive.flatMap(drawn))],
        mods: [...mods.values()].map(mod => ({ name: mod.name, components: drawn(mod), alive: mod.alive, errors: mod.errors, hooks: hooks.filter(hook => hook.mod === mod).length })),
      })
    },
    render: text => {
      const out = {}
      for (const request of JSON.parse(text)) {
        try { out[request.key] = renderOne(request) } catch (error) {
          const mod = mods.get(request.mod) ?? hooks.findLast(hook => hook.event === 'ui.render' && hook.mod.alive && (!request.mod || hook.mod.name === request.mod) && matches(hook.matcher, input(request)))?.mod
          if (mod) report(mod, error, `ui.render ${request.component}`)
          out[request.key] = null
        }
      }
      return JSON.stringify(out)
    },
    drain: () => JSON.stringify(drain()),
    version: API_VERSION,
    /** mod のファイルを包む関数の引数の名前（`load` の呼び出しと同じ並び） */
    parameters: ['on', '$', ...ELEMENTS].join(','),
    /** 約束の一覧と照らすための、名前の全部（scripts/mods/api-v1.json） */
    contract: () => {
      const shape = value => Object.fromEntries(Object.getOwnPropertyNames(value).filter(key => key !== 'experimental' && key !== 'data').map(key => [key, typeof value[key] === 'object' && value[key] && !['options', 'mod'].includes(key) ? Object.keys(value[key]) : true]))
      const sample = makeInterface({ name: '', version: '', options: {}, store: {}, timers: new Map(), panes: new Map(), commands: new Map(), spent: {} })
      return JSON.stringify({ events: EVENTS, wraps: WRAPS, values: VALUES, places: PLACES, elements: ELEMENTS, interface: shape(sample) })
    },
  }
})()
