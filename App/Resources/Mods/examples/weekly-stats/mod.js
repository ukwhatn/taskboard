$.ui.pane({ id: 'stats', title: 'まとめ', icon: 'chart.bar', place: 'home' })

const tile = (title, value, note) => Card(Text({ size: 'caption', color: 'secondary' }, title), Text({ size: 'title', digits: true }, value), note && Text({ size: 'caption', color: 'secondary' }, note))

on('ui.render', { component: 'Pane', id: 'stats' }, $ => {
  const { boards, tasks, conversations, usage } = $.data
  const open = tasks.filter(task => task.columnKind === 'open')
  const week = $.clock.now() - 7 * 86400000
  const count = state => conversations.filter(conversation => conversation.state === state).length
  return Column({ gap: 'section', maxWidth: 900 },
    Grid({ minColumn: 160 },
      tile('進行中のタスク', open.length),
      tile('1週間に作成', tasks.filter(task => task.createdAt > week).length),
      tile('実行中の会話', count('running'), `対応待ち ${count('waiting')}`),
      tile('自分の番', open.filter(task => task.wait?.tone === 'mine').length)),
    Column(
      Text({ size: 'headline' }, '案件ごとの進行中'),
      Chart({ kind: 'bar', unit: '件', series: [{ name: '進行中', points: boards.map(board => ({ x: board.name, y: open.filter(task => task.board === board.id).length })) }] })),
    usage.length > 0 && Column(
      Text({ size: 'headline' }, '利用枠'),
      usage.map(entry => Row({ key: `${entry.machine}/${entry.account}` },
        Text({ width: 160, lines: 1 }, `${$.data.machine(entry.machine)?.name ?? ''} ${entry.account ?? ''}`),
        Progress({ value: (entry.sevenDay?.percent ?? 0) / 100, color: (entry.sevenDay?.percent ?? 0) > 80 ? 'orange' : 'accent', thickness: 8 }),
        Text({ width: 56, digits: true, align: 'right' }, `${Math.round(entry.sevenDay?.percent ?? 0)}%`)))))
})
