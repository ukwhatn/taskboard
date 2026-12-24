// API の版 1 の全部を 1 回ずつ使う mod。ここが動かなくなる変更は、利用者の mod も壊す（docs/app/mods.md「約束」）
const seen = {}
const mark = name => { if (!seen[name]) { seen[name] = true; $.log(`seen ${name}`) } }

$.log(`options ${JSON.stringify($.options, Object.keys($.options).sort())}`)
$.log(`supports ${$.supports('HomeTop')} ${$.supports('task.moved')} ${$.supports('Chart')} ${$.supports('no-such-thing')}`)

for (const place of ['home', 'side', 'task', 'none']) $.ui.pane({ id: place, title: `画面 ${place}`, icon: 'star', place, width: 400 })
$.command.register({ id: 'write', title: '書き込む', icon: 'pencil', places: ['palette', 'task', 'toolbar', 'conversation'], shortcut: 'ctrl+cmd+j', keywords: ['write'] })
$.command.register({ id: 'loop', title: '終わらない', places: ['palette'] })
$.experimental.theme({ cardRadius: 14 })

for (const component of ['HomeTop', 'HomeBottom', 'SidebarBottom', 'TaskTop', 'ComposerTop', 'WindowOverlay']) {
  on('ui.render', { component }, ($, e, next) => { mark(component); return Column(next(e), Text({ size: 'caption' }, `[${component}${e.task ? ` #${e.task.number}` : ''}${e.conversation ? ' 会話' : ''}]`)) })
}
on('ui.render', { component: ['TaskCard', 'ConversationCard'] }, ($, e, next) => { mark(e.component); return Column({ gap: 'inline' }, next(e), Badge({ icon: 'star' }, `${e.component} ${e.task?.number ?? ''}`)) })
on('ui.render', { component: 'HomeGroup' }, ($, e, next) => { mark(`HomeGroup ${e.id}`); return next({ ...e, title: `組 ${e.id}`, style: 'cards' }) })
on('ui.render', { component: 'BoardColumn' }, ($, e, next) => { mark('BoardColumn'); return next({ ...e, title: `${e.column.label}!`, color: e.column.kind === 'open' ? 'blue' : 'gray', icon: 'circle', limit: 3 }) })
on('ui.render', { component: 'SidebarTask' }, ($, e, next) => { mark('SidebarTask'); return next({ ...e, suffix: e.task.columnLabel, icon: 'flag', color: 'purple' }) })
// 失敗する hook があっても、ほかは動く
on('ui.render', { component: 'HomeTop' }, () => { throw new Error('わざと失敗する') })

on('ui.render', { component: 'Pane' }, ($, e) => {
  mark(`Pane ${e.id}`)
  const { tasks, boards, conversations } = $.data
  return Column({ gap: 'block' },
    Text({ size: 'headline' }, `画面 ${e.id}${e.task ? ` #${e.task.number}` : ''}`),
    Text({ markdown: true, selectable: true }, '**太字** と `コード`'),
    Row(Icon({ name: 'star', color: 'orange', size: 16 }), Badge('札'), Time({ at: $.clock.now() - 3600000 }), Spacer(), Text({ mono: true, digits: true, align: 'right', width: 60 }, 42)),
    Divider(),
    Flow(Button({ title: '押す', onPress: () => { mark('press'); $.store.set('pressed', $.store.get('pressed', 0) + 1) } }), Button({ icon: 'plus', style: 'primary' }), Button({ title: '消す', destructive: true, disabled: true })),
    Text(`押した回数 ${$.store.get('pressed', 0)}`),
    Toggle({ title: '切り替え', value: $.store.get('on', false), onChange: value => { mark('toggle'); $.store.set('on', value) } }),
    Input({ placeholder: '入力', value: $.store.get('text', ''), onChange: text => $.store.set('text', text), onSubmit: text => { mark('submit'); $.store.set('text', text) } }),
    Picker({ title: '選ぶ', value: 'b', options: ['a', { value: 'b', label: 'B' }], onChange: () => {} }),
    Picker({ style: 'chips', value: 'a', options: ['a', 'b'], onChange: () => {} }),
    Menu({ title: 'メニュー', icon: 'ellipsis' }, Button({ title: '項目', onPress: () => {} })),
    Progress({ value: 0.4, color: 'green', thickness: 6 }),
    Chart({ kind: 'line', unit: '件', series: [{ name: 'x', points: [{ x: '月', y: 1 }, { x: '火', y: 3 }] }], target: 2 }),
    Html({ html: '<p style="color:var(--tb-accent)">HTML の部品</p>' }),
    Grid({ columns: 3 }, Card('1'), Card('2'), Layer({ align: 'center' }, Box({ width: 40, height: 20, background: 'red/0.3' }), Text('3'))),
    Canvas({ width: 240, height: 60 },
      Line({ from: [0, 30], to: [80, 10], curve: 'horizontal', color: 'blue' }), Path({ d: 'M90 50 L110 10 q10 20 20 0 Z', fill: 'green/0.4' }),
      Circle({ x: 160, y: 30, r: 12, fill: 'orange' }), Rect({ x: 180, y: 15, width: 30, height: 30, radius: 4, dashed: true }), Place({ x: 215, y: 20 }, Text('置く'))),
    Scroll({ axis: 'horizontal', height: 130 }, Row({ align: 'top' }, tasks.slice(0, 2).map(task => Box({ width: 240 }, Native({ name: 'TaskCard', task }))))),
    Box({ draggable: tasks[0], onDropTask: ({ task }) => $.log(`drop ${task?.number}`), padding: 'row', border: 'separator', dashed: true, tooltip: '説明' }, Text(`案件 ${boards.length}・会話 ${conversations.length}`)))
})

for (const event of ['task.created', 'task.moved', 'task.updated', 'task.removed', 'conversation.changed', 'document.published', 'work.changed']) {
  on(event, ($, e) => $.log(`event ${event} ${e.task?.number ?? ''} ${[e.from, e.to].filter(Boolean).join('>')} ${e.toKind ?? ''}`.trim()))
}

on('command.run', { id: 'write' }, ($, e) => {
  $.tasks.create({ title: 'mod が作ったタスク', note: 'メモ', board: e.task.board })
  $.tasks.update(e.task, { title: 'mod が変えた題', due: '2027-01-15' })
  $.tasks.move(e.task, $.data.board(e.task.board).columns.find(column => column.kind === 'closed'))
  $.tasks.pin(e.task)
  $.work.add(e.task, 'mod が足した項目')
  $.app.copy('コピー')
  $.ui.toast('書き込みました')
  $.ui.effect('confetti', { title: '完了', text: '今日1件目', icon: 'checkmark.seal.fill', seconds: 6 })
  $.ui.open('none', { as: 'sheet' })
})
on('command.run', { id: 'loop' }, () => { for (;;) {} })

// 人が押していないのに外へ出す操作は断られる
$.clock.after(100, () => {
  mark('clock')
  try { $.app.open('https://example.com/') } catch (error) { $.log(`refused ${error.message}`) }
})
let shaped = false
$.clock.every(1000, () => {
  if (shaped || $.data.tasks.length === 0) return
  shaped = true
  const keys = value => (value ? Object.keys(value).sort() : [])
  const { tasks, boards, machines, conversations, app } = $.data
  $.log(`shape ${JSON.stringify({ data: keys($.data), task: keys(tasks[0]), board: keys(boards[0]), column: keys(boards[0].columns[0]), machine: keys(machines[0]), app: keys(app), conversation: keys(conversations[0]) })}`)
})
